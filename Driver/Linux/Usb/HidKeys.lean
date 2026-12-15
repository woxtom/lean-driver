import Driver.Linux.Input
import Driver.Subsystems.Usb.HidKeys
import Driver.Subsystems.Usb.Name

namespace Driver.Linux.Usb

open Driver.Usb

/-- This hook is called at setup time. Unknown usages are explicitly
ignored. The native HID parser remains responsible for report processing. -/
def emitHidKeyPolicy {spec : HidKeys.Device} (driver : HidKeys.KeyDriver spec) : String :=
  lines ["static int lean_hid_lookup(u32 v0)", "{"] ++
  String.join (driver.mappings.map fun m =>
    indented ("if (" ++ printExpr (lowerExpr m.test) ++ ")") ++
    indented (tab ++ "return " ++ Input.keyName m.key ++ ";")) ++
  lines [tab ++ "return -1;", "}", ""] ++
r#"static int lean_hid_map(struct hid_device *hdev, struct hid_input *hi,
			struct hid_field *field, struct hid_usage *usage,
			unsigned long **bit, int *max)
{
	int key;

	if (field->report_type != HID_INPUT_REPORT ||
	    (field->flags & HID_MAIN_ITEM_RELATIVE) ||
	    ((field->flags & HID_MAIN_ITEM_VARIABLE) &&
	     (field->logical_minimum != 0 || field->logical_maximum != 1)))
		return -1;
	key = lean_hid_lookup(usage->hid);
	if (key < 0 || test_bit(key, hi->input->keybit))
		return -1;
	hid_map_usage(hi, usage, bit, max, EV_KEY, key);
	return 1;
}

"#

def emitHidKeys {spec : HidKeys.Device} (name : DriverName) (driver : HidKeys.KeyDriver spec) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only",
    "/* Generated USB HID usage policy. Native HID owns report and transport state. */",
    "#include <linux/module.h>", "#include <linux/usb.h>", "#include <linux/hid.h>",
    "#include <linux/input.h>", "",
    "#define LEAN_NAME " ++ quoted name.val,
    "#define LEAN_VID " ++ wordLiteral spec.id.vendor.toNat,
    "#define LEAN_PID " ++ wordLiteral spec.id.product.toNat,
    "#define LEAN_IFNUM " ++ wordLiteral spec.number.toNat, ""] ++
  emitHidKeyPolicy driver ++
  lines ["static const unsigned int lean_keys[] = {",
    tab ++ ", ".intercalate (driver.mappings.map fun m => Input.keyName m.key), "};", ""] ++
r#"static bool lean_hid_has_key(struct hid_device *hdev, unsigned int key)
{
	struct hid_input *hi;

	list_for_each_entry(hi, &hdev->inputs, list) {
		if (test_bit(key, hi->input->keybit))
			return true;
	}
	return false;
}

static int lean_hid_probe(struct hid_device *hdev, const struct hid_device_id *id)
{
	struct usb_interface *intf;
	struct usb_device *udev;
	unsigned int i;
	int err;

	/* Recheck even on a dynamic HID ID. Validate the transport before
	 * interpreting the parent as a usb_interface.
	 */
	if (!hid_is_usb(hdev) || hdev->bus != BUS_USB || hdev->group != HID_GROUP_GENERIC ||
	    hdev->vendor != LEAN_VID || hdev->product != LEAN_PID)
		return -ENODEV;
	intf = to_usb_interface(hdev->dev.parent);
	udev = interface_to_usbdev(intf);
	if (!udev->actconfig || udev->actconfig->desc.bNumInterfaces != 1 ||
	    intf->cur_altsetting->desc.bInterfaceNumber != LEAN_IFNUM)
		return -ENODEV;
	err = hid_parse(hdev);
	if (err)
		return err;
	err = hid_hw_start(hdev, HID_CONNECT_HIDINPUT);
	if (err)
		return err;
	if (!(hdev->claimed & HID_CLAIMED_INPUT))
		goto incomplete;
	for (i = 0; i < ARRAY_SIZE(lean_keys); i++)
		if (!lean_hid_has_key(hdev, lean_keys[i]))
			goto incomplete;
	return 0;

incomplete:
	hid_hw_stop(hdev);
	return -ENODEV;
}

static void lean_hid_remove(struct hid_device *hdev)
{
	hid_hw_stop(hdev);
}

#ifdef CONFIG_PM
static int lean_hid_reset_resume(struct hid_device *hdev)
{
	hidinput_reset_resume(hdev);
	return 0;
}
#endif

static const struct hid_device_id lean_hid_ids[] = {
	{ HID_USB_DEVICE(LEAN_VID, LEAN_PID), .group = HID_GROUP_GENERIC },
	{}
};
MODULE_DEVICE_TABLE(hid, lean_hid_ids);

static struct hid_driver lean_hid_driver = {
	.name = LEAN_NAME,
	.id_table = lean_hid_ids,
	.probe = lean_hid_probe,
	.remove = lean_hid_remove,
	.input_mapping = lean_hid_map,
#ifdef CONFIG_PM
	.reset_resume = lean_hid_reset_resume,
#endif
};
module_hid_driver(lean_hid_driver);
MODULE_DESCRIPTION("Lean USB HID key mapping driver");
MODULE_LICENSE("GPL");
"#

end Driver.Linux.Usb
