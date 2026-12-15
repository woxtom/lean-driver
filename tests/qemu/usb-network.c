// SPDX-License-Identifier: GPL-2.0-only
#define _DEFAULT_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <inttypes.h>
#include <linux/if_ether.h>
#include <net/if.h>
#include <netpacket/packet.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include "usb-host.h"

#define USB_DEVICES "/sys/bus/usb/devices/"
#define USB_DRIVERS "/sys/bus/usb/drivers/"
#define LEAN_DRIVER "lean-usb-ecm"
#define CDC_DRIVER "cdc_ether"
#define ALLOWED_PROTOCOL 0x88b5
#define OTHER_PROTOCOL 0x88b6
#define POLL_ATTEMPTS 240
#define POLL_INTERVAL_US 25000

struct ethernet_port {
	char control[32];
	char data[32];
	char name[IFNAMSIZ];
	uint8_t mac[ETH_ALEN];
	int fd;
	int index;
};

static bool expect(bool ok, const char *operation)
{
	if (!ok)
		fprintf(stderr, "lean-usb-network: %s (errno %d)\n", operation, errno);
	return ok;
}

static bool owns_interface(const char *driver, const char *interface)
{
	char path[128];

	snprintf(path, sizeof(path), USB_DRIVERS "%s/%s", driver, interface);
	return access(path, F_OK) == 0;
}

static bool change_binding(const char *driver, const char *action,
			   const char *interface)
{
	char path[128];
	size_t length = strlen(interface);
	ssize_t written;
	int fd, error;

	snprintf(path, sizeof(path), USB_DRIVERS "%s/%s", driver, action);
	fd = open(path, O_WRONLY | O_CLOEXEC);
	if (!expect(fd >= 0, path))
		return false;
	written = write(fd, interface, length);
	error = written < 0 ? errno : EIO;
	close(fd);
	errno = error;
	return expect(written == (ssize_t)length, path);
}

static bool select_driver(const struct ethernet_port *port, const char *driver,
			  const char *other)
{
	for (unsigned int attempt = 0; attempt < POLL_ATTEMPTS; ++attempt) {
		if (owns_interface(driver, port->data))
			return expect(owns_interface(driver, port->control), port->control);
		if (owns_interface(other, port->data))
			return change_binding(other, "unbind", port->control) &&
			       change_binding(driver, "bind", port->control);
		usleep(POLL_INTERVAL_US);
	}
	errno = ETIMEDOUT;
	return expect(false, port->control);
}

static bool data_setting_is(const struct ethernet_port *port, unsigned int expected)
{
	char path[128];
	unsigned int setting;
	FILE *file;
	bool ok;

	snprintf(path, sizeof(path), USB_DEVICES "%s/bAlternateSetting", port->data);
	file = fopen(path, "r");
	if (!expect(file != NULL, path))
		return false;
	ok = fscanf(file, "%u", &setting) == 1 && setting == expected;
	fclose(file);
	return expect(ok, path);
}

static bool find_netdev(struct ethernet_port *port)
{
	char path[128];

	port->name[0] = '\0';
	snprintf(path, sizeof(path), USB_DEVICES "%s/net/*", port->control);
	for (unsigned int attempt = 0; attempt < POLL_ATTEMPTS; ++attempt) {
		glob_t matches = {0};

		if (glob(path, 0, NULL, &matches) == 0 && matches.gl_pathc == 1) {
			const char *name = strrchr(matches.gl_pathv[0], '/') + 1;

			if (strlen(name) < sizeof(port->name))
				strcpy(port->name, name);
			globfree(&matches);
			return expect(port->name[0] != '\0', path);
		}
		globfree(&matches);
		usleep(POLL_INTERVAL_US);
	}
	errno = ETIMEDOUT;
	return expect(false, path);
}

