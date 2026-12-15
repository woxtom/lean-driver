// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <limits.h>
#include <linux/input.h>
#include <linux/usb/ch9.h>
#include <poll.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define COMMAND_DRIVER "/sys/bus/usb/drivers/lean-usb-descriptor/"
#define USB_HID_DRIVER "/sys/bus/usb/drivers/usbhid/"
#define HID_DRIVER "/sys/bus/hid/drivers/lean-usb-hid"
#define BITS_PER_WORD (sizeof(unsigned long) * CHAR_BIT)

static bool load_module(const char *path)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	bool loaded;

	if (fd < 0) {
		perror(path);
		return false;
	}
	loaded = syscall(SYS_finit_module, fd, "", 0) == 0;
	if (!loaded)
		perror(path);
	close(fd);
	return loaded;
}

static bool write_interface(const char *path, const char *interface)
{
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	ssize_t written;

	if (fd < 0) {
		perror(path);
		return false;
	}
	written = write(fd, interface, strlen(interface));
	if (written < 0)
		perror(path);
	else if ((size_t)written != strlen(interface))
		fprintf(stderr, "%s: short write\n", path);
	close(fd);
	return written >= 0 && (size_t)written == strlen(interface);
}

static int open_hid_evdev(const char *interface)
{
	char pattern[PATH_MAX], path[PATH_MAX], node[64];
	struct stat actual, expected;
	glob_t matches = {0};
	char *input, *event;
	int fd = -1;

	snprintf(pattern, sizeof(pattern), USB_HID_DRIVER "%s/0003:0627:0001.*/input/input*/event*", interface);
	if (glob(pattern, 0, NULL, &matches) != 0 || matches.gl_pathc != 1) {
		fprintf(stderr, "lean-usb-hid: expected one evdev node under usbhid interface %s\n", interface);
		goto out;
	}
	event = strrchr(matches.gl_pathv[0], '/');
	input = strstr(matches.gl_pathv[0], "/input/");
	if (!event || !input || snprintf(node, sizeof(node), "/dev/input%s", event) >= (int)sizeof(node))
		goto out;
	*input = '\0';
	if (snprintf(path, sizeof(path), "%s/driver", matches.gl_pathv[0]) >= (int)sizeof(path) ||
	    stat(path, &actual) || stat(HID_DRIVER, &expected) ||
	    actual.st_dev != expected.st_dev || actual.st_ino != expected.st_ino) {
		fprintf(stderr, "lean-usb-hid: evdev HID parent does not use the generated driver\n");
		goto out;
	}
	fd = open(node, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		perror(node);
out:
	globfree(&matches);
	return fd;
}

static bool check_capabilities(int fd)
{
	unsigned long keys[(KEY_CNT + BITS_PER_WORD - 1) / BITS_PER_WORD] = {0};
	unsigned long types = 0;
	unsigned int repeat[2] = {0, 0};

	if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) < 0 ||
	    ioctl(fd, EVIOCGBIT(0, sizeof(types)), &types) < 0) {
		perror("lean-usb-hid: read evdev capabilities");
		return false;
	}
	for (unsigned int key = 0; key < KEY_CNT; key++) {
		bool supported = keys[key / BITS_PER_WORD] & (1UL << (key % BITS_PER_WORD));
		bool expected = key == KEY_VOLUMEUP || key == KEY_VOLUMEDOWN;

		if (supported != expected) {
			fprintf(stderr, "lean-usb-hid: unexpected EV_KEY capability for code %u\n", key);
			return false;
		}
	}
	/* Explicit press and release markers control repeat timing in the test. */
	if ((types & (1UL << EV_REP)) && ioctl(fd, EVIOCSREP, repeat) < 0) {
		perror("lean-usb-hid: disable evdev repeat");
		return false;
	}
	return true;
}

