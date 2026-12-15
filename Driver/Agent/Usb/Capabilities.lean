import Driver.Agent.Usb.CallbackSlots
import Driver.Agent.Usb.Reference
import Lean.Data.Json

/-! The operation catalog and proof links shipped to driver authors.
A kernel symbol is a reference, never a license to splice a call into C. -/

namespace Driver.Usb

open Lean (Json toJson)

def Profile.modelType : Profile → Lean.Name
  | .interruptInput => ``InputDevice
  | .commands => ``Commands.Device
  | .channel => ``Channel.Device
  | .serial => ``Serial.Device
  | .hidKeys => ``HidKeys.Device
  | .ecm => ``Ecm.Device
  | .ohci => ``Hardware.OHCI.PciDevice

def Profile.programType : Profile → Lean.Name
  | .interruptInput => ``InputDriver
  | .commands => ``Commands.CommandDriver
  | .channel => ``Channel.PacketDriver
  | .serial => ``Serial.Decoder
  | .hidKeys => ``HidKeys.KeyDriver
  | .ecm => ``Ecm.FrameDriver
  | .ohci => ``OhciDriver

def Profile.guarantees : Profile → List Lean.Name
  | .interruptInput =>
    [``Interface.Match.acceptsClassCode, ``Interface.Match.acceptsNumber,
     ``Interface.InterruptIn.selectedEndpoint, ``InputDriver.delivered, ``InputDriver.reject,
     ``Input.loweredFrame, ``Input.absoluteBounded, ``Input.Decoder.absoluteMaximumAgrees,
     ``AsyncRequest.State.stepUsesContext, ``AsyncRequest.State.scheduleSafe,
     ``AsyncRequest.State.scheduleWhileRemoving, ``AsyncRequest.State.releasesOnlyWhenDrained,
     ``StreamLifecycle.State.stepTransferSafe, ``StreamLifecycle.State.drainRequiresQuiescence,
     ``StreamLifecycle.State.suspendClosesGate, ``StreamLifecycle.State.preResetClosesGate,
     ``StreamLifecycle.State.scheduleTransferSafe, ``StreamLifecycle.State.closeDisablesRestart,
     ``StreamLifecycle.State.resumeSubmissionRequiresReady,
     ``StreamLifecycle.State.postResetSubmissionRequiresReady,
     ``StreamLifecycle.State.resetResumeSubmissionRequiresReady,
     ``StreamLifecycle.State.stepWhileRemoving, ``StreamLifecycle.State.releaseRequiresQuiescence]
  | .commands =>
    [``Interface.SyncRequest.excludesAtomic, ``Commands.BulkEndpoint.accepted,
     ``Commands.InterruptEndpoint.accepted, ``Commands.Profile.preflightIff,
     ``Commands.CommandDriver.uniqueTransferKind,
     ``Commands.CommandDriver.missingEndpoint, ``Commands.CommandDriver.transacted,
     ``Commands.ControlSetup.requestLength, ``Commands.Profile.bufferBounds,
     ``Commands.Completion.exactSuccess, ``Commands.CommandDriver.executed,
     ``Commands.CommandDriver.setupError, ``Commands.admitReadTransaction,
     ``Commands.Reply.accepted, ``Commands.CommandDriver.satisfiable]
  | .channel =>
    [``Bulk.Match.accepts_exactly, ``Bulk.Pair.addressBounds, ``Bulk.Pair.acceptedPair,
     ``Channel.PacketDriver.limits, ``Channel.PacketDriver.readPacket, ``Channel.PacketDriver.writePacket,
     ``Channel.transferSuccess, ``Channel.Device.queueSafe, ``Channel.Device.queueBounded,
     ``BulkQueue.State.stepUsesContext,
     ``BulkQueue.State.submitRequiresCapacity, ``BulkQueue.State.stepPreservesCapacity,
     ``BulkQueue.State.transferStepKeepsOtherRequests, ``BulkQueue.Transfer.beginCompletionRequiresSubmission,
     ``BulkQueue.Transfer.finishKillRequiresCallbackExit, ``BulkQueue.State.reclaimRequiresQuiescence,
     ``BulkQueue.State.failedSubmitRetiresTicket, ``BulkQueue.State.reclaimRetiresTicket,
     ``BulkQueue.State.scheduleKeepsRetiredTicket,
     ``BulkQueue.State.retiredTicketRejectsTransfer, ``BulkQueue.State.closeRequiresNoSyscalls,
     ``BulkQueue.State.disconnectClosesAdmission, ``BulkQueue.State.scheduleWhileClosed,
     ``BulkQueue.State.removalCanDrain, ``BulkQueue.State.drainRequiresReturnedSlots,
     ``BulkQueue.State.releaseRequiresNoReferences]
  | .serial =>
    [``Serial.Transport.capacityBounds, ``Bulk.Pair.acceptedPair, ``Serial.packetWindow,
     ``Serial.Decoder.receive_correct, ``Serial.Decoder.receive_length, ``Serial.Decoder.receive_reject]
  | .hidKeys => [``HidKeys.KeyDriver.lowered, ``HidKeys.KeyDriver.assigned,
                 ``HidKeys.KeyDriver.declared, ``HidKeys.KeyDriver.specified, ``HidKeys.KeyDriver.unique]
  | .ecm => [``Ecm.Transport.separateInterfaces, ``Ecm.Transport.bulkPair,
             ``Ecm.FrameDriver.lowered, ``Ecm.FrameDriver.forwarded]
  | .ohci => [``Linux.Usb.RootHubDriver.correct, ``Linux.Usb.RootHubDriver.loweredCorrect]