static bool open_port(struct ethernet_port *port, const char *driver)
{
	struct sockaddr_ll address = {
		.sll_family = AF_PACKET,
		.sll_protocol = htons(ETH_P_ALL),
	};
	struct ifreq request = {0};
	int ignore_outgoing = 1;

	if (!expect(owns_interface(driver, port->control) &&
		    owns_interface(driver, port->data), "claim both ECM interfaces") ||
	    !find_netdev(port) ||
	    !data_setting_is(port, 1))
		return false;

	port->fd = socket(AF_PACKET, SOCK_RAW | SOCK_CLOEXEC, 0);
	if (port->fd < 0)
		return expect(false, "open packet socket");
	strcpy(request.ifr_name, port->name);
	if (ioctl(port->fd, SIOCGIFINDEX, &request) < 0)
		return expect(false, "read netdev index");
	address.sll_ifindex = request.ifr_ifindex;
	port->index = request.ifr_ifindex;
	if (ioctl(port->fd, SIOCGIFHWADDR, &request) < 0)
		return expect(false, "read netdev MAC address");
	memcpy(port->mac, request.ifr_hwaddr.sa_data, sizeof(port->mac));
	if (ioctl(port->fd, SIOCGIFFLAGS, &request) < 0)
		return expect(false, "read netdev flags");
	request.ifr_flags |= IFF_UP;
	return expect(ioctl(port->fd, SIOCSIFFLAGS, &request) == 0 &&
		      setsockopt(port->fd, SOL_PACKET, PACKET_IGNORE_OUTGOING,
				&ignore_outgoing, sizeof(ignore_outgoing)) == 0 &&
		      bind(port->fd, (struct sockaddr *)&address, sizeof(address)) == 0,
		      "bring up the ECM packet socket");
}

static bool set_mtu(const struct ethernet_port *port, int mtu)
{
	struct ifreq request = { .ifr_mtu = mtu };

	strcpy(request.ifr_name, port->name);
	return expect(!ioctl(port->fd, SIOCSIFMTU, &request) &&
		      !ioctl(port->fd, SIOCGIFMTU, &request) && request.ifr_mtu == mtu,
		      "change local MTU without truncating peer frames");
}

static bool send_frame(const struct ethernet_port *source,
		       const struct ethernet_port *destination, uint16_t protocol,
		       uint8_t *frame, size_t length)
{
	struct sockaddr_ll address = {
		.sll_family = AF_PACKET,
		.sll_protocol = htons(protocol),
		.sll_ifindex = source->index,
		.sll_halen = ETH_ALEN,
	};

	memcpy(address.sll_addr, destination->mac, ETH_ALEN);
	memcpy(frame, destination->mac, ETH_ALEN);
	memcpy(frame + ETH_ALEN, source->mac, ETH_ALEN);
	frame[12] = protocol >> 8;
	frame[13] = protocol;
	for (size_t i = ETH_HLEN; i < length; ++i)
		frame[i] = (uint8_t)(i * 31 + length);
	return expect(sendto(source->fd, frame, length, 0,
			     (struct sockaddr *)&address, sizeof(address)) == (ssize_t)length,
		      "send raw Ethernet frame");
}

static bool exchange_frame(const struct ethernet_port *source,
			   const struct ethernet_port *destination, size_t length)
{
	uint8_t sent[ETH_FRAME_LEN], received[ETH_FRAME_LEN + 1];
	struct pollfd ready = { .fd = destination->fd, .events = POLLIN };
	int result;

	if (!send_frame(source, destination, ALLOWED_PROTOCOL, sent, length))
		return false;
	result = poll(&ready, 1, 2500);
	if (!result)
		errno = ETIMEDOUT;
	if (!expect(result == 1 && (ready.revents & POLLIN), "receive Ethernet frame"))
		return false;
	errno = EPROTO;
	return expect(recv(destination->fd, received, sizeof(received), MSG_DONTWAIT) ==
		      (ssize_t)length && !memcmp(sent, received, length),
		      "preserve the complete Ethernet frame");
}

static bool read_statistic(const struct ethernet_port *port, const char *statistic,
			   uint64_t *count)
{
	char path[128];
	FILE *file;
	bool ok;

	snprintf(path, sizeof(path), "/sys/class/net/%s/statistics/%s", port->name, statistic);
	file = fopen(path, "r");
	if (!expect(file != NULL, path))
		return false;
	ok = fscanf(file, "%" SCNu64, count) == 1;
	fclose(file);
	return expect(ok, path);
}

