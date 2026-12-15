import Driver.Backend.EmitC
import Driver.Subsystems.Usb.Interface

namespace Driver.Linux.Usb

open Driver.Usb.Interface

/-- A nonzero driver_info keeps a class-zero entry distinct from the table
terminator even when the vendor and product are zero. -/
def emitInterfaceMatch (spec : Match) (driverInfo : String := "1") : String :=
  let flags := ["USB_DEVICE_ID_MATCH_INT_INFO"] ++
    (if spec.device.isSome then ["USB_DEVICE_ID_MATCH_DEVICE"] else []) ++
    (if spec.number.isSome then ["USB_DEVICE_ID_MATCH_INT_NUMBER"] else [])
  let fields := [".match_flags = " ++ " | ".intercalate flags,
    ".bInterfaceClass = " ++ wordLiteral spec.interfaceClass.toNat,
    ".bInterfaceSubClass = " ++ wordLiteral spec.interfaceSubClass.toNat,
    ".bInterfaceProtocol = " ++ wordLiteral spec.interfaceProtocol.toNat] ++
    (match spec.device with
      | none => []
      | some id => [".idVendor = " ++ wordLiteral id.vendor.toNat,
                    ".idProduct = " ++ wordLiteral id.product.toNat]) ++
    (match spec.number with
      | none => []
      | some n => [".bInterfaceNumber = " ++ wordLiteral n.toNat]) ++
    [".driver_info = " ++ driverInfo]
  "{\n\t\t" ++ ",\n\t\t".intercalate fields ++ ",\n\t}"

/-- Find the first qualifying endpoint on the current alternate setting.
    The returned descriptor is borrowed from the interface. -/
def emitInterruptInSelector (name : String) (spec : InterruptIn) : String :=
  let numberCheck := match spec.number with
    | none => ""
    | some n => s!"usb_endpoint_num(ep) == {n.val} && "
  lines [s!"static inline struct usb_endpoint_descriptor *{name}(struct usb_interface *intf)",
    "{",
    tab ++ "struct usb_host_interface *alt = intf->cur_altsetting;",
    tab ++ "struct usb_endpoint_descriptor *ep;",
    tab ++ "int i;", "",
    tab ++ "for (i = 0; i < alt->desc.bNumEndpoints; i++) {",
    tab ++ tab ++ "ep = &alt->endpoint[i].desc;",
    tab ++ tab ++ "if (usb_endpoint_num(ep) && usb_endpoint_is_int_in(ep) && ep->bInterval &&",
    tab ++ tab ++ s!"    {numberCheck}usb_endpoint_maxp(ep) >= {spec.minPacketBytes.val})",
    tab ++ tab ++ tab ++ "return ep;",
    tab ++ "}",
    tab ++ "return NULL;", "}", ""]

private def controlPipe : Direction → String
  | .out => "usb_sndctrlpipe"
  | .in => "usb_rcvctrlpipe"

private def controlIndex : ControlIndex → String
  | .fixed index => wordLiteral index.toNat
  | .interfaceNumber => "intf->cur_altsetting->desc.bInterfaceNumber"

private def controlBody (req : ControlRequest) (checkBuffer : Bool) : String :=
  let length := req.length.toNat
  let data := if length = 0 then "NULL" else "data"
  let guard := if checkBuffer && length != 0 then
      lines [tab ++ s!"if (!data || buffer_length < {length})",
        tab ++ tab ++ "return -EINVAL;"]
    else ""
  lines ["{", tab ++ "struct usb_device *udev = interface_to_usbdev(intf);",
    tab ++ "int ret;", "", tab ++ "might_sleep();"] ++ guard ++
  lines [tab ++ s!"ret = usb_control_msg(udev, {controlPipe req.direction}(udev, 0),",
    tab ++ tab ++ s!"{wordLiteral req.request.toNat}, {wordLiteral req.requestType.toNat},",
    tab ++ tab ++ s!"{wordLiteral req.value.toNat}, {controlIndex req.index},",
    tab ++ tab ++ s!"{data}, {length}, {req.timeout.val});",
    tab ++ s!"return ret > {length} ? -EOVERFLOW : ret;", "}", ""]

/-- Emit an endpoint-zero transfer with Linux's byte-count or negative-errno
    return convention. The buffer, when used, must be DMA-safe. -/
def emitControl (name : String) (req : ControlRequest) : String :=
  lines ["/* Task context. Hold the interface and alternate setting stable through the call. */",
    s!"static inline int {name}(struct usb_interface *intf, void *data, size_t buffer_length)"] ++
  controlBody req true

/-- Emit a task-context OUT request with a zero-length data stage. A successful
    call returns zero. The active interface number supplies `wIndex` when requested. -/
def emitControlOutNoData (name : String) (req : ControlOutNoData) : String :=
  lines ["/* Task context. Hold the interface and alternate setting stable through the call. */",
    s!"static inline int {name}(struct usb_interface *intf)"] ++
  controlBody req.val false

private def messageStem : MessageKind → String
  | .bulk => "bulk"
  | .interrupt => "int"

/-- Use a typed resolver for the active interface. Linux's common blocking
    helper accepts both transfer types, so require the precise kind here. -/