def Profile.description : Profile → String
  | .interruptInput => "One interrupt IN endpoint to Linux Input. Decode a fixed initialized prefix."
  | .commands => "Root-readable binary sysfs attribute. Up to four fixed OUTs and one exact IN via control, bulk or interrupt."
  | .channel => "USB character device with a shared bounded set of cancellable one-packet IN and OUT requests."
  | .serial => "One USB serial port with a fixed bulk IN/OUT pair and a bounded per-packet prefix."
  | .hidKeys => "Generic USB HID with one interface. Map selected full HID usages to distinct Linux keys."
  | .ecm => "Two-interface CDC Ethernet with one bulk pair. Validate complete RX and TX frames."
  | .ohci => "PCI OHCI with certified root port status and change-bit callbacks and a native transfer engine."

def Profile.obligation : Profile → String
  | .interruptInput => "Prove the emitted frame equals the model for every bounded report."
  | .commands => "Prove the exact trace, one transfer type per address and equivalence of the byte checks and response predicate. The checks must be satisfiable."
  | .channel => "Prove both packet transforms. Drop a fixed IN prefix and prepend a fixed OUT header with room for payload."
  | .serial => "Prove the decoder yields exactly the specified payload of every bounded USB packet."
  | .hidKeys => "Prove lookup agrees with the model on every usage, including suppressed usages. The table must be one-to-one."
  | .ecm => "Prove the shared length and EtherType policy equals the expected predicate on all frames."
  | .ohci => "Use standardOhci for the standard port bank or prove both bodies satisfy ValidRootPortBodies."

def Profile.assumptions : Profile → List String
  | .interruptInput =>
    ["Correct device identity, setup and fixed report layout on the active alternate setting",
     "Setup is safe to replay after reset. Endpoint descriptors and protocol identity remain stable",
     "usbcore DMA ownership, completion, cancellation and quiescence",
     "Input open and close ordering and atomic reporting. Input may coalesce or suppress events"]
  | .commands =>
    ["Commands are authorized by the device protocol and safe to repeat after partial failure",
     "Synchronous usbcore calls, device locking, sysfs admission and removal drain",
     "Linux validates endpoint descriptors and the active pipe mapping remains stable during each transaction",
     "The model checks successful responses. An error cannot roll back commands already sent"]
  | .channel =>
    ["One record fits in a single USB packet. Independent operations can complete in any order",
     "USB minor publication and file references, anchored URBs, DMA mapping and synchronous cancellation",
     "Timeout or interruption may follow a device-visible transfer. No replay or transaction rollback"]
  | .serial =>
    ["Fixed packet size and status prefix. The device accepts raw bulk OUT using its existing settings",
     "Native USB serial core manages URB ownership, locking, open, PM and disconnect",
     "TTY capacity and line discipline can change what readers observe"]
  | .hidKeys =>
    ["One generic USB HID interface. The exact VID and PID must be safe to claim across the HID bus",
     "The HID descriptor accurately describes non-relative key or button inputs with native press and release semantics",
     "Native USB HID and HID Input own parsing, event delivery, queues, power management and teardown"]
  | .ecm =>
    ["The active configuration has the specified CDC union, data alternate settings and valid MAC string",
     "Native CDC and usbnet own sibling interfaces, data pipes, filter setup, PM, queues and teardown",
     "Linux provides whole Ethernet frames at the fixup hooks. Forwarding there does not imply delivery"]
  | .ohci =>
    ["Standard little-endian OHCI MMIO and port semantics, matching PCI resources and identity",
     "Native Linux OHCI descriptor, IRQ, locking, timing, DMA and teardown implementations"]

def Profile.config : Profile → List String
  | .interruptInput => ["CONFIG_USB", "CONFIG_INPUT"]
  | .commands => ["CONFIG_USB", "CONFIG_SYSFS"]
  | .channel => ["CONFIG_USB", "CONFIG_USB_DYNAMIC_MINORS"]
  | .serial => ["CONFIG_USB", "CONFIG_TTY", "CONFIG_USB_SERIAL"]
  | .hidKeys => ["CONFIG_USB", "CONFIG_INPUT", "CONFIG_HID_SUPPORT", "CONFIG_HID", "CONFIG_USB_HID"]
  | .ecm => ["CONFIG_USB", "CONFIG_NET", "CONFIG_NETDEVICES", "CONFIG_USB_NET_DRIVERS",
             "CONFIG_USB_USBNET", "CONFIG_USB_NET_CDCETHER"]
  | .ohci => ["CONFIG_USB", "CONFIG_PCI", "CONFIG_USB_PCI", "CONFIG_USB_OHCI_HCD"]

