import Driver.Linux.Usb.Interface
import Driver.Subsystems.Usb.Commands
import Driver.Subsystems.Usb.Name

namespace Driver.Linux.Usb

open Driver.Usb.Commands

private def outputName (index : Nat) : String := s!"lean_out_{index}"

private def pipeName : Driver.Usb.Interface.MessageKind → String
  | .bulk => "lean_bulk_pipe"
  | .interrupt => "lean_interrupt_pipe"

private def emitOutput (index : Nat) : Output → String
  | .control setup payload =>
    emitControl (outputName index) (setup.requestFor payload.val.length payload.property)
  | .bulk _ timeout payload =>
    emitBulkUsing (outputName index) (bulkRequest .out payload.val.length payload.property timeout) (pipeName .bulk)
  | .interrupt _ timeout payload =>
    emitMessageUsing (outputName index)
      (messageRequest .interrupt .out payload.val.length payload.property timeout) (pipeName .interrupt)

private def emitResponse (width : ResponseWidth) : Input → String
  | .control setup => emitControl "lean_in" (setup.requestFor width.val width.property.2)
  | .bulk _ timeout =>
    emitBulkUsing "lean_in" (bulkRequest .in width.val width.property.2 timeout) (pipeName .bulk)
  | .interrupt _ timeout =>
    emitMessageUsing "lean_in" (messageRequest .interrupt .in width.val width.property.2 timeout)
      (pipeName .interrupt)

private def controlCall (name : String) : List String :=
  [s!"ret = {name}(intf, data, LEAN_COMMAND_CAPACITY);",
    "ret = lean_exact(ret < 0 ? ret : 0, ret, width);"]

private def messageCall (name : String) (address : Nat) : List String :=
  [s!"ret = {name}(intf, {wordLiteral address}, data, LEAN_COMMAND_CAPACITY, &actual);",
    "ret = lean_exact(ret, actual, width);"]

private def checkResult : List String :=
  ["if (ret)", tab ++ "return ret;"]

private def emitPayload (index : Nat) (output : Output) : String :=
  if output.bytes.isEmpty then "" else
    let bytes := ", ".intercalate (output.bytes.map (wordLiteral ∘ UInt8.toNat))
    line (s!"static const u8 lean_payload_{index}[] = " ++ "{ " ++ bytes ++ " };")

private def runOutput (index : Nat) (output : Output) : String :=
  let payload := if output.bytes.isEmpty then [] else
    [s!"memcpy(data, lean_payload_{index}, sizeof(lean_payload_{index}));"]
  let call := match output with
    | .control .. => controlCall (outputName index)
    | .bulk endpoint .. => messageCall (outputName index) endpoint.address
    | .interrupt endpoint .. => messageCall (outputName index) endpoint.address
  lines (([s!"width = {output.width};"] ++ payload ++ call ++ checkResult).map (tab ++ ·))

private def emitRequirement (req : Requirement) : String :=
  let (address, width) := match req with
    | .bulk ep => (ep.address, 0)
    | .interrupt ep width => (ep.address, width)
  let lookup := messageLookup req.kind (pipeName req.kind) (wordLiteral address) width
  indented s!"if (!{lookup})" ++ cLine (tab ++ tab) "return false;"

private def emitEndpointValidation (required : List Requirement) : String :=
  String.join ((required.map Requirement.kind).eraseDups.map fun kind =>
    emitMessagePipe (pipeName kind) kind) ++
  lines ["static bool lean_endpoints_valid(struct usb_interface *intf)", "{"] ++
  String.join (required.map emitRequirement) ++
  lines [tab ++ "return true;", "}", ""]

private def emitByteCheck {width : Nat} (check : ByteCheck width) : String :=
  lines [tab ++ s!"if (data[{check.index.val}] != {wordLiteral check.value.toNat})",
    tab ++ tab ++ "return -EBADMSG;"]

