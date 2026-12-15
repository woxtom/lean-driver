import Driver.Linux.Usb.Interface
import Driver.Subsystems.Usb.Bulk

namespace Driver.Linux.Usb

open Driver.Usb

/-- Shared identity and descriptor check. Never trust an ID supplied by
a dynamic match, or assume a pipe still selects the same enabled endpoint. -/
def emitBulkPair (transport : Bulk.Pair) : String :=
  lines ["static const struct usb_device_id lean_bulk_ids[] = {",
    tab ++ emitInterfaceMatch transport.id.interfaceMatch ++ ",", tab ++ "{}", "};", "",
    s!"#define LEAN_BULK_RX_ADDRESS {wordLiteral transport.rxAddress.toNat}",
    s!"#define LEAN_BULK_TX_ADDRESS {wordLiteral transport.txAddress.toNat}",
    s!"#define LEAN_BULK_RX_PACKET {transport.rxPacketSize.val}U",
    s!"#define LEAN_BULK_TX_PACKET {transport.txPacketSize.val}U", ""] ++
r#"static bool lean_bulk_endpoint(struct usb_device *udev, const struct usb_host_endpoint *ep,
				 u8 address, unsigned int packet_size)
{
	unsigned int number = address & USB_ENDPOINT_NUMBER_MASK;
	unsigned int pipe = address & USB_DIR_IN ? usb_rcvbulkpipe(udev, number) :
						  usb_sndbulkpipe(udev, number);

	return ep->enabled && usb_pipe_endpoint(udev, pipe) == ep &&
	       ep->desc.bEndpointAddress == address &&
	       ep->desc.bmAttributes == USB_ENDPOINT_XFER_BULK &&
	       le16_to_cpu(ep->desc.wMaxPacketSize) == packet_size;
}

static bool lean_bulk_pair(struct usb_device *udev, const struct usb_host_endpoint *rx,
			     const struct usb_host_endpoint *tx)
{
	return lean_bulk_endpoint(udev, rx, LEAN_BULK_RX_ADDRESS, LEAN_BULK_RX_PACKET) &&
	       lean_bulk_endpoint(udev, tx, LEAN_BULK_TX_ADDRESS, LEAN_BULK_TX_PACKET);
}

static int lean_bulk_check(struct usb_interface *intf)
{
	struct usb_device *udev = interface_to_usbdev(intf);
	struct usb_host_interface *alt = intf->cur_altsetting;
	const struct usb_host_endpoint *first, *second;

	if (!usb_match_id(intf, lean_bulk_ids) || alt->desc.bNumEndpoints != 2)
		return -ENODEV;
	first = &alt->endpoint[0];
	second = &alt->endpoint[1];
	if (!lean_bulk_pair(udev, first, second) && !lean_bulk_pair(udev, second, first))
		return -ENODEV;
	return 0;
}

"#

end Driver.Linux.Usb
