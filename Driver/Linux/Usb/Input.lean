import Driver.Linux.Input
import Driver.Linux.Usb.Interrupt

namespace Driver.Linux.Usb

open Driver.Usb

/-- Compose interrupt-IN transport and input sink with a certified decoder.
Only the advertised interface and report specification vary by device. -/
def emitInput {spec : InputDevice} (name : String) (driver : InputDriver spec) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only",
    "/* Generated USB interrupt-IN input driver. */",
    "#include <linux/input.h>", "#include <linux/module.h>",
    "#include <linux/mutex.h>", "#include <linux/usb.h>",
    "#include <linux/usb/input.h>", "", "#define LEAN_NAME " ++ quoted name] ++
  emitStream spec.stream ++ Input.emitReport driver ++
r#"static int lean_open(struct input_dev *input)
{
	return lean_start(input_get_drvdata(input));
}

static void lean_close(struct input_dev *input)
{
	lean_stop(input_get_drvdata(input), false);
}

static int lean_probe(struct usb_interface *intf, const struct usb_device_id *id)
{
	struct lean_stream *s;
	struct input_dev *input;
	int err;

	s = devm_kzalloc(&intf->dev, sizeof(*s), GFP_KERNEL);
	if (!s)
		return -ENOMEM;
	input = input_allocate_device();
	if (!input)
		return -ENOMEM;
	err = lean_stream_init(intf, s, input, lean_report);
	if (err)
		goto free_input;
	input->name = LEAN_NAME;
	usb_to_input_id(interface_to_usbdev(intf), &input->id);
	input->dev.parent = &intf->dev;
	input->open = lean_open;
	input->close = lean_close;
	input_set_drvdata(input, s);
"# ++
  String.join (driver.fields.map Input.capability) ++
r#"	err = input_register_device(input);
	if (err) {
		usb_free_urb(s->urb);
		goto free_input;
	}
	usb_set_intfdata(intf, s);
	return 0;
free_input:
	input_free_device(input);
	return err;
}

static void lean_disconnect(struct usb_interface *intf)
{
	struct lean_stream *s = usb_get_intfdata(intf);

	usb_set_intfdata(intf, NULL);
	lean_stop(s, true);
	input_unregister_device(s->context);
	usb_free_urb(s->urb);
}

static int lean_suspend(struct usb_interface *intf, pm_message_t message)
{
	return lean_pause(usb_get_intfdata(intf), false);
}

static int lean_resume(struct usb_interface *intf)
{
	return lean_wake(usb_get_intfdata(intf));
}

static int lean_pre_reset(struct usb_interface *intf)
{
	return lean_pause(usb_get_intfdata(intf), true);
}

static int lean_post_reset(struct usb_interface *intf)
{
	return lean_recover(usb_get_intfdata(intf), false);
}

static int lean_reset_resume(struct usb_interface *intf)
{
	return lean_recover(usb_get_intfdata(intf), true);
}

static const struct usb_device_id lean_ids[] = {
"# ++
  indented (emitInterfaceMatch spec.stream.id ++ ",") ++
r#"	{}
};
MODULE_DEVICE_TABLE(usb, lean_ids);

static struct usb_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_ids,
	.no_dynamic_id = 1,
	.probe = lean_probe,
	.disconnect = lean_disconnect,
	.suspend = lean_suspend,
	.resume = lean_resume,
	.pre_reset = lean_pre_reset,
	.post_reset = lean_post_reset,
	.reset_resume = lean_reset_resume,
};
module_usb_driver(lean_driver);
MODULE_DESCRIPTION("Lean USB interrupt input driver");
MODULE_LICENSE("GPL");
"#

end Driver.Linux.Usb
