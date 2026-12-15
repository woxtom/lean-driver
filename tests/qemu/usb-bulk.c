// SPDX-License-Identifier: GPL-2.0-only
#define _DEFAULT_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "usb-host.h"

#define BULK_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-bulk-loopback/"

bool check_usb_bulk(const char *root)
{
	static const unsigned char challenge[] = { 0x9d, 0x12, 0xe7, 0x68 };
	unsigned char response[2 + sizeof(challenge)];
	unsigned int bus;
	char path[128];
	int fd = -1;

	if (sscanf(root, "/dev/bus/usb/%u/", &bus) != 1 ||
	    snprintf(path, sizeof(path), BULK_DRIVER_DIR "%u-3.2:1.0/command_response", bus)
	    >= (int)sizeof(path)) {
		errno = EINVAL;
		return false;
	}
	for (unsigned int attempt = 0; attempt < 240; attempt++) {
		fd = open(path, O_RDONLY | O_CLOEXEC);
		if (fd >= 0 || errno != ENOENT)
			break;
		usleep(25000);
	}
	if (fd < 0)
		return false;

	/* Rewind between exchanges and check that the completed response reaches EOF. */
	for (unsigned int exchange = 0; exchange < 2; exchange++) {
		errno = 0;
		if (lseek(fd, 0, SEEK_SET) != 0 ||
		    read(fd, response, sizeof(response)) != (ssize_t)sizeof(response) ||
		    memcmp(response + 2, challenge, sizeof(challenge)) != 0 ||
		    read(fd, response, sizeof(response)) != 0) {
			int error = errno ? errno : EIO;

			close(fd);
			errno = error;
			return false;
		}
	}
	close(fd);
	puts("lean-usb-bulk: generated bulk challenge and echo passed");
	return true;
}
