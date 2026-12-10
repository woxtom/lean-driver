// SPDX-License-Identifier: GPL-2.0-only
#define _DEFAULT_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "usb-host.h"

static bool read_usb_number(const char *device, const char *attribute,
			    unsigned int *number)
{
	char path[PATH_MAX];
	FILE *file;
	bool valid;

	if (snprintf(path, sizeof(path), "%s/%s", device, attribute) >= (int)sizeof(path))
		return false;
	file = fopen(path, "r");
	if (!file)
		return false;
	valid = fscanf(file, "%u", number) == 1;
	fclose(file);
	return valid;
}

bool usb_devnode(const char *device, char *node, size_t size)
{
	unsigned int bus, address;

	return read_usb_number(device, "busnum", &bus) &&
	       read_usb_number(device, "devnum", &address) &&
	       snprintf(node, size, "/dev/bus/usb/%03u/%03u", bus, address) < (int)size &&
	       access(node, F_OK) == 0;
}

static bool disk_devnode(const char *device, struct usb_host_paths *paths)
{
	char pattern[PATH_MAX];
	glob_t matches = {0};
	bool found = false;

	if (snprintf(pattern, sizeof(pattern), "%s/*:*/host*/target*/*/block/*", device)
	    >= (int)sizeof(pattern))
		return false;
	if (glob(pattern, 0, NULL, &matches) == 0 && matches.gl_pathc == 1) {
		const char *name = strrchr(matches.gl_pathv[0], '/') + 1;

		found = snprintf(paths->disk, sizeof(paths->disk), "/dev/%s", name) < (int)sizeof(paths->disk) &&
			access(paths->disk, F_OK) == 0 &&
			snprintf(paths->disk_sysfs, sizeof(paths->disk_sysfs), "%s", matches.gl_pathv[0])
			< (int)sizeof(paths->disk_sysfs);
	}
	globfree(&matches);
	return found;
}

static bool find_usb_disk(const char *controller, const char *route,
			  struct usb_host_paths *paths)
{
	char pattern[PATH_MAX];
	glob_t buses = {0};
	bool found = false;

	if (snprintf(pattern, sizeof(pattern), "%s/usb*", controller) >= (int)sizeof(pattern))
		return false;
	if (glob(pattern, 0, NULL, &buses) == 0) {
		for (size_t i = 0; i < buses.gl_pathc && !found; i++) {
			const char *root = buses.gl_pathv[i];
			unsigned int bus;
			char device[PATH_MAX];

			if (!read_usb_number(root, "busnum", &bus) ||
			    snprintf(device, sizeof(device), "/sys/bus/usb/devices/%u-%s", bus, route)
			    >= (int)sizeof(device))
				continue;
			found = usb_devnode(root, paths->root, sizeof(paths->root)) &&
				usb_devnode(device, paths->peripheral, sizeof(paths->peripheral)) &&
				disk_devnode(device, paths);
		}
	}
	globfree(&buses);
	return found;
}

bool wait_for_usb_disk(const char *controller, const char *route,
		       struct usb_host_paths *paths)
{
	for (unsigned int attempt = 0; attempt < 240; attempt++) {
		if (find_usb_disk(controller, route, paths))
			return true;
		usleep(25000);
	}
	errno = ETIMEDOUT;
	return false;
}

int open_usb_disk(const char *node, int mode)
{
	/* devtmpfs can expose the node before the SCSI disk is openable. */
	for (unsigned int attempt = 0; attempt < 240; attempt++) {
		int fd = open(node, mode | O_CLOEXEC);

		if (fd >= 0 || (errno != ENOENT && errno != ENODEV && errno != ENXIO))
			return fd;
		usleep(25000);
	}
	errno = ETIMEDOUT;
	return -1;
}