def Profile.guide : Profile → String
  | .interruptInput => "input.md"
  | .commands => "commands.md"
  | .channel => "channel.md"
  | .serial => "serial.md"
  | .hidKeys => "hid-keys.md"
  | .ecm => "ecm.md"
  | .ohci => "ohci.md"

def Profile.manifest (p : Profile) : Json := Json.mkObj [
  ("id", toJson p.id), ("guide", toJson p.guide), ("description", toJson p.description),
  ("model", toJson p.modelType.toString), ("driver", toJson p.programType.toString),
  ("obligation", toJson p.obligation), ("theorems", toJson (p.guarantees.map Lean.Name.toString)),
  ("assumptions", toJson p.assumptions), ("config", toJson p.config)]

namespace Catalog

inductive Access where
  | author (profiles : List Profile)
  | managed (profiles : List Profile)
  | model
  | missing

def Access.profiles : Access → List Profile
  | .author ps | .managed ps => ps
  | .model | .missing => []

def Access.status : Access → String
  | .author _ => "author"
  | .managed _ => "managed"
  | .model => "model"
  | .missing => "missing"

structure Capability where
  id : String
  access : Access
  context : String
  contract : String
  symbols : List String

def Capability.json (c : Capability) : Json := Json.mkObj [
  ("id", toJson c.id), ("status", toJson c.access.status),
  ("profiles", toJson (c.access.profiles.map Profile.id)), ("context", toJson c.context),
  ("contract", toJson c.contract), ("symbols", toJson c.symbols)]

private def interfaces : List Profile := [.interruptInput, .commands, .channel, .serial, .ecm]

