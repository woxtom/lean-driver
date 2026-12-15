/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef LEAN_USB_HOST_H
#define LEAN_USB_HOST_H

#include <stdbool.h>
#include <stddef.h>

struct usb_host_paths {
	char root[64];
	char peripheral[64];
	char disk[64];
	char disk_sysfs[256];
};

bool usb_devnode(const char *device, char *node, size_t size);

/* The controller path is a sysfs glob, and route is a USB port chain. */
bool wait_for_usb_disk(const char *controller, const char *route,
		       struct usb_host_paths *paths);

int open_usb_disk(const char *node, int mode);

bool check_usb_sleep(void);
bool check_usb_hid(const char *root);
bool check_usb_channel(const char *root);
bool check_usb_network(const char *root);
bool check_usb_bulk(const char *root);

#endif
