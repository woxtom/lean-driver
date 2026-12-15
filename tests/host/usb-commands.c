// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8;

#define USB_DIR_IN 0x80
#define USB_ENDPOINT_NUMBER_MASK 0x0f
#define CONTROL 0x100
#define BULK 0x200
#define might_sleep() ((void)0)

struct usb_endpoint_descriptor {
	u8 bEndpointAddress, bmAttributes;
};

struct usb_host_endpoint {
	struct usb_endpoint_descriptor desc;
	bool enabled;
};

struct usb_host_interface {
	struct { u8 bNumEndpoints, bInterfaceNumber; } desc;
	struct usb_host_endpoint *endpoint;
};

struct usb_device {
	struct usb_host_endpoint *ep_in[16], *ep_out[16];
};

struct usb_interface {
	struct usb_device *udev;
	struct usb_host_interface *cur_altsetting;
};

static struct usb_device *interface_to_usbdev(struct usb_interface *intf)
{
	return intf->udev;
}

static bool usb_endpoint_xfer_bulk(const struct usb_endpoint_descriptor *ep)
{
	return (ep->bmAttributes & 3) == 2;
}

static struct usb_host_endpoint *usb_pipe_endpoint(struct usb_device *dev, unsigned int pipe)
{
	struct usb_host_endpoint **endpoints = pipe & USB_DIR_IN ? dev->ep_in : dev->ep_out;

	return endpoints[pipe & USB_ENDPOINT_NUMBER_MASK];
}

#define usb_sndctrlpipe(dev, ep) (CONTROL | (ep))
#define usb_sndbulkpipe(dev, ep) (BULK | (ep))
#define usb_rcvbulkpipe(dev, ep) (BULK | USB_DIR_IN | (ep))

struct outcome {
	int no_data, control_out, bulk_out_status, bulk_out_actual;
	int bulk_in_status, bulk_in_actual;
	u8 data[3];
};

static struct outcome response;
static unsigned int calls;

static int usb_control_msg(struct usb_device *dev, unsigned int pipe, u8 request,
			   u8 type, unsigned int value, unsigned int index, void *data,
			   unsigned int length, unsigned int timeout)
{
	assert(dev && pipe == CONTROL && index == 5 && timeout == 1000);
	switch (calls++) {
	case 0:
		assert(request == 0x10 && type == 0x21 && value == 0x3412);
		assert(!data && length == 0);
		return response.no_data;
	case 1:
		assert(request == 0x42 && type == 0x41 && value == 0x0123);
		assert(data && length == 2 && !memcmp(data, (u8[]){ 0x11, 0x22 }, 2));
		return response.control_out;
	default:
		assert(0);
		return -EIO;
	}
}

static int usb_bulk_msg(struct usb_device *dev, unsigned int pipe, void *data,
			int length, int *actual, unsigned int timeout)
{
	assert(dev && data && actual && timeout == 1000);
	switch (calls++) {
	case 2:
		assert(pipe == (BULK | 2) && length == 4);
		assert(!memcmp(data, (u8[]){ 1, 2, 3, 4 }, 4));
		*actual = response.bulk_out_actual;
		return response.bulk_out_status;
	case 3:
		assert(pipe == (BULK | USB_DIR_IN | 3) && length == 3);
		*actual = response.bulk_in_actual;
		if (*actual > 0) {
			size_t initialized = *actual < length ? *actual : length;

			memcpy(data, response.data, initialized);
		}
		return response.bulk_in_status;
	default:
		assert(0);
		return -EIO;
	}
}

static void check(struct outcome outcome, unsigned int expected_calls, int expected_ret,
		  const u8 *expected_data);

#include "usb_command_cases.inc"

static void check(struct outcome outcome, unsigned int expected_calls, int expected_ret,
		  const u8 *expected_data)
{
	struct usb_host_endpoint endpoints[] = {
		{ .desc = { 0x02, 2 }, .enabled = true },
		{ .desc = { 0x83, 2 }, .enabled = true },
	};
	struct usb_host_interface alt = { .desc = { 2, 5 }, .endpoint = endpoints };
	struct usb_device dev = { .ep_in[3] = &endpoints[1], .ep_out[2] = &endpoints[0] };
	struct usb_interface intf = { .udev = &dev, .cur_altsetting = &alt };
	u8 data[LEAN_COMMAND_CAPACITY];
	u8 out[LEAN_RESPONSE_SIZE + 1];

	memset(data, 0xff, sizeof(data));
	memset(out, 0xa5, sizeof(out));
	response = outcome;
	calls = 0;
	assert(lean_transaction(&intf, data, (char *)out) == expected_ret);
	assert(calls == expected_calls);
	assert(!memcmp(out, expected_data, LEAN_RESPONSE_SIZE));
	assert(out[LEAN_RESPONSE_SIZE] == 0xa5);
}

static void check_bad_endpoint(struct usb_host_endpoint observed, bool other_interface)
{
	struct usb_host_endpoint endpoints[] = {
		{ .desc = { 0x02, 2 }, .enabled = true },
		observed,
	};
	struct usb_host_interface alt = { .desc = { 2, 5 }, .endpoint = endpoints };
	struct usb_device dev = {
		.ep_in[3] = other_interface ? &observed : &endpoints[1],
		.ep_out[2] = &endpoints[0],
	};
	struct usb_interface intf = { .udev = &dev, .cur_altsetting = &alt };
	u8 data[LEAN_COMMAND_CAPACITY];
	char out[LEAN_RESPONSE_SIZE];
	int actual = -1;

	calls = 0;
	assert(lean_transaction(&intf, data, out) == -ENODEV);
	assert(lean_in(&intf, 0x83, data, sizeof(data), &actual) == -EINVAL);
	assert(actual == 0);
	assert(lean_in(&intf, 0x02, data, sizeof(data), &actual) == -EINVAL);
	assert(!calls);
}

int main(void)
{
	run_cases();
	check_bad_endpoint((struct usb_host_endpoint){ { 0x83, 3 }, true }, false);
	check_bad_endpoint((struct usb_host_endpoint){ { 0x03, 2 }, true }, false);
	check_bad_endpoint((struct usb_host_endpoint){ { 0x83, 2 }, false }, false);
	check_bad_endpoint((struct usb_host_endpoint){ { 0x83, 2 }, true }, true);
	puts("Generated USB commands match the Lean transaction and publication model");
}
