import Driver.Linux.Usb.Interface
import Driver.Subsystems.Usb.Ecm
import Driver.Subsystems.Usb.Name

namespace Driver.Linux.Usb

open Driver.Usb

/-- Receive and transmit use the same lowered frame policy. Linux supplies a
complete Ethernet frame and skb_copy_bits handles non-linear storage. -/
def emitEcmPolicy {spec : Ecm.Device} (driver : Ecm.FrameDriver spec) : String :=
  let expr := driver.policy.expr spec.transport.segment
  lines [s!"#define LEAN_ECM_SEGMENT {spec.transport.segment.val}U",
    "static bool lean_ecm_accept(u32 v0, u32 v1)", "{",
    tab ++ "(void)v1;", tab ++ "return " ++ printExpr (lowerExpr expr) ++ ";", "}", ""] ++
r#"static bool lean_ecm_frame(const struct sk_buff *skb)
{
	__be16 protocol;

	if (!skb || skb->len < ETH_HLEN || skb->len > LEAN_ECM_SEGMENT)
		return false;
	if (skb_copy_bits(skb, 12, &protocol, sizeof(protocol)))
		return false;
	return lean_ecm_accept(skb->len, be16_to_cpu(protocol));
}

static int lean_ecm_rx(struct usbnet *dev, struct sk_buff *skb)
{
	return lean_ecm_frame(skb);
}

static struct sk_buff *lean_ecm_tx(struct usbnet *dev, struct sk_buff *skb, gfp_t flags)
{
	if (lean_ecm_frame(skb))
		return skb;
	dev_kfree_skb_any(skb);
	return NULL;
}

"#

/-- Check the union selected by the native CDC parser, an idle alternate setting and exactly
one data alternate setting. usbnet_cdc_bind owns all claims, switching, MAC
retrieval and filter setup. Its paired unbind also handles sibling teardown. -/
def emitEcmProbe (t : Ecm.Transport) : String :=
  lines [s!"#define LEAN_ECM_CONTROL {t.control.toNat}U", s!"#define LEAN_ECM_DATA {t.data.toNat}U",
    s!"#define LEAN_ECM_ACTIVE {t.activeAlt.val}U",
    s!"#define LEAN_ECM_RX {wordLiteral (128 + t.rxEndpoint.val)}",
    s!"#define LEAN_ECM_TX {wordLiteral t.txEndpoint.val}", ""] ++
r#"static bool lean_ecm_endpoint(const struct usb_host_endpoint *ep, u8 address)
{
	return ep->desc.bEndpointAddress == address &&
	       ep->desc.bmAttributes == USB_ENDPOINT_XFER_BULK &&
	       usb_endpoint_maxp(&ep->desc);
}

static bool lean_ecm_pair(const struct usb_host_endpoint *in, const struct usb_host_endpoint *out)
{
	return lean_ecm_endpoint(in, LEAN_ECM_RX) && lean_ecm_endpoint(out, LEAN_ECM_TX);
}

