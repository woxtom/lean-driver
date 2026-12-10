// SPDX-License-Identifier: GPL-2.0-only
#define _DEFAULT_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/usb/ch9.h>
#include <linux/usbdevice_fs.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <unistd.h>

#include "usb-host.h"
#include "usb-system.h"

#define DWC3_DEVICE "fe200000.dwc3"
#define DWC3_DRIVER "/sys/bus/platform/drivers/lean-dwc3-versal/"
#define XHCI_CONTROLLER "/sys/bus/platform/devices/" DWC3_DEVICE "/xhci-hcd.*"
#define SECTOR_SIZE 512

static const char seed[SECTOR_SIZE] = "Lean USB data via DWC3";
static const char written[SECTOR_SIZE] = "Lean USB data written through DWC3";
static bool use_uas;

static void require(bool condition, const char *message)
{
	if (condition)
		return;
	fprintf(stderr, "lean-dwc3: FAIL %s\n", message);
	reboot(RB_POWER_OFF);
	_exit(1);
}

static struct usb_device_descriptor get_descriptor(const char *node)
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

	require(fd >= 0, "open USB device");
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == sizeof(descriptor) &&
		descriptor.bDescriptorType == USB_DT_DEVICE, "read USB device descriptor");
	close(fd);
	return descriptor;
}

static void check_root_hubs(void)
{
	glob_t roots = {0};

	require(glob(XHCI_CONTROLLER "/usb*", 0, NULL, &roots) == 0 && roots.gl_pathc == 2,
		"DWC3 xHCI registers USB 2 and USB 3 root hubs");
	for (size_t i = 0; i < roots.gl_pathc; i++) {
		char node[64];

		require(usb_devnode(roots.gl_pathv[i], node, sizeof(node)), "locate xHCI root hub");
		require(get_descriptor(node).bDeviceClass == USB_CLASS_HUB, "xHCI root hub device class");
	}
	globfree(&roots);
}

static void check_sector(int fd, off_t offset, const char expected[SECTOR_SIZE])
{
	char buf[SECTOR_SIZE];

	require(pread(fd, buf, sizeof(buf), offset) == sizeof(buf), "read USB storage sector");
	require(memcmp(buf, expected, sizeof(buf)) == 0, "verify USB storage sector contents");
}

static void check_storage(bool reconnected, struct usb_host_paths *paths)
{
	struct usbdevfs_getdriver driver = { .interface = 0 };
	int fd;

	const char *route = use_uas ? "1" : "1.1";
	const char *transport = use_uas ? "uas" : "usb-storage";

	require(wait_for_usb_disk(XHCI_CONTROLLER, route, paths), "enumerate DWC3 storage");
	require(get_descriptor(paths->peripheral).bNumConfigurations == 1, "USB storage configuration");
	fd = open(paths->peripheral, O_RDWR | O_CLOEXEC);
	require(fd >= 0, "open DWC3 USB storage device");
	require(ioctl(fd, USBDEVFS_GETDRIVER, &driver) == 0 && !strcmp(driver.driver, transport),
		"bind expected USB storage transport");
	close(fd);

	fd = open_usb_disk(paths->disk, O_RDWR);
	require(fd >= 0, "open SCSI block device");
	check_sector(fd, 0, seed);
	if (reconnected) {
		check_sector(fd, SECTOR_SIZE, written);
	} else {
		require(pwrite(fd, written, sizeof(written), SECTOR_SIZE) == sizeof(written),
			"write USB storage sector");
		require(fsync(fd) == 0, "flush USB storage sector");
	}
	close(fd);
}

static bool check_host_role(bool active)
{
	static struct usb_host_paths paths;
	static bool storage_seen;

	if (!active) {
		require(access(DWC3_DRIVER DWC3_DEVICE, F_OK) < 0 && errno == ENOENT,
			"role switch releases the DWC3 host");
		if (storage_seen) {
			require(access(paths.root, F_OK) < 0 && errno == ENOENT, "remove DWC3 root hub");
			require(access(paths.peripheral, F_OK) < 0 && errno == ENOENT, "remove downstream USB device");
			require(access(paths.disk_sysfs, F_OK) < 0 && errno == ENOENT, "remove DWC3 SCSI disk");
		}
		return true;
	}

	require(access(DWC3_DRIVER DWC3_DEVICE, F_OK) == 0, "host role binds the Versal DWC3 controller");
	check_root_hubs();
	check_storage(storage_seen, &paths);
	storage_seen = true;
	return true;
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	require(argc == 2 && (!strcmp(argv[1], "bot") || !strcmp(argv[1], "uas")),
		"select host storage transport");
	use_uas = !strcmp(argv[1], "uas");
	require(mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) == 0, "mount /dev");
	require(mount("sysfs", "/sys", "sysfs", 0, NULL) == 0, "mount /sys");
	require(test_usb_system(check_host_role) == 0, "exercise both roles of the validation device");
	puts("lean-dwc3: one Type-C device switched between Gadget and DWC3 host, with bulk I/O in both roles");
	printf("lean-dwc3: %s host storage persisted across role changes\n", use_uas ? "UAS" : "BOT");
	reboot(RB_POWER_OFF);
	return 1;
}
