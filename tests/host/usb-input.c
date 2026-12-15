// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <linux/input-event-codes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef uint8_t u8;
typedef uint32_t u32;

struct observed {
	int type, code, value;
};

struct input_dev {
	struct observed events[16];
	size_t count;
};

static void record(struct input_dev *dev, int type, int code, int value)
{
	assert(dev->count < sizeof(dev->events) / sizeof(dev->events[0]));
	dev->events[dev->count++] = (struct observed){type, code, value};
}

#define input_report_key(dev, code, value) record(dev, EV_KEY, code, !!(value))
#define input_report_rel(dev, code, value) record(dev, EV_REL, code, value)
#define input_sync(dev) record(dev, EV_SYN, SYN_REPORT, 0)

static void check(int status, const u8 *data, unsigned int length, bool retry,
		  const struct observed *expected, size_t count);

#include "usb_input_cases.inc"

static void check(int status, const u8 *data, unsigned int length, bool retry,
		  const struct observed *expected, size_t count)
{
	struct input_dev dev = {0};

	assert(lean_terminal(status) == !retry);
	assert(lean_deliver(status, length) == (count != 0));
	if (lean_deliver(status, length))
		lean_report(&dev, data, length);
	assert(dev.count == count);
	for (size_t i = 0; i < count; i++) {
		assert(dev.events[i].type == expected[i].type);
		assert(dev.events[i].code == expected[i].code);
		assert(dev.events[i].value == expected[i].value);
	}
}

int main(void)
{
	run_cases();
	puts("Generated USB input events and completion policy match the Lean oracle");
}