def capabilities : List Capability := [
  ⟨"match-interface", .author interfaces, "probe",
    "One active class, subclass and protocol triple. Optionally restrict VID/PID and interface number. Serial, packet channels and CDC Ethernet require both. Dynamic IDs cannot expand the accepted identity.",
    ["usb_match_id", "usb_match_one_id", "USB_INTERFACE_INFO", "USB_DEVICE_AND_INTERFACE_INFO",
     "USB_DEVICE_INTERFACE_NUMBER", "usb_device_id", "USB_DEVICE_ID_MATCH_INT_INFO",
     "USB_DEVICE_ID_MATCH_DEVICE", "USB_DEVICE_ID_MATCH_INT_NUMBER"]⟩,
  ⟨"interface-lifetime", .managed interfaces, "sleepable",
    "Bind the matched interface. CDC Ethernet also owns its data interface. Return probe failures to usbcore. Drain callbacks before disconnect returns.",
    ["usb_driver.probe", "usb_driver.disconnect", "module_usb_driver", "usb_register_driver",
     "usb_register", "usb_deregister", "usb_get_intfdata", "usb_set_intfdata", "interface_to_usbdev",
     "to_usb_interface", "usb_driver", "usb_device", "usb_interface", "usb_host_interface",
     "usb_host_endpoint", "usb_endpoint_descriptor", "usb_device_state.USB_STATE_CONFIGURED"]⟩,
  ⟨"interface-setup", .author [.interruptInput, .commands], "sleepable",
    "Class or vendor OUT without data to the bound interface. Probe for input, per transaction for commands. Timeout 1..60000 ms.",
    ["usb_control_msg", "usb_sndctrlpipe"]⟩,
  ⟨"interrupt-in", .author [.interruptInput, .commands], "input stream or sleepable transaction",
    "Input selects a qualifying interrupt IN endpoint, optionally by number. Commands select a fixed endpoint and require one exact response. Both require a nonzero interval and enough packet bytes.",
    ["usb_endpoint_maxp", "usb_rcvintpipe"]⟩,
  ⟨"interrupt-stream", .author [.interruptInput], "probe and atomic completion",
    "Use the first matching interrupt IN endpoint for recurring input reports.",
    ["usb_endpoint_num", "usb_endpoint_is_int_in", "usb_pipe_endpoint", "usb_fill_int_urb", "usb_device_speed"]⟩,
  ⟨"single-urb", .managed [.interruptInput], "sleepable open, atomic completion",
    "One request and usbcore-mapped buffer. Submit transfers ownership until completion. Resubmit with GFP_ATOMIC only while open. Stop on stall, cancellation, shutdown or submit failure.",
    ["urb", "usb_alloc_urb", "usb_submit_urb", "urb.complete", "usb_fill_int_urb.complete_fn",
     "usb_kill_urb", "usb_free_urb", "usb_put_urb"]⟩,
  ⟨"cancel-and-drain", .managed [.interruptInput], "sleepable close or disconnect",
    "Serialize lifecycle changes, close the resubmission gate under the spinlock, then kill outside the spinlock. Wait for callback tails before release.",
    ["usb_kill_urb"]⟩,
  ⟨"system-sleep", .managed [.interruptInput, .serial, .ecm], "sleepable",
    "Quiesce active transfers during USB suspend. Restart on resume according to client demand. Serial and CDC Ethernet delegate to native cores.",
    ["usb_driver.suspend", "usb_driver.resume"]⟩,
  ⟨"reset-replay", .managed [.interruptInput], "sleepable",
    "Drain on pre_reset. Validate the active pipe and replay setup on post_reset or reset_resume. Do not restart a closed client.",
    ["usb_driver.pre_reset", "usb_driver.post_reset", "usb_driver.reset_resume"]⟩,
  ⟨"input-events", .author [.interruptInput], "atomic completion",
    "Emit declared button bits, signed relative bytes and bounded 16-bit absolute axes with one sync. Each absolute axis has a single maximum. Read only the bounded prefix of a successful report.",
    ["usb_to_input_id"]⟩,
  ⟨"control-in", .author [.commands], "sleepable transaction",
    "Standard device IN or standard, class or vendor interface IN. Require an exact response of 1..512 bytes.",
    ["usb_control_msg", "usb_rcvctrlpipe"]⟩,
  ⟨"control-out", .author [.commands], "sleepable transaction",
    "Class or vendor interface OUT, fixed 0..512 bytes. Stop on failure or short transfer.",
    ["usb_control_msg", "usb_sndctrlpipe"]⟩,
  ⟨"bulk-in", .author [.commands], "sleepable transaction",
    "Check a specific enabled bulk IN endpoint. Require 1..512 bytes and reject partial data on error.",
    ["usb_bulk_msg", "usb_rcvbulkpipe", "usb_endpoint_xfer_bulk", "usb_endpoint_is_bulk_in",
     "usb_pipe_endpoint", "USB_DIR_IN", "USB_ENDPOINT_NUMBER_MASK"]⟩,
  ⟨"bulk-out", .author [.commands], "sleepable transaction",
    "Check a specific enabled bulk OUT endpoint. Send 0..512 fixed bytes and require an exact count.",
    ["usb_bulk_msg", "usb_sndbulkpipe", "usb_endpoint_xfer_bulk", "usb_endpoint_is_bulk_out", "usb_pipe_endpoint"]⟩,
  ⟨"interrupt-out", .author [.commands], "sleepable transaction",
    "Send a fixed 0..512 byte payload on an exact interrupt OUT endpoint. Check packet capacity, interval and transferred length.",
    ["usb_interrupt_msg", "usb_sndintpipe", "usb_endpoint_xfer_int", "usb_endpoint_maxp", "usb_pipe_endpoint"]⟩,
  ⟨"interrupt-response", .author [.commands], "sleepable transaction",
    "Request an exact interrupt IN response of 1..512 bytes within one packet. Validate every required endpoint before sending any command.",
    ["usb_interrupt_msg", "usb_rcvintpipe", "usb_endpoint_xfer_int", "usb_endpoint_maxp",
     "usb_pipe_endpoint", "USB_DIR_IN", "USB_ENDPOINT_NUMBER_MASK"]⟩,
  ⟨"checked-response", .author [.commands], "sleepable transaction",
    "Up to 16 equality tests on bounded response bytes. Reject mismatches before publication.", []⟩,
  ⟨"sysfs-read", .managed [.commands], "sleepable",
    "Read command_response at offset zero. Try the USB device lock or fail busy. Preflight endpoints and publish only exact, validated replies.",
    ["usb_trylock_device", "usb_unlock_device"]⟩,
  ⟨"packet-channel", .author [.channel], "one bulk pair on an exact interface",
    "One packet per operation. A fixed IN status prefix and optional fixed OUT header. Timeout 1..60000 ms and shared depth 1..16.",
    ["usb_endpoint_is_bulk_in", "usb_endpoint_is_bulk_out", "usb_pipe_endpoint",
     "usb_sndbulkpipe", "usb_rcvbulkpipe", "USB_DIR_IN", "USB_ENDPOINT_NUMBER_MASK", "USB_ENDPOINT_XFER_BULK"]⟩,
  ⟨"bulk-queue", .managed [.channel], "sleepable syscalls and atomic URB completion",
    "One DMA-safe buffer and one anchored URB per admitted syscall. Kill synchronously after waiting. Drain all active requests on disconnect.",
    ["urb", "usb_anchor", "usb_alloc_urb", "usb_fill_bulk_urb", "usb_fill_bulk_urb.complete_fn",
     "usb_submit_urb", "urb.complete", "usb_kill_urb",
     "init_usb_anchor", "usb_anchor_urb", "usb_unanchor_urb", "usb_kill_anchored_urbs",
     "usb_free_urb", "usb_put_urb"]⟩,
  ⟨"packet-node", .managed [.channel], "USB major and file operations",
    "Open a numbered packet node. Reads and writes share a depth limit. Existing descriptors stay disconnected even when a minor is reused.",
    ["usb_class_driver", "usb_register_dev", "usb_deregister_dev"]⟩,
  ⟨"serial", .author [.serial], "one port on an exact active interface",
    "One fixed bulk endpoint per direction. Receive 1..8 packets per URB. Prove the payload after dropping a fixed number of bytes from each packet.",
    ["usb_serial_driver", "usb_serial_driver.probe", "usb_serial_driver.process_read_urb",
     "usb_serial_module_driver", "usb_match_id", "usb_pipe_endpoint", "usb_rcvbulkpipe", "usb_sndbulkpipe",
     "USB_DIR_IN", "USB_ENDPOINT_NUMBER_MASK", "USB_ENDPOINT_XFER_BULK", "usb_serial", "usb_serial_port"]⟩,
  ⟨"tty-stream", .managed [.serial], "TTY opens and USB completions",
    "Native USB serial owns queues, throttle, PM and teardown. Raw bulk writes. Receive bytes are offered to the TTY flip buffer.",
    ["urb", "usb_serial_generic_throttle", "usb_serial_generic_unthrottle", "usb_serial_generic_open",
     "usb_serial_generic_close", "usb_serial_generic_write", "usb_serial_generic_read_bulk_callback"] ++
    Slots.serialStream⟩,
  ⟨"hid-keys", .author [.hidKeys], "HID Input mapping at setup",
    "One to seven keyboard, button, consumer or vendor usages mapped to distinct keys. Require non-relative input arrays or binary variables. Ignore unlisted or reserved keys.",
    ["hid_driver.input_mapping", "hid_map_usage", "hid_field", "hid_input", "hid_usage",
     "hid_report_type.HID_INPUT_REPORT", "HID_MAIN_ITEM_RELATIVE", "HID_MAIN_ITEM_VARIABLE"]⟩,
  ⟨"hid-transport", .managed [.hidKeys], "USB HID and HID Input",
    "Match one exact USB device with a single generic HID interface. Require all declared keys. Native HID parses reports, services input and owns URBs.",
    ["hid_device_id", "HID_USB_DEVICE", "hid_driver.probe", "hid_driver.remove",
     "interface_to_usbdev", "to_usb_interface", "usb_device", "usb_interface", "hid_driver", "hid_device",
     "BUS_USB", "HID_CLAIMED_INPUT", "HID_CONNECT_HIDINPUT", "HID_GROUP_GENERIC",
     "hid_driver.reset_resume", "hid_is_usb", "hid_parse", "hid_hw_start", "hid_hw_stop",
     "hidinput_reset_resume", "module_hid_driver", "hid_ll_driver.parse", "hid_ll_driver.start",
     "hid_ll_driver.stop", "hid_ll_driver.open", "hid_ll_driver.close"]⟩,
  ⟨"ecm", .author [.ecm], "CDC Ethernet control interface",
    "Describe an exact CDC Ethernet function, a distinct data interface and one bulk IN/OUT pair.",
    ["cdc_parse_cdc_header", "usb_cdc_union_desc", "usb_cdc_ether_desc", "usb_cdc_parsed_header",
     "USB_CLASS_CDC_DATA", "USB_ENDPOINT_XFER_BULK"]⟩,
  ⟨"ethernet-frames", .author [.ecm], "usbnet receive and transmit",
    "Keep complete frames of 14..segment bytes with any protocol field or one fixed EtherType. Preserve accepted bytes.",
    ["driver_info.rx_fixup", "driver_info.tx_fixup"]⟩,
  ⟨"cdc-data-interface", .managed [.ecm], "sleepable bind and disconnect, native I/O",
    "Require idle alt 0 and one active alt. Native CDC claims and switches the data interface, handles MAC and filters, and releases the sibling.",
    ["usbnet", "driver_info", "FLAG_ETHER", "FLAG_POINTTOPOINT", "FLAG_SEND_ZLP",
     "usbnet_probe", "usbnet_disconnect", "usbnet_cdc_bind", "usbnet_cdc_unbind", "usbnet_cdc_status",
     "usbnet_cdc_update_filter", "usbnet_manage_power", "usbnet_suspend", "usbnet_resume", "usb_driver.reset_resume",
     "usb_altnum_to_altsetting", "usb_ifnum_to_if", "usb_driver_claim_interface",
     "usb_set_interface", "usb_driver_release_interface", "usb_pipe_endpoint", "usb_endpoint_maxp"] ++ Slots.ecmBinding⟩,
  ⟨"root-port", .author [.ohci], "controller lock",
    "Standard OHCI port bank. Implement GetPortStatus and acknowledge one change bit. Reject invalid requests.",
    ["hc_driver.hub_control", "HCD_HW_ACCESSIBLE", "ohci_regs", "MAX_ROOT_PORTS", "RH_A_NDP",
     "RH_PS_CSC", "RH_PS_PESC", "RH_PS_PSSC", "RH_PS_OCIC", "RH_PS_PRSC", "HUB_PORT_STATUS",
     "USB_PORT_FEAT_C_CONNECTION", "USB_PORT_FEAT_C_ENABLE", "USB_PORT_FEAT_C_SUSPEND",
     "USB_PORT_FEAT_C_OVER_CURRENT", "USB_PORT_FEAT_C_RESET"]⟩,
  ⟨"native-ohci", .managed [.ohci], "native Linux HCD",
    "PCI binding and Linux OHCI engine supply the other HCD operations. No arbitrary new engine.",
    ["usb_hcd_pci_probe", "usb_hcd_pci_remove", "usb_hcd_pci_shutdown", "usb_disabled",
     "hc_driver", "usb_hcd", "usb_host_endpoint", "usb_tt", "urb", "usb3_link_state", "usb_device",
     "HCD_MEMORY", "ohci_driver_overrides", "ohci_driver_overrides.reset", "hc_driver.reset", "ohci_hcd", "hcd_to_ohci",
     "OHCI_QUIRK_QEMU", "ohci_setup", "ohci_init_driver"]⟩]

