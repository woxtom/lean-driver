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
#define INTERRUPT 0x300
#define might_sleep() ((void)0)

struct usb_endpoint_descriptor {
	u8 bEndpointAddress, bmAttributes, bInterval;
	uint16_t wMaxPacketSize;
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

static bool usb_endpoint_xfer_int(const struct usb_endpoint_descriptor *ep)
{
	return (ep->bmAttributes & 3) == 3;
}

static unsigned int usb_endpoint_maxp(const struct usb_endpoint_descriptor *ep)
{
	return ep->wMaxPacketSize & 0x07ff;
}

static struct usb_host_endpoint *usb_pipe_endpoint(struct usb_device *dev, unsigned int pipe)
{
	struct usb_host_endpoint **endpoints = pipe & USB_DIR_IN ? dev->ep_in : dev->ep_out;

	return endpoints[pipe & USB_ENDPOINT_NUMBER_MASK];
}

#define usb_sndctrlpipe(dev, ep) (CONTROL | (ep))
#define usb_sndbulkpipe(dev, ep) (BULK | (ep))
#define usb_rcvbulkpipe(dev, ep) (BULK | USB_DIR_IN | (ep))
#define usb_sndintpipe(dev, ep) (INTERRUPT | (ep))
#define usb_rcvintpipe(dev, ep) (INTERRUPT | USB_DIR_IN | (ep))

struct transfer {
	int status, actual;
};

struct outcome {
	int control_out;
	struct transfer bulk_out, first_interrupt, later_interrupt, interrupt_in;
	u8 data[3];
};

static struct outcome response;
static unsigned int calls;

static int usb_control_msg(struct usb_device *dev, unsigned int pipe, u8 request,
			   u8 type, unsigned int value, unsigned int index, void *data,
			   unsigned int length, unsigned int timeout)
{
	assert(calls == 0);
	calls++;
	assert(dev && pipe == CONTROL && index == 5 && timeout == 19);
	assert(request == 0x42 && type == 0x41 && value == 0x0123);
	assert(data && length == 2 && !memcmp(data, (u8[]){ 0x11, 0x22 }, length));
	return response.control_out;
}

static int usb_bulk_msg(struct usb_device *dev, unsigned int pipe, void *data,
			int length, int *actual, unsigned int timeout)
{
	assert(calls == 1);
	calls++;
	assert(dev && data && actual && timeout == 280);
	assert(pipe == (BULK | 2) && length == 4);
	assert(!memcmp(data, (u8[]){ 1, 2, 3, 4 }, length));
	*actual = response.bulk_out.actual;
	return response.bulk_out.status;
}

static int usb_interrupt_msg(struct usb_device *dev, unsigned int pipe, void *data,
			     int length, int *actual, unsigned int timeout)
{
	struct transfer result;

	assert(dev && data && actual);
	switch (calls++) {
	case 2:
		assert(pipe == (INTERRUPT | 4) && length == 1 && timeout == 1);
		assert(!memcmp(data, (u8[]){ 0x35 }, length));
		result = response.first_interrupt;
		break;
	case 3:
		assert(pipe == (INTERRUPT | 4) && length == 5 && timeout == 60000);
		assert(!memcmp(data, (u8[]){ 0x51, 0x52, 0x53, 0x54, 0x55 }, length));
		result = response.later_interrupt;
		break;
	case 4:
		assert(pipe == (INTERRUPT | USB_DIR_IN | 5) && length == 3 && timeout == 97);
		result = response.interrupt_in;
		if (result.actual > 0) {
			size_t initialized = result.actual < length ? result.actual : length;

			memcpy(data, response.data, initialized);
		}
		break;
	default:
		assert(0);
		return -EIO;
	}
	*actual = result.actual;
	return result.status;
}

static void check(struct outcome outcome, unsigned int expected_calls, int expected_ret,
		  const u8 *expected_data);

#include "usb_interrupt_command_cases.inc"

enum endpoint_index {
	BULK_OUT,
	INTERRUPT_OUT,
	INTERRUPT_IN,
	ENDPOINT_COUNT,
};

struct fixture {
	struct usb_host_endpoint endpoints[ENDPOINT_COUNT];
	struct usb_host_interface alt;
	struct usb_device dev;
	struct usb_interface intf;
};

static void init_fixture(struct fixture *fixture)
{
	*fixture = (struct fixture) {
		.endpoints = {
			[BULK_OUT] = { .desc = { 0x02, 2, 0, 64 }, .enabled = true },
			[INTERRUPT_OUT] = { .desc = { 0x04, 3, 1, 5 }, .enabled = true },
			[INTERRUPT_IN] = { .desc = { 0x85, 3, 2, 3 }, .enabled = true },
		},
		.alt = { .desc = { ENDPOINT_COUNT, 5 }, .endpoint = fixture->endpoints },
		.dev = {
			.ep_in = { [5] = &fixture->endpoints[INTERRUPT_IN] },
			.ep_out = {
				[2] = &fixture->endpoints[BULK_OUT],
				[4] = &fixture->endpoints[INTERRUPT_OUT],
			},
		},
		.intf = { .udev = &fixture->dev, .cur_altsetting = &fixture->alt },
	};
}

static void check(struct outcome outcome, unsigned int expected_calls, int expected_ret,
		  const u8 *expected_data)
{
	struct fixture fixture;
	u8 data[LEAN_COMMAND_CAPACITY + 1];
	u8 out[LEAN_RESPONSE_SIZE + 1];

	init_fixture(&fixture);
	memset(data, 0xff, sizeof(data));
	memset(out, 0xa5, sizeof(out));
	response = outcome;
	calls = 0;
	assert(lean_transaction(&fixture.intf, data, (char *)out) == expected_ret);
	assert(calls == expected_calls);
	assert(!memcmp(out, expected_data, LEAN_RESPONSE_SIZE));
	assert(out[LEAN_RESPONSE_SIZE] == 0xa5);
	assert(data[LEAN_COMMAND_CAPACITY] == 0xff);
}

static void check_preflight_rejection(struct fixture *fixture)
{
	u8 data[LEAN_COMMAND_CAPACITY];
	char out[LEAN_RESPONSE_SIZE];

	memset(data, 0x5a, sizeof(data));
	memset(out, 0x5a, sizeof(out));
	calls = 0;
	assert(lean_transaction(&fixture->intf, data, out) == -ENODEV);
	assert(calls == 0);
	for (size_t i = 0; i < sizeof(data); i++)
		assert(data[i] == 0x5a);
	for (size_t i = 0; i < sizeof(out); i++)
		assert(out[i] == 0x5a);
}

static void check_endpoint_rejections(enum endpoint_index index)
{
	struct fixture fixture;
	struct usb_host_endpoint *ep, other_interface;
	struct usb_host_endpoint **route;
	struct usb_endpoint_descriptor good;

	init_fixture(&fixture);
	ep = &fixture.endpoints[index];
	good = ep->desc;
	route = index == INTERRUPT_IN ? &fixture.dev.ep_in[5] : &fixture.dev.ep_out[4];

	*route = NULL;
	check_preflight_rejection(&fixture);
	other_interface = *ep;
	*route = &other_interface;
	check_preflight_rejection(&fixture);
	*route = ep;

	ep->enabled = false;
	check_preflight_rejection(&fixture);
	ep->enabled = true;
	ep->desc.bEndpointAddress ^= USB_DIR_IN;
	check_preflight_rejection(&fixture);
	ep->desc = good;
	ep->desc.bEndpointAddress |= 0x10;
	check_preflight_rejection(&fixture);
	ep->desc = good;
	ep->desc.bmAttributes = 2;
	check_preflight_rejection(&fixture);
	ep->desc = good;
	ep->desc.bInterval = 0;
	check_preflight_rejection(&fixture);
	ep->desc = good;
	ep->desc.wMaxPacketSize = 0;
	check_preflight_rejection(&fixture);

	/* Endpoint 4 can fit the first request, so preflight must also check the later width. */
	ep->desc.wMaxPacketSize = 0x1800 | (good.wMaxPacketSize - 1);
	check_preflight_rejection(&fixture);
}

typedef int (*interrupt_helper)(struct usb_interface *, u8, void *, size_t, int *);

static void check_invalid_argument(interrupt_helper submit, struct fixture *fixture,
				   u8 endpoint, void *data, size_t capacity)
{
	int actual = -1;

	calls = 0;
	assert(submit(&fixture->intf, endpoint, data, capacity, &actual) == -EINVAL);
	assert(actual == 0);
	assert(calls == 0);
}

static void check_argument_guards(void)
{
	struct fixture fixture;
	u8 data[LEAN_COMMAND_CAPACITY];

	init_fixture(&fixture);
	check_invalid_argument(lean_in, &fixture, 0x85, data, LEAN_RESPONSE_SIZE - 1);
	check_invalid_argument(lean_out_3, &fixture, 0x04, data, sizeof(data) - 1);
	check_invalid_argument(lean_in, &fixture, 0x85, NULL, sizeof(data));
	check_invalid_argument(lean_in, &fixture, 0x04, data, sizeof(data));
	check_invalid_argument(lean_out_3, &fixture, 0x85, data, sizeof(data));

	calls = 0;
	assert(lean_in(&fixture.intf, 0x85, data, sizeof(data), NULL) == -EINVAL);
	assert(calls == 0);

	fixture.endpoints[INTERRUPT_OUT].desc.wMaxPacketSize = 4;
	check_invalid_argument(lean_out_3, &fixture, 0x04, data, sizeof(data));
}

int main(void)
{
	struct fixture fixture;

	run_cases();
	check_endpoint_rejections(INTERRUPT_OUT);
	check_endpoint_rejections(INTERRUPT_IN);
	init_fixture(&fixture);
	fixture.dev.ep_out[2] = NULL;
	check_preflight_rejection(&fixture);
	check_argument_guards();
	puts("Generated USB interrupt commands match the Lean transaction model");
}
