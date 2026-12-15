// SPDX-License-Identifier: GPL-2.0-only
/* Exercise the emitted probe and packet hooks. Model the native CDC binder
 * as a fallible claim with an explicit, counted unbind obligation. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t __be16;
typedef uint32_t u32;
typedef unsigned int gfp_t;
#define ETH_HLEN 14
#define USB_ENDPOINT_XFER_BULK 2
#define USB_CLASS_CDC_DATA 10
#define le16_to_cpu(value) (value)

struct ep_desc { u8 bEndpointAddress, bmAttributes; uint16_t maxpacket; };
struct usb_host_endpoint { struct ep_desc desc; bool enabled; };
struct usb_host_interface {
	struct { u8 bAlternateSetting, bInterfaceClass, bNumEndpoints; } desc;
	int extralen;
	void *extra;
	struct usb_host_endpoint endpoint[2];
};
struct usb_interface { int num_altsetting; struct usb_host_interface *cur_altsetting; };
struct usb_cdc_union_desc { u8 bLength, bMasterInterface0, bSlaveInterface0; };
struct usb_cdc_ether_desc { u8 iMACAddress; uint16_t wMaxSegmentSize; };
struct usb_cdc_parsed_header {
	void *usb_cdc_header_desc;
	struct usb_cdc_union_desc *usb_cdc_union_desc;
	struct usb_cdc_ether_desc *usb_cdc_ether_desc;
};
struct net_device { unsigned int max_mtu; };
struct usbnet { void *udev; unsigned int in, out, rx_urb_size; struct net_device *net; };
struct sk_buff { u32 len; u8 bytes[1515]; };

static struct usb_host_interface idle, active;
static struct usb_interface data;
static struct usb_cdc_parsed_header parsed;
static struct usb_host_endpoint *pipes[2];
static unsigned int claims, releases, probes, frames, reads, frees;
static bool fail_bind, fail_copy, fail_parse, fail_switch;

static unsigned int usb_endpoint_maxp(const struct ep_desc *d)
{
	return d->maxpacket & 0x7ff;
}

static int cdc_parse_cdc_header(struct usb_cdc_parsed_header *h,
				struct usb_interface *intf, void *bytes, int len)
{
	*h = parsed;
	return fail_parse ? -EINVAL : 3;
}

static struct usb_interface *usb_ifnum_to_if(void *dev, u8 n)
{
	return n == 5 ? &data : NULL;
}

static struct usb_host_interface *usb_altnum_to_altsetting(struct usb_interface *intf, u8 n)
{
	assert(intf == &data);
	if (!n)
		return &idle;
	return n == active.desc.bAlternateSetting ? &active : NULL;
}

static int usbnet_cdc_bind(struct usbnet *dev, struct usb_interface *intf)
{
	if (fail_bind)
		return -EBUSY;
	assert(!claims && !releases);
	claims++;
	if (!fail_switch)
		data.cur_altsetting = &active;
	return 0;
}

static void usbnet_cdc_unbind(struct usbnet *dev, struct usb_interface *intf)
{
	assert(claims == 1 && !releases);
	releases++;
	data.cur_altsetting = &idle;
}

static struct usb_host_endpoint *usb_pipe_endpoint(void *dev, unsigned int pipe)
{
	assert(pipe < 2);
	return pipes[pipe];
}

static uint16_t be16_to_cpu(__be16 value)
{
	const u8 *bytes = (const u8 *)&value;
	return (bytes[0] << 8) | bytes[1];
}

static int skb_copy_bits(const struct sk_buff *skb, int offset, void *to, int len)
{
	assert(offset == 12 && len == 2 && skb->len >= ETH_HLEN && !frees);
	reads++;
	if (fail_copy)
		return -EFAULT;
	memcpy(to, skb->bytes + offset, len);
	return 0;
}

static void dev_kfree_skb_any(struct sk_buff *skb)
{
	assert(!frees);
	frees++;
}

static void check_bind(u8 master, u8 slave, uint16_t segment, u8 mac, u8 idle_count, u8 alt,
		       u8 count, struct ep_desc a, struct ep_desc b, bool ok);
static void check_frame(u32 len, uint16_t tag, bool ok, bool any_ok);
#include "usb_ecm_cases.inc"

static void check_bind(u8 master, u8 slave, uint16_t segment, u8 mac, u8 idle_count, u8 alt,
		       u8 count, struct ep_desc a, struct ep_desc b, bool ok)
{
	struct usb_host_interface ctrl = { .extralen = 20 };
	struct usb_interface intf = { 1, &ctrl };
	struct usb_cdc_union_desc group = { sizeof(group), master, slave };
	struct usb_cdc_ether_desc ether = { mac, segment };
	struct net_device device = { 0 };
	struct usbnet net = { .out = 1, .net = &device };
	unsigned int rx = a.bEndpointAddress & 128 ? 0 : 1;
	int ret;

	parsed = (struct usb_cdc_parsed_header){ &ctrl, &group, &ether };
	idle = (struct usb_host_interface){ .desc = { 0, 10, idle_count } };
	active = (struct usb_host_interface){ .desc = { alt, 10, count },
		.endpoint = { { a, true }, { b, true } } };
	data = (struct usb_interface){ 2, &idle };
	pipes[0] = &active.endpoint[rx];
	pipes[1] = &active.endpoint[1 - rx];
	claims = releases = 0;
	probes++;
	ret = lean_ecm_bind(&net, &intf);
	assert(ret == (ok ? 0 : -ENODEV));
	assert(claims == ok && !releases);
	assert(device.max_mtu == (ok ? 1500U : 0U));
	assert(net.rx_urb_size == (ok ? 1515U : 0U));
	if (!ok)
		return;
	usbnet_cdc_unbind(&net, &intf);
	claims = releases = 0;
	fail_parse = true;
	assert(lean_ecm_bind(&net, &intf) == -ENODEV);
	fail_parse = false;
	group.bLength++;
	assert(lean_ecm_bind(&net, &intf) == -ENODEV);
	group.bLength--;
	data.num_altsetting++;
	assert(lean_ecm_bind(&net, &intf) == -ENODEV);
	data.num_altsetting--;
	fail_bind = true;
	assert(lean_ecm_bind(&net, &intf) == -EBUSY);
	fail_bind = false;
	assert(!claims && !releases);
	/* Every failure after the native claim must release the sibling once. */
	for (int failure = 0; failure < 4; failure++) {
		claims = releases = 0;
		fail_switch = failure == 0;
		pipes[0] = failure == 1 ? NULL : &active.endpoint[rx];
		pipes[1] = &active.endpoint[failure == 2 ? rx : 1 - rx];
		pipes[1]->enabled = failure != 3;
		assert(lean_ecm_bind(&net, &intf) == -ENODEV);
		assert(claims == 1 && releases == 1 && data.cur_altsetting == &idle);
	}
}

