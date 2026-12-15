// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <linux/input-event-codes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define HID_INPUT_REPORT 0
#define HID_OUTPUT_REPORT 1
#define HID_MAIN_ITEM_VARIABLE 2
#define HID_MAIN_ITEM_RELATIVE 4
#define BITS (8 * sizeof(unsigned long))

typedef uint32_t u32;
struct hid_device;
struct input_dev { unsigned long keybit[(KEY_MAX + BITS) / BITS]; };
struct hid_input { struct input_dev *input; };
struct hid_usage { u32 hid; int type, code; };
struct hid_field { int report_type, flags, logical_minimum, logical_maximum; };
static unsigned int cases;

static bool test_bit(unsigned int code, unsigned long *bits)
{
	assert(code <= KEY_MAX);
	return (bits[code / BITS] >> (code % BITS)) & 1;
}

static void hid_map_usage(struct hid_input *hi, struct hid_usage *usage, unsigned long **bit,
			  int *max, int type, int code)
{
	assert(type == EV_KEY && code > 0 && code <= KEY_MAX);
	usage->type = type;
	usage->code = code;
	*bit = hi->input->keybit;
	*max = KEY_MAX;
}

static void check_usage(u32 tag, bool input, bool relative, bool variable, int low, int high,
			int reserved, int expected);
#include "usb_hid_key_cases.inc"

static void check_usage(u32 tag, bool input, bool relative, bool variable, int low, int high,
			int reserved, int expected)
{
	struct input_dev dev = {0};
	struct hid_input hi = { &dev };
	struct hid_usage usage = { .hid = tag };
	struct hid_field field = {
		.report_type = input ? HID_INPUT_REPORT : HID_OUTPUT_REPORT,
		.flags = (relative ? HID_MAIN_ITEM_RELATIVE : 0) |
			 (variable ? HID_MAIN_ITEM_VARIABLE : 0),
		.logical_minimum = low, .logical_maximum = high,
	};
	unsigned long *bit = NULL;
	int max = -1;

	if (reserved >= 0)
		dev.keybit[reserved / BITS] |= 1UL << (reserved % BITS);
	struct input_dev before = dev;
	int ret = lean_hid_map(NULL, &hi, &field, &usage, &bit, &max);

	cases++;
	assert(!memcmp(&dev, &before, sizeof(dev)));
	assert(usage.hid == tag);
	if (expected < 0) {
		assert(ret < 0 && !bit && max == -1 && !usage.type && !usage.code);
	} else {
		assert(ret > 0 && bit == dev.keybit && max == KEY_MAX);
		assert(usage.type == EV_KEY && usage.code == expected);
	}
}

int main(void)
{
	run_cases();
	printf("USB HID mapping matched the Lean model in %u cases\n", cases);
	return 0;
}