static int lean_ecm_bind(struct usbnet *dev, struct usb_interface *intf)
{
	struct usb_host_interface *control = intf->cur_altsetting;
	struct usb_cdc_parsed_header header = {};
	const struct usb_cdc_union_desc *group;
	const struct usb_cdc_ether_desc *ether;
	struct usb_host_interface *idle, *active;
	struct usb_host_endpoint *a, *b, *in, *out;
	struct usb_interface *data;
	int ret;

	if (control->desc.bAlternateSetting || control->extralen <= 0 ||
	    cdc_parse_cdc_header(&header, intf, control->extra, control->extralen) < 0)
		return -ENODEV;
	group = header.usb_cdc_union_desc;
	ether = header.usb_cdc_ether_desc;
	if (!header.usb_cdc_header_desc || !group || group->bLength != sizeof(*group) ||
	    group->bMasterInterface0 != LEAN_ECM_CONTROL ||
	    group->bSlaveInterface0 != LEAN_ECM_DATA ||
	    !ether || !ether->iMACAddress || le16_to_cpu(ether->wMaxSegmentSize) != LEAN_ECM_SEGMENT)
		return -ENODEV;
	data = usb_ifnum_to_if(dev->udev, LEAN_ECM_DATA);
	if (!data || data == intf || data->num_altsetting != 2)
		return -ENODEV;
	idle = usb_altnum_to_altsetting(data, 0);
	active = usb_altnum_to_altsetting(data, LEAN_ECM_ACTIVE);
	if (!idle || idle->desc.bNumEndpoints || idle->desc.bInterfaceClass != USB_CLASS_CDC_DATA ||
	    !active || active->desc.bNumEndpoints != 2 ||
	    active->desc.bInterfaceClass != USB_CLASS_CDC_DATA)
		return -ENODEV;
	a = &active->endpoint[0];
	b = &active->endpoint[1];
	if (!lean_ecm_pair(a, b) && !lean_ecm_pair(b, a))
		return -ENODEV;

	ret = usbnet_cdc_bind(dev, intf);
	if (ret)
		return ret;
	in = usb_pipe_endpoint(dev->udev, dev->in);
	out = usb_pipe_endpoint(dev->udev, dev->out);
	if (data->cur_altsetting != active || !in || !out || !in->enabled || !out->enabled ||
	    !((in == a && out == b) || (in == b && out == a)) || !lean_ecm_pair(in, out)) {
		usbnet_cdc_unbind(dev, intf);
		return -ENODEV;
	}
	/* Keep RX independent of local MTU changes. Leave room to consume
	 * the delimiter of a maximum frame ending on a packet boundary.
	 */
	dev->net->max_mtu = LEAN_ECM_SEGMENT - ETH_HLEN;
	dev->rx_urb_size = LEAN_ECM_SEGMENT + 1;
	return 0;
}

"#

def emitEcmBinding (t : Ecm.Transport) : String :=
  emitEcmProbe t ++
r#"static const struct driver_info lean_ecm_info = {
	.description = LEAN_NAME,
	.flags = FLAG_ETHER | FLAG_POINTTOPOINT | FLAG_SEND_ZLP,
	.bind = lean_ecm_bind,
	.unbind = usbnet_cdc_unbind,
	.status = usbnet_cdc_status,
	.set_rx_mode = usbnet_cdc_update_filter,
	.manage_power = usbnet_manage_power,
	.rx_fixup = lean_ecm_rx,
	.tx_fixup = lean_ecm_tx,
};

static const struct usb_device_id lean_ids[] = {
"# ++
  indented (emitInterfaceMatch t.matchControl "(kernel_ulong_t)&lean_ecm_info" ++ ",") ++
r#"	{}
};
MODULE_DEVICE_TABLE(usb, lean_ids);

static struct usb_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_ids,
	.no_dynamic_id = 1,
	.probe = usbnet_probe,
	.disconnect = usbnet_disconnect,
	.suspend = usbnet_suspend,
	.resume = usbnet_resume,
	.reset_resume = usbnet_resume,
	.supports_autosuspend = 1,
	.disable_hub_initiated_lpm = 1,
};
module_usb_driver(lean_driver);
MODULE_DESCRIPTION("Lean USB CDC Ethernet driver");
MODULE_LICENSE("GPL");
"#

def emitEcm {spec : Ecm.Device} (name : DriverName) (program : Ecm.FrameDriver spec) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only",
    "/* Generated two-interface CDC Ethernet driver. */",
    "#include <linux/module.h>", "#include <linux/netdevice.h>", "#include <linux/etherdevice.h>",
    "#include <linux/mii.h>", "#include <linux/usb.h>", "#include <linux/usb/cdc.h>", "#include <linux/usb/usbnet.h>", "",
    "#define LEAN_NAME " ++ quoted name.val, ""] ++
  emitEcmPolicy program ++ emitEcmBinding spec.transport

end Driver.Linux.Usb
