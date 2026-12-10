/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef LEAN_USB_SYSTEM_H
#define LEAN_USB_SYSTEM_H

#include <stdbool.h>

/* The optional callback verifies the native host after each role change. */
int test_usb_system(bool (*check_host)(bool active));

#endif