def emitMessagePipe (name : String) (kind : MessageKind) : String :=
  let stem := messageStem kind
  let width := if kind == .interrupt then ", unsigned int width" else ""
  let kindTest := match kind with
    | .bulk => "!usb_endpoint_xfer_bulk(&ep->desc)"
    | .interrupt => "!usb_endpoint_xfer_int(&ep->desc) || !ep->desc.bInterval ||
" ++
      tab ++ "    !usb_endpoint_maxp(&ep->desc) || usb_endpoint_maxp(&ep->desc) < width"
  lines [s!"static inline unsigned int {name}(struct usb_interface *intf, u8 address{width})", "{",
    tab ++ "struct usb_device *udev = interface_to_usbdev(intf);",
    tab ++ "struct usb_host_interface *alt = intf->cur_altsetting;",
    tab ++ "struct usb_host_endpoint *ep;",
    tab ++ "unsigned int number = address & USB_ENDPOINT_NUMBER_MASK;",
    tab ++ "unsigned int pipe;", tab ++ "int i;", "",
    tab ++ "if (!number)", tab ++ tab ++ "return 0;",
    tab ++ s!"pipe = address & USB_DIR_IN ? usb_rcv{stem}pipe(udev, number) :",
    tab ++ tab ++ tab ++ tab ++ tab ++ s!"usb_snd{stem}pipe(udev, number);",
    tab ++ "ep = usb_pipe_endpoint(udev, pipe);",
    tab ++ "if (!ep || !ep->enabled || ep->desc.bEndpointAddress != address ||",
    tab ++ "    " ++ kindTest ++ ")", tab ++ tab ++ "return 0;",
    tab ++ "for (i = 0; i < alt->desc.bNumEndpoints; i++)",
    tab ++ tab ++ "if (ep == &alt->endpoint[i])",
    tab ++ tab ++ tab ++ "return pipe;",
    tab ++ "return 0;", "}", ""]

def emitBulkPipe (name : String) : String := emitMessagePipe name .bulk

def messageLookup (kind : MessageKind) (lookup address : String) (width : Nat) : String :=
  let argument := if kind == .interrupt then s!", {width}" else ""
  s!"{lookup}(intf, {address}{argument})"

/-- Call a non-control data helper with its matching pipe type. The caller
    retains the DMA-safe buffer until return, including on timeout. -/
def emitMessageUsing {kind : MessageKind} (name : String) (req : MessageRequest kind)
    (lookup : String) : String :=
  let function := if kind == .interrupt then "usb_interrupt_msg" else "usb_bulk_msg"
  let length := req.length.val
  let data := if length = 0 then "NULL" else "data"
  let wrongDirection := match req.direction with
    | .in => "!(endpoint_address & USB_DIR_IN)"
    | .out => "endpoint_address & USB_DIR_IN"
  let guard := if length = 0 then [] else
    [tab ++ s!"if (!data || buffer_length < {length})", tab ++ tab ++ "return -EINVAL;"]
  lines ["/* Task context. Hold the interface and alternate setting stable through the call. */",
    s!"static inline int {name}(struct usb_interface *intf, u8 endpoint_address,",
    tab ++ tab ++ "void *data, size_t buffer_length, int *actual_length)",
    "{",
    tab ++ "struct usb_device *udev = interface_to_usbdev(intf);",
    tab ++ "unsigned int pipe;",
    tab ++ "int ret;", "",
    tab ++ "might_sleep();",
    tab ++ "if (!actual_length)",
    tab ++ tab ++ "return -EINVAL;",
    tab ++ "*actual_length = 0;"] ++ lines guard ++
  lines ["",
    tab ++ s!"if ({wrongDirection})", tab ++ tab ++ "return -EINVAL;",
    tab ++ "pipe = " ++ messageLookup kind lookup "endpoint_address" length ++ ";",
    tab ++ "if (!pipe)", tab ++ tab ++ "return -EINVAL;",
    tab ++ s!"ret = {function}(udev, pipe, {data}, {length}, actual_length, {req.timeout.val});",
    tab ++ s!"if (*actual_length < 0 || *actual_length > {length})" ++ " {",
    tab ++ tab ++ "*actual_length = 0;",
    tab ++ tab ++ "return -EOVERFLOW;",
    tab ++ "}",
    tab ++ "return ret;", "}", ""]

def emitBulkUsing (name : String) (req : BulkRequest) (lookup : String) : String :=
  emitMessageUsing name req lookup

/-- Emit a bulk transfer to an enabled endpoint on this interface's current
    alternate setting. The buffer, when used, must be DMA-safe. `actual_length`
    is zero before submission and can be partial on a transfer error. -/
def emitBulk (name : String) (req : BulkRequest) : String :=
  let lookup := name ++ "_pipe"
  emitBulkPipe lookup ++ emitBulkUsing name req lookup

def emitSynchronous (name : String) : SyncRequest .sleepable → String
  | .control req => emitControl name req
  | .bulk req => emitBulk name req
  | .interrupt req =>
    let lookup := name ++ "_pipe"
    emitMessagePipe lookup .interrupt ++ emitMessageUsing name req lookup

end Driver.Linux.Usb
