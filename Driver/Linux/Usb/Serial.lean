import Driver.Linux.Usb.Bulk
import Driver.Subsystems.Usb.Name
import Driver.Subsystems.Usb.Serial

namespace Driver.Linux.Usb

open Driver.Usb

def emitSerialProbe (transport : Serial.Transport) : String :=
  emitBulkPair transport.toPair ++
r#"static int lean_serial_probe(struct usb_serial *serial, const struct usb_device_id *id)
{
	(void)id;
	return lean_bulk_check(serial->interface);
}

"#

/-- Shared by the Linux completion hook and the host differential test. -/
def emitSerialReceive {spec : Serial.Device} (decoder : Serial.Decoder spec) : String :=
  lines [s!"#define LEAN_SERIAL_RX_CAPACITY {spec.transport.rxCapacity}U",
    s!"#define LEAN_SERIAL_RX_SKIP {decoder.skip.val}U", ""] ++
r#"static void lean_serial_receive(struct tty_port *port, const u8 *data, int status,
				unsigned int actual, unsigned int buffer_length)
{
	size_t inserted = 0;
	unsigned int packet;

	if (status || actual > buffer_length || actual > LEAN_SERIAL_RX_CAPACITY)
		return;
	while (actual) {
		packet = min(LEAN_BULK_RX_PACKET, actual);
		if (packet > LEAN_SERIAL_RX_SKIP)
			inserted += tty_insert_flip_string(port, data + LEAN_SERIAL_RX_SKIP,
							   packet - LEAN_SERIAL_RX_SKIP);
		data += packet;
		actual -= packet;
	}
	if (inserted)
		tty_flip_buffer_push(port);
}

"#

/-- Compose the fixed bulk pair and certified decoder with Linux's USB serial core. -/
def emitSerial {spec : Serial.Device} (name : DriverName) (program : Serial.Decoder spec) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only",
    "/* Generated fixed USB bulk serial driver. */",
    "#include <linux/minmax.h>", "#include <linux/module.h>", "#include <linux/tty.h>",
    "#include <linux/tty_flip.h>", "#include <linux/usb.h>", "#include <linux/usb/serial.h>",
    "", "#define LEAN_NAME " ++ quoted name.val, ""] ++
  emitSerialProbe spec.transport ++ emitSerialReceive program ++
r#"MODULE_DEVICE_TABLE(usb, lean_bulk_ids);

static void lean_serial_process_read_urb(struct urb *urb)
{
	struct usb_serial_port *port = urb->context;

	lean_serial_receive(&port->port, urb->transfer_buffer, urb->status,
			    urb->actual_length, urb->transfer_buffer_length);
}

static struct usb_serial_driver lean_serial_driver = {
	.driver = { .name = LEAN_NAME },
	.description = LEAN_NAME,
	.id_table = lean_bulk_ids,
	.num_ports = 1,
	.num_bulk_in = 1,
	.num_bulk_out = 1,
	.bulk_in_size = LEAN_SERIAL_RX_CAPACITY,
	.bulk_out_size = LEAN_BULK_TX_PACKET,
	.probe = lean_serial_probe,
	.process_read_urb = lean_serial_process_read_urb,
	.throttle = usb_serial_generic_throttle,
	.unthrottle = usb_serial_generic_unthrottle,
};

static struct usb_serial_driver *const lean_serial_drivers[] = { &lean_serial_driver, NULL };
usb_serial_module_driver(LEAN_NAME, lean_serial_drivers, lean_bulk_ids);

MODULE_DESCRIPTION("Lean USB bulk serial driver");
MODULE_LICENSE("GPL");
"#

end Driver.Linux.Usb