static bool check_key_frame(int fd, unsigned int code, int value)
{
	struct pollfd ready = { .fd = fd, .events = POLLIN };
	bool seen_key = false;

	for (unsigned int i = 0; i < 64; i++) {
		struct input_event event;

		if (poll(&ready, 1, 5000) != 1 || !(ready.revents & POLLIN) ||
		    read(fd, &event, sizeof(event)) != sizeof(event))
			break;
		if (event.type == EV_KEY) {
			if (seen_key || event.code != code || event.value != value) {
				fprintf(stderr, "lean-usb-hid: expected key %u=%d, observed %u=%d\n",
					code, value, event.code, event.value);
				return false;
			}
			seen_key = true;
		} else if (event.type == EV_SYN) {
			if (event.code == SYN_DROPPED)
				break;
			if (event.code == SYN_REPORT && seen_key)
				return true;
		}
	}
	fprintf(stderr, "lean-usb-hid: missing complete frame for key %u=%d\n", code, value);
	return false;
}

static bool check_key_mapping(int fd)
{
	puts("lean-usb-hid: ready for A press");
	if (!check_key_frame(fd, KEY_VOLUMEUP, 1))
		return false;
	puts("lean-usb-hid: ready for A release");
	if (!check_key_frame(fd, KEY_VOLUMEUP, 0))
		return false;
	/* C accompanies B on both transitions so it reaches the HID parser even
	 * when QEMU coalesces events into one keyboard report. */
	puts("lean-usb-hid: ready for C and B press");
	if (!check_key_frame(fd, KEY_VOLUMEDOWN, 1))
		return false;
	puts("lean-usb-hid: ready for C and B release");
	return check_key_frame(fd, KEY_VOLUMEDOWN, 0);
}

static bool check_disconnect(int fd)
{
	struct pollfd ready = { .fd = fd, .events = POLLIN };
	struct input_event event;

	if (poll(&ready, 1, 0) == 1 && (ready.revents & POLLHUP) &&
	    read(fd, &event, sizeof(event)) == -1 && errno == ENODEV)
		return true;
	fprintf(stderr, "lean-usb-hid: unbind did not invalidate the open evdev client\n");
	return false;
}

static bool check_command_rebind(const char *interface)
{
	struct usb_device_descriptor descriptor;
	char path[128];
	bool valid;
	int fd;

	if (!write_interface(COMMAND_DRIVER "bind", interface))
		return false;
	snprintf(path, sizeof(path), COMMAND_DRIVER "%s/command_response", interface);
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0) {
		perror(path);
		return false;
	}
	valid = read(fd, &descriptor, sizeof(descriptor)) == sizeof(descriptor) &&
		descriptor.bDescriptorType == USB_DT_DEVICE && descriptor.bLength == sizeof(descriptor) &&
		descriptor.idVendor == 0x0627 && descriptor.idProduct == 0x0001;
	close(fd);
	if (!valid)
		fprintf(stderr, "lean-usb-hid: command rebind did not restore descriptor read\n");
	return valid;
}

bool check_usb_hid(const char *root)
{
	char interface[32];
	unsigned int bus;
	bool passed = false;
	int fd;

	if (sscanf(root, "/dev/bus/usb/%u/", &bus) != 1) {
		fprintf(stderr, "lean-usb-hid: invalid USB root path %s\n", root);
		return false;
	}
	snprintf(interface, sizeof(interface), "%u-3.3:1.0", bus);
	if (!load_module("/usbhid.ko") || !load_module("/lean-usb-hid.ko") ||
	    !write_interface(COMMAND_DRIVER "unbind", interface))
		return false;
	if (write_interface(USB_HID_DRIVER "bind", interface)) {
		fd = open_hid_evdev(interface);
		if (fd >= 0)
			passed = check_capabilities(fd) && check_key_mapping(fd);
		if (!write_interface(USB_HID_DRIVER "unbind", interface))
			passed = false;
		else if (fd >= 0 && !check_disconnect(fd))
			passed = false;
		if (fd >= 0)
			close(fd);
	}
	if (!check_command_rebind(interface) || !passed)
		return false;
	puts("lean-usb-hid: volume-only HID mapping, disconnect and command rebind passed");
	return true;
}