static void check_frame(u32 len, uint16_t tag, bool ok, bool any_ok)
{
	struct sk_buff skb = { .len = len };
	skb.bytes[12] = tag >> 8;
	skb.bytes[13] = tag;
	struct sk_buff before = skb;
	for (int any = 0; any <= 1; any++) {
		unsigned int limit = any ? 82 : 1514;
		for (int failure = 0; failure <= 1; failure++) {
			bool accepted = !failure && (any ? any_ok : ok);
			reads = frees = 0;
			fail_copy = failure;
			frames++;
			assert((any ? any_rx(NULL, &skb) : lean_ecm_rx(NULL, &skb)) == accepted);
			assert(!frees);
			assert((any ? any_tx(NULL, &skb, 0) : lean_ecm_tx(NULL, &skb, 0)) ==
			       (accepted ? &skb : NULL));
			assert(frees == !accepted);
			assert(reads == (len >= ETH_HLEN && len <= limit ? 2 : 0));
			assert(!memcmp(&before, &skb, sizeof(skb)));
		}
	}
}

int main(void)
{
	assert(!lean_ecm_frame(NULL));
	assert(!lean_ecm_accept(UINT32_MAX, 0x88b5));
	run_cases();
	printf("USB CDC Ethernet passed %u descriptor cases and %u RX/TX pairs\n", probes, frames);
	return 0;
}
