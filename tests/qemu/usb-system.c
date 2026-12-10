// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <endian.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <limits.h>
#include <linux/fs.h>
#include <linux/usb/ch9.h>
#include <linux/usb/ch11.h>
#include <linux/usbdevice_fs.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#include "usb-host.h"
#include "usb-system.h"

#define CONFIGFS "/config"
#define GADGET CONFIGFS "/usb_gadget/lean"
#define STRINGS GADGET "/strings/0x409"
#define CONFIG GADGET "/configs/c.1"
#define FUNCTION GADGET "/functions/mass_storage.0"
#define CONFIG_LINK CONFIG "/mass_storage.0"
#define BACKING_FILE "/lean-usb-gadget.img"
#define GADGET_SERIAL "lean-usb-validation"
#define DUMMY_HCD "/sys/bus/platform/devices/dummy_hcd.0"
#define DUMMY_PORT 1
#define GADGET_VENDOR 0x1d6b
#define GADGET_PRODUCT 0x0104
#define IMAGE_SIZE (1024 * 1024)
#define SECTOR_SIZE 512

#define TYPEC_NAME "lean-usb-typec"
#define TYPEC_DEVICE "/sys/bus/platform/devices/" TYPEC_NAME
#define TYPEC_DRIVER "/sys/bus/platform/drivers/" TYPEC_NAME
#define ROLE_DIR "/sys/class/usb_role/" TYPEC_NAME "-role-switch"
#define ROLE_STATUS TYPEC_DEVICE "/role"
#define POLL_ATTEMPTS 240
#define POLL_INTERVAL_US 25000

static const char initial_data[SECTOR_SIZE] = "Lean gadget data from its backing file";
static const char write_data[SECTOR_SIZE] = "Lean gadget data written through USB storage";

static bool expect(bool condition, const char *what)
{
	if (!condition)
		fprintf(stderr, "lean-usb: FAIL %s (errno %d)\n", what, errno);
	return condition;
}

static bool make_dir(const char *path)
{
	return expect(mkdir(path, 0755) == 0, path);
}

static bool write_text(const char *path, const char *value, int expected_error)
{
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	ssize_t written;
	int error;

	if (!expect(fd >= 0, path))
		return false;
	written = write(fd, value, strlen(value));
	error = errno;
	close(fd);
	if (expected_error)
		return expect(written < 0 && error == expected_error, path);
	return expect(written == (ssize_t)strlen(value), path);
}

static bool read_text(const char *path, char *buf, size_t capacity)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	ssize_t count;

	if (fd < 0)
		return false;
	count = read(fd, buf, capacity - 1);
	close(fd);
	if (count < 0)
		return false;
	buf[count] = '\0';
	return true;
}

static bool expect_text(const char *path, const char *value)
{
	char buf[128];

	return expect(read_text(path, buf, sizeof(buf)) && !strcmp(buf, value), path);
}

static bool expect_missing(const char *path)
{
	return expect(access(path, F_OK) < 0 && errno == ENOENT, path);
}

static bool configure_gadget(void)
{
	int fd = open(BACKING_FILE, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0600);
	bool backing_ready;

	if (!expect(fd >= 0, "create gadget backing file"))
		return false;
	backing_ready = expect(ftruncate(fd, IMAGE_SIZE) == 0 &&
		pwrite(fd, initial_data, sizeof(initial_data), 0) == sizeof(initial_data),
		"initialize gadget backing file");
	close(fd);
	return backing_ready && make_dir(CONFIGFS) &&
		expect(mount("configfs", CONFIGFS, "configfs", 0, NULL) == 0, "mount configfs") &&
		make_dir(GADGET) && make_dir(STRINGS) &&
		write_text(GADGET "/idVendor", "0x1d6b\n", 0) &&
		write_text(GADGET "/idProduct", "0x0104\n", 0) &&
		write_text(STRINGS "/serialnumber", GADGET_SERIAL "\n", 0) &&
		write_text(STRINGS "/manufacturer", "Lean driver test\n", 0) &&
		write_text(STRINGS "/product", "Lean USB validation device\n", 0) &&
		make_dir(CONFIG) && make_dir(FUNCTION) &&
		write_text(FUNCTION "/lun.0/file", BACKING_FILE "\n", 0) &&
		expect(symlink(FUNCTION, CONFIG_LINK) == 0, "link the mass-storage function");
}

static bool remove_gadget(void)
{
	return expect(unlink(CONFIG_LINK) == 0, "unlink mass-storage function") &&
		expect(rmdir(FUNCTION) == 0, "remove mass-storage function") &&
		expect(rmdir(CONFIG) == 0, "remove gadget configuration") &&
		expect(rmdir(STRINGS) == 0, "remove gadget strings") &&
		expect(rmdir(GADGET) == 0, "remove gadget") &&
		expect(umount(CONFIGFS) == 0, "unmount configfs") &&
		expect(rmdir(CONFIGFS) == 0, "remove configfs mountpoint") &&
		expect(unlink(BACKING_FILE) == 0, "remove gadget backing file");
}