/-- The generated sequence runs under the USB device lock in task context.
The caller owns a kmalloc-backed DMA buffer and a response-sized destination. -/
def emitCommandTransaction {device : Device} (driver : CommandDriver device) : String :=
  let profile := driver.profile
  let width := device.responseWidth
  let capacity := profile.capacity
  let required := profile.requirements
  let setup := profile.steps
  let call := match profile.response with
    | .control .. => controlCall "lean_in"
    | .bulk ep _ => messageCall "lean_in" ep.address
    | .interrupt ep _ => messageCall "lean_in" ep.address
  lines [s!"#define LEAN_COMMAND_CAPACITY {capacity}", s!"#define LEAN_RESPONSE_SIZE {width.val}", "",
    "static int lean_exact(int status, int actual, int width)", "{",
    tab ++ "if (status)", tab ++ tab ++ "return status;",
    tab ++ "return actual == width ? 0 : -EREMOTEIO;", "}", ""] ++
  emitEndpointValidation required ++
  String.join (setup.map (fun (output, index) => emitOutput index output ++ emitPayload index output)) ++
  emitResponse width profile.response ++
  lines ["static int lean_transaction(struct usb_interface *intf, u8 *data, char *out)", "{",
    tab ++ (if required.isEmpty then "int ret, width;" else "int ret, width, actual;"), "",
    tab ++ "if (!lean_endpoints_valid(intf))", tab ++ tab ++ "return -ENODEV;"] ++
  String.join (setup.map (fun (output, index) => runOutput index output)) ++
  lines ((["width = LEAN_RESPONSE_SIZE;"] ++ call ++ checkResult).map (tab ++ ·)) ++
  String.join (driver.checks.val.map emitByteCheck) ++
  lines [tab ++ "memcpy(out, data, LEAN_RESPONSE_SIZE);", tab ++ "return LEAN_RESPONSE_SIZE;", "}", ""]

def emitCommands {device : Device} (name : Driver.Usb.DriverName)
    (driver : CommandDriver device) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only",
    "/* Generated USB synchronous command driver. */",
    "#include <linux/module.h>", "#include <linux/slab.h>", "#include <linux/sysfs.h>",
    "#include <linux/usb.h>", "", "#define LEAN_NAME " ++ quoted name.val, ""] ++
  emitCommandTransaction driver ++
r#"static ssize_t command_response_read(struct file *file, struct kobject *kobj,
				     const struct bin_attribute *attr, char *buf,
				     loff_t offset, size_t count)
{
	struct usb_interface *intf = to_usb_interface(kobj_to_dev(kobj));
	struct usb_device *udev = interface_to_usbdev(intf);
	u8 *data;
	int ret;

	if (offset < 0)
		return -EINVAL;
	if (offset || !count)
		return 0;
	if (count < LEAN_RESPONSE_SIZE)
		return -EINVAL;

	/* Unbind takes this lock before draining the active sysfs method.
	 * A blocking lock acquisition here would deadlock with unbind.
	 */
	if (!usb_trylock_device(udev))
		return -EBUSY;
	ret = -ENODEV;
	if (READ_ONCE(udev->state) != USB_STATE_CONFIGURED)
		goto unlock;
	ret = -ENOMEM;
	data = kmalloc(LEAN_COMMAND_CAPACITY, GFP_NOIO);
	if (!data)
		goto unlock;
	ret = lean_transaction(intf, data, buf);
	kfree(data);
unlock:
	usb_unlock_device(udev);
	return ret;
}

static BIN_ATTR_ADMIN_RO(command_response, LEAN_RESPONSE_SIZE);

static int lean_probe(struct usb_interface *intf, const struct usb_device_id *id)
{
	if (!lean_endpoints_valid(intf))
		return -ENODEV;
	return sysfs_create_bin_file(&intf->dev.kobj, &bin_attr_command_response);
}

static void lean_disconnect(struct usb_interface *intf)
{
	sysfs_remove_bin_file(&intf->dev.kobj, &bin_attr_command_response);
}

static const struct usb_device_id lean_ids[] = {
"# ++
  indented (emitInterfaceMatch device.id ++ ",") ++
r#"
	{}
};
MODULE_DEVICE_TABLE(usb, lean_ids);

static struct usb_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_ids,
	.probe = lean_probe,
	.disconnect = lean_disconnect,
	.no_dynamic_id = 1,
};
module_usb_driver(lean_driver);
MODULE_DESCRIPTION("Lean USB command response driver");
MODULE_LICENSE("GPL");
"#

end Driver.Linux.Usb