static bool reject_frame(const struct ethernet_port *source,
			 const struct ethernet_port *destination,
			 const struct ethernet_port *verified, const char *statistic)
{
	uint8_t frame[65];
	struct pollfd ready = { .fd = destination->fd, .events = POLLIN };
	uint64_t before, after;

	if (!read_statistic(verified, statistic, &before) ||
	    !send_frame(source, destination, OTHER_PROTOCOL, frame, sizeof(frame)))
		return false;
	for (unsigned int attempt = 0; attempt < POLL_ATTEMPTS; ++attempt) {
		if (!read_statistic(verified, statistic, &after))
			return false;
		if (after > before)
			return expect(poll(&ready, 1, 250) == 0, "drop disallowed Ethernet frame");
		usleep(POLL_INTERVAL_US);
	}
	errno = ETIMEDOUT;
	return expect(false, statistic);
}

static bool rebind_port(struct ethernet_port *port)
{
	struct ifreq old = { .ifr_ifindex = port->index };

	if (!change_binding(LEAN_DRIVER, "unbind", port->control) ||
	    !expect(ioctl(port->fd, SIOCGIFNAME, &old) < 0 && errno == ENODEV,
		    "remove the old netdev") ||
	    !expect(!owns_interface(LEAN_DRIVER, port->data), "release the ECM data interface") ||
	    !data_setting_is(port, 0))
		return false;
	close(port->fd);
	port->fd = -1;
	return change_binding(LEAN_DRIVER, "bind", port->control) &&
	       open_port(port, LEAN_DRIVER);
}

bool check_usb_network(const char *root)
{
	static const uint8_t verified_mac[ETH_ALEN] = { 0x52, 0x54, 0, 0x67, 0x89, 0x01 };
	static const uint8_t peer_mac[ETH_ALEN] = { 0x52, 0x54, 0, 0x67, 0x89, 0x02 };
	struct ethernet_port verified = { .fd = -1 }, peer = { .fd = -1 };
	unsigned int bus;
	bool ok;

	if (!expect(sscanf(root, "/dev/bus/usb/%u/", &bus) == 1, "read the OHCI bus number"))
		return false;
	snprintf(verified.control, sizeof(verified.control), "%u-3.5:1.0", bus);
	snprintf(verified.data, sizeof(verified.data), "%u-3.5:1.1", bus);
	snprintf(peer.control, sizeof(peer.control), "%u-3.6:1.0", bus);
	snprintf(peer.data, sizeof(peer.data), "%u-3.6:1.1", bus);

	/* Keep the peer on native CDC Ethernet so each direction is checked independently. */
	ok = select_driver(&verified, LEAN_DRIVER, CDC_DRIVER) &&
	     select_driver(&peer, CDC_DRIVER, LEAN_DRIVER) &&
	     open_port(&verified, LEAN_DRIVER) &&
	     open_port(&peer, CDC_DRIVER) &&
	     expect(!memcmp(verified.mac, verified_mac, ETH_ALEN) &&
		    !memcmp(peer.mac, peer_mac, ETH_ALEN), "read both configured ECM MACs") &&
	     exchange_frame(&verified, &peer, 64) &&
	     exchange_frame(&peer, &verified, 65) &&
	     set_mtu(&verified, 82) &&
	     exchange_frame(&peer, &verified, ETH_FRAME_LEN) &&
	     set_mtu(&verified, ETH_DATA_LEN) &&
	     reject_frame(&verified, &peer, &verified, "tx_dropped") &&
	     reject_frame(&peer, &verified, &verified, "rx_errors") &&
	     rebind_port(&verified) &&
	     exchange_frame(&verified, &peer, ETH_FRAME_LEN) &&
	     exchange_frame(&peer, &verified, 65);
	if (verified.fd >= 0)
		close(verified.fd);
	if (peer.fd >= 0)
		close(peer.fd);
	if (ok)
		puts("lean-usb-network: isolated CDC Ethernet frames, rejection and rebind passed");
	return ok;
}