static bool check_gadget_descriptor(const char *node)
{
	struct usb_device_descriptor descriptor;
	struct usbdevfs_ctrltransfer request = {
		.bRequestType = USB_DIR_IN | USB_TYPE_STANDARD | USB_RECIP_DEVICE,
		.bRequest = USB_REQ_GET_DESCRIPTOR,
		.wValue = USB_DT_DEVICE << 8,
		.wLength = sizeof(descriptor),
		.timeout = 1000,
		.data = &descriptor,
	};
	int fd = open(node, O_RDWR | O_CLOEXEC);
	bool result;

	if (!expect(fd >= 0, "open gadget USBFS node"))
		return false;
	result = expect(ioctl(fd, USBDEVFS_CONTROL, &request) == sizeof(descriptor),
		"read the gadget descriptor through EP0") &&
		expect(descriptor.bDescriptorType == USB_DT_DEVICE &&
		       le16toh(descriptor.idVendor) == GADGET_VENDOR &&
		       le16toh(descriptor.idProduct) == GADGET_PRODUCT &&
		       descriptor.bNumConfigurations == 1 && descriptor.iSerialNumber != 0,
		       "check gadget descriptor fields");
	close(fd);
	return result;
}

static bool port_has_connection(int hub, bool connected)
{
	uint8_t status[4];
	struct usbdevfs_ctrltransfer request = {
		.bRequestType = USB_DIR_IN | USB_TYPE_CLASS | USB_RECIP_OTHER,
		.bRequest = USB_REQ_GET_STATUS,
		.wIndex = DUMMY_PORT,
		.wLength = sizeof(status),
		.timeout = 1000,
		.data = status,
	};
	unsigned int expected = connected ? USB_PORT_STAT_CONNECTION | USB_PORT_STAT_ENABLE : 0;

	return ioctl(hub, USBDEVFS_CONTROL, &request) == sizeof(status) &&
		(status[0] & (USB_PORT_STAT_CONNECTION | USB_PORT_STAT_ENABLE)) == expected;
}

static bool check_disk(const char *node, bool reconnect)
{
	char buf[SECTOR_SIZE];
	uint64_t bytes;
	int fd = open_usb_disk(node, O_RDWR);
	bool result;

	if (!expect(fd >= 0, "wait for the gadget SCSI disk"))
		return false;
	result = expect(ioctl(fd, BLKGETSIZE64, &bytes) == 0 && bytes == IMAGE_SIZE,
		"read gadget disk capacity") &&
		expect(pread(fd, buf, sizeof(buf), 0) == sizeof(buf) &&
		       !memcmp(buf, initial_data, sizeof(buf)), "read a sector over USB bulk");
	if (result && reconnect) {
		result = expect(pread(fd, buf, sizeof(buf), SECTOR_SIZE) == sizeof(buf) &&
			!memcmp(buf, write_data, sizeof(buf)), "read the written sector after reconnect");
	} else if (result) {
		result = expect(pwrite(fd, write_data, sizeof(write_data), SECTOR_SIZE) ==
			sizeof(write_data) && fsync(fd) == 0, "write and flush a sector over USB bulk");
	}
	close(fd);
	return result;
}

static int open_dummy_hub(void)
{
	glob_t roots = {0};
	char node[64];
	int hub = -1;

	if (glob(DUMMY_HCD "/usb*", 0, NULL, &roots) == 0 && roots.gl_pathc == 1 &&
	    usb_devnode(roots.gl_pathv[0], node, sizeof(node)))
		hub = open(node, O_RDWR | O_CLOEXEC);
	globfree(&roots);
	return hub;
}

static bool wait_for_disconnect(const struct usb_host_paths *paths, int hub)
{
	for (unsigned int i = 0; i < POLL_ATTEMPTS; i++) {
		if (access(paths->peripheral, F_OK) < 0 && errno == ENOENT &&
		    access(paths->disk_sysfs, F_OK) < 0 && errno == ENOENT &&
		    port_has_connection(hub, false))
			return true;
		usleep(POLL_INTERVAL_US);
	}
	return expect(false, "role change disconnects the port and removes the USB and disk nodes");
}

static bool check_gadget_session(int hub, bool reconnect, struct usb_host_paths *paths)
{
	return expect(wait_for_usb_disk(DUMMY_HCD, "1", paths), "enumerate the gadget storage on dummy HCD") &&
		expect(port_has_connection(hub, true), "gadget hub port is connected and enabled") &&
		check_gadget_descriptor(paths->peripheral) && check_disk(paths->disk, reconnect);
}

