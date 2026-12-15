// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;

#define USB_DEVICE_ID_MATCH_VENDOR 0x0001
#define USB_DEVICE_ID_MATCH_PRODUCT 0x0002
#define USB_DEVICE_ID_MATCH_DEVICE (USB_DEVICE_ID_MATCH_VENDOR | USB_DEVICE_ID_MATCH_PRODUCT)
#define USB_DEVICE_ID_MATCH_INT_CLASS 0x0080
#define USB_DEVICE_ID_MATCH_INT_SUBCLASS 0x0100
#define USB_DEVICE_ID_MATCH_INT_PROTOCOL 0x0200
#define USB_DEVICE_ID_MATCH_INT_INFO \
	(USB_DEVICE_ID_MATCH_INT_CLASS | USB_DEVICE_ID_MATCH_INT_SUBCLASS | USB_DEVICE_ID_MATCH_INT_PROTOCOL)
#define USB_DEVICE_ID_MATCH_INT_NUMBER 0x0400
#define USB_DIR_IN 0x80
#define USB_ENDPOINT_NUMBER_MASK 0x0f
#define USB_ENDPOINT_XFER_BULK 2

#define le16_to_cpu(value) (value)
#define min(a, b) ((a) < (b) ? (a) : (b))

struct usb_device_id {
	u16 match_flags, idVendor, idProduct;
	u8 bInterfaceNumber, bInterfaceClass, bInterfaceSubClass, bInterfaceProtocol;
	unsigned long driver_info;
};

struct usb_endpoint_descriptor {
	u8 bEndpointAddress, bmAttributes;
	u16 wMaxPacketSize;
};

struct usb_host_endpoint {
	struct usb_endpoint_descriptor desc;
	bool enabled;
};

struct usb_device {
	u16 vendor, product;
	struct usb_host_endpoint *ep_in[16], *ep_out[16];
};

struct usb_host_interface {
	struct {
		u8 bNumEndpoints, bInterfaceNumber, bInterfaceClass, bInterfaceSubClass, bInterfaceProtocol;
	} desc;
	struct usb_host_endpoint *endpoint;
};

struct usb_interface {
	struct usb_device *udev;
	struct usb_host_interface *cur_altsetting;
};

struct usb_serial {
	struct usb_interface *interface;
};

static struct usb_device *interface_to_usbdev(struct usb_interface *intf)
{
	return intf->udev;
}

static struct usb_host_endpoint **pipe_slot(struct usb_device *dev, unsigned int pipe)
{
	struct usb_host_endpoint **endpoints = pipe & USB_DIR_IN ? dev->ep_in : dev->ep_out;

	return &endpoints[pipe & USB_ENDPOINT_NUMBER_MASK];
}

static struct usb_host_endpoint *usb_pipe_endpoint(struct usb_device *dev, unsigned int pipe)
{
	return *pipe_slot(dev, pipe);
}

#define usb_sndbulkpipe(dev, ep) (ep)
#define usb_rcvbulkpipe(dev, ep) (USB_DIR_IN | (ep))

static const struct usb_device_id *usb_match_id(struct usb_interface *intf,
						const struct usb_device_id *id)
{
	const struct usb_host_interface *alt = intf->cur_altsetting;

	for (; id->match_flags || id->driver_info; id++) {
		u16 flags = id->match_flags;

		if ((flags & USB_DEVICE_ID_MATCH_VENDOR) && id->idVendor != intf->udev->vendor)
			continue;
		if ((flags & USB_DEVICE_ID_MATCH_PRODUCT) && id->idProduct != intf->udev->product)
			continue;
		if ((flags & USB_DEVICE_ID_MATCH_INT_NUMBER) &&
		    id->bInterfaceNumber != alt->desc.bInterfaceNumber)
			continue;
		if ((flags & USB_DEVICE_ID_MATCH_INT_CLASS) &&
		    id->bInterfaceClass != alt->desc.bInterfaceClass)
			continue;
		if ((flags & USB_DEVICE_ID_MATCH_INT_SUBCLASS) &&
		    id->bInterfaceSubClass != alt->desc.bInterfaceSubClass)
			continue;
		if ((flags & USB_DEVICE_ID_MATCH_INT_PROTOCOL) &&
		    id->bInterfaceProtocol != alt->desc.bInterfaceProtocol)
			continue;
		return id;
	}
	return NULL;
}

struct tty_port {
	u8 bytes[64];
	size_t length, pushes;
	const u8 *input;
	unsigned int actual;
};

static size_t tty_insert_flip_string(struct tty_port *port, const u8 *data, size_t length)
{
	assert(length && data >= port->input && data + length <= port->input + port->actual);
	assert(length <= sizeof(port->bytes) - port->length);
	memcpy(port->bytes + port->length, data, length);
	port->length += length;
	return length;
}

static void tty_flip_buffer_push(struct tty_port *port)
{
	port->pushes++;
}

static void check_receive(int status, unsigned int actual, const u8 *data,
			  unsigned int buffer_length, const u8 *expected, size_t count);
static void check_probe(u16 vendor, u16 product, u8 class, u8 subclass, u8 protocol, u8 number,
			const struct usb_endpoint_descriptor *descriptors, u8 count, bool accepted);

#include "usb_serial_cases.inc"

static void check_receive(int status, unsigned int actual, const u8 *data,
			  unsigned int buffer_length, const u8 *expected, size_t count)
{
	struct tty_port port = { .input = data, .actual = min(actual, buffer_length) };

	lean_serial_receive(&port, data, status, actual, buffer_length);
	assert(port.length == count);
	assert(port.pushes == (count != 0));
	assert(!memcmp(port.bytes, expected, count));
}

static void check_probe(u16 vendor, u16 product, u8 class, u8 subclass, u8 protocol, u8 number,
			const struct usb_endpoint_descriptor *descriptors, u8 count, bool accepted)
{
	const struct usb_device_id dynamic_id = { .driver_info = 1 };
	struct usb_host_endpoint endpoints[3];
	struct usb_host_interface alt = {
		.desc = { count, number, class, subclass, protocol }, .endpoint = endpoints,
	};
	struct usb_device dev = { .vendor = vendor, .product = product };
	struct usb_interface intf = { &dev, &alt };
	struct usb_serial serial = { &intf };
	unsigned int i;

	assert(count <= sizeof(endpoints) / sizeof(endpoints[0]));
	for (i = 0; i < count; i++) {
		endpoints[i] = (struct usb_host_endpoint){ descriptors[i], true };
		*pipe_slot(&dev, descriptors[i].bEndpointAddress) = &endpoints[i];
	}
	assert(lean_serial_probe(&serial, &dynamic_id) == (accepted ? 0 : -ENODEV));
	if (!accepted)
		return;
	for (i = 0; i < count; i++) {
		struct usb_host_endpoint *endpoint = &endpoints[i];
		struct usb_host_endpoint **slot = pipe_slot(&dev, endpoint->desc.bEndpointAddress);
		struct usb_host_endpoint other_interface = *endpoint;

		endpoint->enabled = false;
		assert(lean_serial_probe(&serial, &dynamic_id) == -ENODEV);
		endpoint->enabled = true;
		*slot = NULL;
		assert(lean_serial_probe(&serial, &dynamic_id) == -ENODEV);
		*slot = &other_interface;
		assert(lean_serial_probe(&serial, &dynamic_id) == -ENODEV);
		*slot = endpoint;
	}
}

int main(void)
{
	run_cases();
	puts("Generated USB serial probe and packet payloads match the Lean model");
}