/-- These entries let a planner stop before it invents an unsupported
composition. Symbols link to the pinned inventory, including alternatives
which share a kernel API with a narrower supported operation. -/
def gaps : List Capability := [
  ⟨"whole-device", .missing, "USB device driver",
    "A whole-device driver needs configuration selection and device-level lifetime management.",
    ["usb_device_driver.probe", "usb_device_driver.disconnect", "usb_device_driver.match",
     "usb_device_driver.choose_configuration", "usb_device_driver.suspend", "usb_device_driver.resume",
     "usb_register_device_driver", "usb_deregister_device_driver", "to_usb_device_driver",
     "to_usb_device", "usb_choose_configuration", "usb_set_configuration", "usb_reset_configuration",
     "usb_driver_set_configuration"]⟩,
  ⟨"dynamic-match", .missing, "driver registration",
    "No dynamic IDs, vendor-only match, device revision range or dynamically chosen per-ID program.",
    ["usb_store_new_id", "usb_show_dynids", "USB_DEVICE", "USB_DEVICE_VER", "USB_DEVICE_INFO",
     "USB_DEVICE_INTERFACE_CLASS", "USB_DEVICE_INTERFACE_PROTOCOL", "USB_VENDOR_AND_INTERFACE_INFO",
     "to_usb_driver"]⟩,
  ⟨"descriptor-tree", .missing, "probe or task",
    "No general descriptor walking, strings, class-specific parsing or configuration discovery. A fixed descriptor can use control-in.",
    ["usb_get_descriptor", "usb_get_extra_descriptor", "__usb_get_extra_descriptor", "usb_string",
     "usb_cache_string", "usb_get_status", "usb_get_std_status", "usb_get_ptm_status",
     "usb_make_path", "usb_get_current_frame_number", "altsetting_to_usb_interface_cache",
     "ref_to_usb_interface_cache"]⟩,
  ⟨"alternate-settings", .missing, "sleepable and drained",
    "No arbitrary alternate setting switches. CDC Ethernet manages a fixed data alternate setting.",
    ["usb_set_interface", "usb_altnum_to_altsetting", "usb_find_alt_setting"]⟩,
  ⟨"sibling-interfaces", .missing, "device lock",
    "Sibling claims and release are limited to the CDC Ethernet binding.",
    ["usb_driver_claim_interface", "usb_driver_release_interface", "usb_interface_claimed",
     "usb_ifnum_to_if", "usb_find_interface"]⟩,
  ⟨"endpoint-discovery", .missing, "stable alternate setting",
    "General endpoint sets, reverse search and dynamic choice are outside the fixed endpoint policies.",
    ["usb_find_common_endpoints", "usb_find_common_endpoints_reverse", "usb_find_bulk_in_endpoint",
     "usb_find_bulk_out_endpoint", "usb_find_int_in_endpoint", "usb_find_int_out_endpoint",
     "usb_find_last_bulk_in_endpoint", "usb_find_last_bulk_out_endpoint", "usb_find_last_int_in_endpoint",
     "usb_find_last_int_out_endpoint", "usb_check_bulk_endpoints", "usb_check_int_endpoints",
     "usb_maxpacket", "usb_pipe_type_check", "usb_urb_ep_type_check", "usb_urb_dir_in",
     "usb_urb_dir_out", "usb_pipebulk", "usb_pipecontrol", "usb_pipedevice", "usb_pipeendpoint",
     "usb_pipein", "usb_pipeint", "usb_pipeout", "usb_pipetype", "__create_pipe"]⟩,
  ⟨"raw-transfers", .missing, "sleepable",
    "No arbitrary control targets, killable bulk, user-defined interrupt streams or raw synchronous calls. Fixed interrupt requests are available in commands.",
    ["usb_interrupt_msg", "usb_sndintpipe", "usb_control_msg_recv", "usb_control_msg_send",
     "usb_bulk_msg_killable", "usb_translate_errors"]⟩,
  ⟨"async-bulk-control", .missing, "task and atomic completion",
    "No arbitrary asynchronous bulk or control program. Use bulk-queue for managed packet transfers.",
    ["usb_fill_bulk_urb", "usb_fill_bulk_urb.complete_fn", "usb_fill_control_urb",
     "usb_fill_control_urb.complete_fn", "usb_init_urb", "usb_get_urb",
     "usb_unlink_urb", "usb_poison_urb", "usb_unpoison_urb", "usb_block_urb", "usb_unblock_urb"]⟩,
  ⟨"multi-urb", .missing, "task and atomic completion",
    "Only the fixed packet-channel queue exposes depth and anchored cancellation. No author-defined request pools or completion ordering.",
    ["init_usb_anchor", "usb_anchor_urb", "usb_unanchor_urb", "usb_anchor_empty",
     "usb_anchor_resume_wakeups", "usb_anchor_suspend_wakeups", "usb_get_from_anchor",
     "usb_kill_anchored_urbs", "usb_poison_anchored_urbs", "usb_scuttle_anchored_urbs",
     "usb_unpoison_anchored_urbs", "usb_wait_anchor_empty_timeout"]⟩,
  ⟨"explicit-usb-dma", .missing, "transport-specific ownership",
    "The profiles use ordinary DMA-safe buffers and usbcore mapping. No manual mapping, scatter-gather or streams.",
    ["usb_intf_get_dma_device", "usb_alloc_coherent", "usb_free_coherent", "usb_alloc_noncoherent",
     "usb_free_noncoherent", "usb_sg_init", "usb_sg_wait", "usb_sg_cancel",
     "usb_device_no_sg_constraint", "usb_alloc_streams", "usb_free_streams"]⟩,
  ⟨"isochronous", .missing, "periodic scheduling",
    "No isochronous packet descriptors, per-frame errors or bandwidth scheduling.",
    ["usb_endpoint_max_periodic_payload", "usb_endpoint_is_hs_isoc_double", "usb_pipeisoc",
     "usb_rcvisocpipe", "usb_sndisocpipe"]⟩,
  ⟨"stall-recovery", .missing, "sleepable",
    "No clear-halt and restart policy. An interrupt stall stops the stream.",
    ["usb_clear_halt", "usb_reset_endpoint"]⟩,
  ⟨"device-reset", .missing, "sleepable and serialized",
    "No caller-initiated device resets, custom restoration or shutdown hooks. Use reset-replay for a managed input reset.",
    ["usb_driver.shutdown",
     "usb_lock_device_for_reset", "usb_queue_reset_device", "usb_reset_device"]⟩,
  ⟨"power-management", .missing, "USB power management",
    "No custom suspend, resume, wakeup, runtime PM policy, LPM or offload handling.",
    ["usb_autopm_get_interface",
     "usb_autopm_get_interface_async", "usb_autopm_get_interface_no_resume", "usb_autopm_put_interface",
     "usb_autopm_put_interface_async", "usb_autopm_put_interface_no_suspend", "usb_mark_last_busy",
     "usb_enable_autosuspend", "usb_disable_autosuspend", "usb_enable_lpm", "usb_disable_lpm",
     "usb_unlocked_disable_lpm", "usb_unlocked_enable_lpm", "usb_device_supports_ltm", "usb_enable_ltm",
     "usb_disable_ltm", "usb_acpi_port_lpm_incapable", "usb_acpi_power_manageable", "usb_acpi_set_power_state",
     "usb_offload_check", "usb_offload_get", "usb_offload_put", "usb_offload_set_pm_locked"]⟩,
  ⟨"detached-references", .missing, "explicit references",
    "No device or interface handles outliving the callbacks managed by the selected profile.",
    ["usb_get_dev", "usb_put_dev", "usb_get_intf", "usb_put_intf", "usb_lock_device",
     "usb_lock_device_interruptible", "__intf_to_usbdev", "__intf_to_usbdev_const"]⟩,
  ⟨"usb-character-device", .missing, "file operations",
    "No arbitrary file operations, custom ioctl or static USB minor allocation. Use packet-node for managed packet I/O.",
    ["usb_driver.unlocked_ioctl", "usb_register_dev", "usb_deregister_dev", "usb_class_driver.devnode"]⟩,
  ⟨"bus-monitor", .missing, "bus callbacks",
    "No bus notifications, enumeration traversal, hub port claims or activity reporting.",
    ["usb_for_each_dev", "usb_for_each_dev.fn", "usb_register_notify", "usb_unregister_notify", "usb_hub_claim_port",
     "usb_hub_release_port", "usb_hub_find_child", "usb_hub_for_each_child", "usb_led_activity",
     "usb_set_wireless_status"] ++ Slots.monitor⟩,
  ⟨"hcd-engine", .model, "host controller",
    "HCD callback and transfer lifecycle contracts exist. A new controller engine needs an implementation.",
    Linux.Usb.HcdCallback.all.map (fun slot => "hc_driver." ++ slot.fieldName)⟩,
  ⟨"gadget-udc", .model, "device side",
    "Gadget and endpoint request state machines. No generated gadget function or UDC.",
    ["usb_gadget_driver", "usb_ep_queue", "usb_ep_dequeue", "usb_composite_driver"]⟩,
  ⟨"type-c", .model, "role providers and deferred work",
    "Type-C, dual-role and DWC3 switching models. A role request alone does not prove readiness.",
    ["typec_register_port", "usb_role_switch_set_role"]⟩,
  ⟨"mass-storage", .model, "USB class and block layer",
    "Bulk-only protocol model. No generated SCSI, UAS or block binding.", ["bulk_cb_wrap"]⟩,
  ⟨"storage-subdriver", .missing, "usb-storage driver-local protocol and transport hooks",
    "No generated usb-storage transport, SCSI protocol, quirk initialization or PM overrides.",
    Slots.storageCustom⟩,
  ⟨"usbip", .missing, "USB/IP event handling",
    "No generated USB/IP stub, virtual host, device controller or connection recovery.", Slots.usbip⟩,
  ⟨"usb4", .missing, "USB4 and Thunderbolt",
    "No router management, protocol handlers, XDomain services or native host interface rings.",
    ["tb_protocol_handler.callback", "tb_service_driver.probe", "tb_service_driver.remove",
     "tb_service_driver.shutdown", "tb_ring.start_poll", "tb_ring_alloc_rx.start_poll",
     "ring_frame.callback", "usb4_usb3_port_match"]⟩,
  ⟨"hid", .missing, "HID core",
    "No custom HID transport, descriptor repair, feature transactions or stateful raw report hooks. Use hid-keys for a fixed usage policy.",
    Slots.hid⟩,
  ⟨"serial-configuration", .missing, "USB serial and TTY",
    "No custom port or PM hooks, UART initiation, modem control, baud or line status reporting.",
    Slots.serialCustom⟩,
  ⟨"custom-network", .missing, "USB networking",
    "No custom network protocol, aggregation, packet queues or NAPI. Use ecm for fixed CDC Ethernet.",
    Slots.networkCustom ++ ["rt2x00usb_register_read_async.callback", "usb_cdc_wdm_register.manage_power"]⟩,
  ⟨"type-c-provider", .missing, "connector, TCPM and power delivery",
    "No generated connector, mode, switch, mux, retimer or port controller callbacks.", Slots.typeCProviders⟩,
  ⟨"gadget-provider", .missing, "device-side callbacks",
    "No generated composite function, gadget driver or UDC provider callbacks.",
    Slots.gadgetProviders ++ ["usb_add_config.bind", "rndis_register.resp_avail",
      "usb_initialize_gadget.release", "usb_add_gadget_udc_release.release"]⟩,
  ⟨"otg-phy", .missing, "OTG state machine and PHY access",
    "No board-specific OTG, PHY, companion or ULPI implementation.", Slots.otgPhy⟩,
  ⟨"controller-platform", .missing, "controller and board integration",
    "No controller platform hooks, platform power sequencing or sideband client callbacks.",
    Slots.platform ++ ["xhci_sideband.notify_client", "xhci_sideband_register.notify_client",
      "xhci_dbg_trace.trace", "musb_queue_resume_work.callback", "pxa2xx_udc_mach_info.udc_is_connected",
      "pxa2xx_udc_mach_info.udc_command", "dwc2_hsotg_plat.phy_init", "dwc2_hsotg_plat.phy_exit"]⟩,
  ⟨"bridge-events", .missing, "USB bridge client",
    "No LJCA event registration or dispatch.", ["ljca_client.event_cb", "ljca_register_event_cb.event_cb"]⟩,
  ⟨"audio-video", .missing, "USB media",
    "No ALSA or video queue, format negotiation or media clock.",
    Slots.audio ++ ["line6_probe.private_init", "cx231xx_init_isoc.isoc_copy", "cx231xx_init_bulk.bulk_copy",
      "cx231xx_init_vbi_isoc.bulk_copy", "em28xx_init_usb_xfer.urb_data_copy"]⟩]

def json : Json := Json.mkObj [
  ("schema", toJson 1), ("linux", toJson "7.1.8"), ("lean", toJson "4.19.0"),
  ("profiles", Json.arr (Profile.all.map Profile.manifest).toArray),
  ("authoring", Json.mkObj (Profile.all.map fun p => (p.id, p.authoring))),
  ("capabilities", Json.arr ((capabilities ++ gaps).map Capability.json).toArray),
  ("tcb", toJson ["Faithful device and Linux models", "Lean kernel, propext, Quot.sound and Classical.choice",
    "Lean execution, C printer, Linux templates, ABI and toolchain", "Linux, hardware and timing assumptions"])]

def contents : String := json.pretty 100 ++ "\n"

end Catalog
end Driver.Usb