static bool check_backing_data(void)
{
	int fd = open(BACKING_FILE, O_RDONLY | O_CLOEXEC);
	char buf[SECTOR_SIZE];
	bool result;

	if (!expect(fd >= 0, "open gadget backing file after disconnect"))
		return false;
	result = expect(pread(fd, buf, sizeof(buf), SECTOR_SIZE) == sizeof(buf) &&
		!memcmp(buf, write_data, sizeof(buf)), "USB write reached the gadget backing file");
	close(fd);
	return result;
}

static bool find_typec_port(char port[PATH_MAX])
{
	glob_t entries = {0};
	bool found = false;

	if (glob("/sys/class/typec/port*/data_role", 0, NULL, &entries) == 0) {
		for (size_t i = 0; i < entries.gl_pathc; i++) {
			const char *path = entries.gl_pathv[i];
			char *target = realpath(path, NULL);
			size_t length = strlen(path) - strlen("/data_role");

			found = target && strstr(target, "/" TYPEC_NAME "/") && length < PATH_MAX;
			free(target);
			if (found) {
				memcpy(port, path, length);
				port[length] = '\0';
				break;
			}
		}
	}
	globfree(&entries);
	return expect(found, "find the fixture USB Type-C port");
}

static bool check_usb_roles(int hub, bool (*check_host)(bool active))
{
	char port[PATH_MAX], data_role[PATH_MAX], partner[PATH_MAX];
	const char *port_name;
	struct usb_host_paths paths;

	if (!find_typec_port(port))
		return false;
	port_name = strrchr(port, '/') + 1;
	if (snprintf(data_role, sizeof(data_role), "%s/data_role", port) >= (int)sizeof(data_role) ||
	    snprintf(partner, sizeof(partner), "%s/%s-partner", port, port_name) >= (int)sizeof(partner))
		return expect(false, "format Type-C attributes");

	if (!expect_missing(partner) || !expect_text(ROLE_STATUS, "none\n") ||
	    !write_text(GADGET "/UDC", "dummy_udc.0\n", 0) ||
	    !expect(port_has_connection(hub, false), "bound gadget stays disconnected without a Type-C partner") ||
	    !write_text(data_role, "host\n", ENOTCONN) || !expect_text(ROLE_STATUS, "none\n") ||
	    (check_host && !check_host(false)))
		return false;

	if (!write_text(TYPEC_DEVICE "/connected", "1\n", 0) ||
	    !expect(access(partner, F_OK) == 0, "attach a Type-C partner") ||
	    !expect_text(data_role, "host [device]\n") || !expect_text(ROLE_STATUS, "device\n") ||
	    !check_gadget_session(hub, false, &paths))
		return false;

	if (!write_text(data_role, "host\n", 0) || !expect_text(data_role, "[host] device\n") ||
	    !expect_text(ROLE_STATUS, "host\n") || !wait_for_disconnect(&paths, hub) ||
	    !expect_text(GADGET "/UDC", "dummy_udc.0\n") || !check_backing_data() ||
	    (check_host && !check_host(true)))
		return false;

	if (!write_text(data_role, "device\n", 0) || !expect_text(data_role, "host [device]\n") ||
	    !expect_text(ROLE_STATUS, "device\n") || (check_host && !check_host(false)) ||
	    !check_gadget_session(hub, true, &paths))
		return false;

	/* Reenter host mode before detach to verify persistence across controller teardown. */
	if (check_host &&
	    (!write_text(data_role, "host\n", 0) || !expect_text(ROLE_STATUS, "host\n") ||
	     !wait_for_disconnect(&paths, hub) || !check_host(true)))
		return false;

	return write_text(TYPEC_DEVICE "/connected", "0\n", 0) &&
		expect_missing(partner) && expect_text(ROLE_STATUS, "none\n") && wait_for_disconnect(&paths, hub) &&
		(!check_host || check_host(false)) &&
		write_text(TYPEC_DEVICE "/connected", "1\n", 0) &&
		expect(access(partner, F_OK) == 0, "reattach the Type-C partner") &&
		check_gadget_session(hub, true, &paths) &&
		write_text(TYPEC_DRIVER "/unbind", TYPEC_NAME "\n", 0) &&
		expect_missing(port) && expect_missing(ROLE_DIR) && wait_for_disconnect(&paths, hub) &&
		write_text(GADGET "/UDC", "\n", 0);
}

int test_usb_system(bool (*check_host)(bool active))
{
	int hub = open_dummy_hub();
	bool passed;

	if (!expect(hub >= 0, "open the dummy HCD root hub"))
		return -1;
	passed = configure_gadget() && check_usb_roles(hub, check_host) && remove_gadget();
	close(hub);
	if (passed)
		puts("lean-usb: Type-C-controlled gadget enumeration, bulk I/O, reconnect and teardown passed");
	return passed ? 0 : -1;
}
