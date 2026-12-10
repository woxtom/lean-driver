import Std

namespace Driver.Linux.Usb

/-- Function-pointer fields of Linux 7.1.8 `struct hc_driver` in `include/linux/usb/hcd.h`. -/
inductive HcdCallback where
  | irq | reset | start | pciSuspend | pciResume | pciPoweroffLate | stop | shutdown
  | getFrameNumber | urbEnqueue | urbDequeue | mapUrbForDma | unmapUrbForDma
  | endpointDisable | endpointReset | hubStatusData | hubControl | busSuspend | busResume
  | startPortReset | getResumingPorts | relinquishPort | portHandedOver | clearTtBufferComplete
  | allocDev | freeDev | allocStreams | freeStreams | addEndpoint | dropEndpoint
  | checkBandwidth | resetBandwidth | addressDevice | enableDevice | updateHubDevice
  | resetDevice | updateDevice | setUsb2HwLpm | enableUsb3LpmTimeout | disableUsb3LpmTimeout
  | findRawPortNumber | portPower | submitSingleStepSetFeature
  deriving BEq, DecidableEq, Repr

def HcdCallback.all : List HcdCallback :=
  [.irq, .reset, .start, .pciSuspend, .pciResume, .pciPoweroffLate, .stop, .shutdown,
   .getFrameNumber, .urbEnqueue, .urbDequeue, .mapUrbForDma, .unmapUrbForDma,
   .endpointDisable, .endpointReset, .hubStatusData, .hubControl, .busSuspend, .busResume,
   .startPortReset, .getResumingPorts, .relinquishPort, .portHandedOver, .clearTtBufferComplete,
   .allocDev, .freeDev, .allocStreams, .freeStreams, .addEndpoint, .dropEndpoint,
   .checkBandwidth, .resetBandwidth, .addressDevice, .enableDevice, .updateHubDevice,
   .resetDevice, .updateDevice, .setUsb2HwLpm, .enableUsb3LpmTimeout, .disableUsb3LpmTimeout,
   .findRawPortNumber, .portPower, .submitSingleStepSetFeature]

theorem HcdCallback.mem_all (callback : HcdCallback) : callback ∈ HcdCallback.all := by
  cases callback <;> simp [HcdCallback.all]

inductive HcdAbiType where
  | void | int | uint | ulong | bool | u16 | irqReturn | gfp | pmMessage | usb3LinkState
  | hcd | urb | endpoint | endpoints | device | translator | buffer
  deriving BEq, DecidableEq, Repr

def HcdAbiType.spelling : HcdAbiType → String
  | .void => "void"
  | .int => "int"
  | .uint => "unsigned int"
  | .ulong => "unsigned long"
  | .bool => "bool"
  | .u16 => "u16"
  | .irqReturn => "irqreturn_t"
  | .gfp => "gfp_t"
  | .pmMessage => "pm_message_t"
  | .usb3LinkState => "enum usb3_link_state"
  | .hcd => "struct usb_hcd *"
  | .urb => "struct urb *"
  | .endpoint => "struct usb_host_endpoint *"
  | .endpoints => "struct usb_host_endpoint **"
  | .device => "struct usb_device *"
  | .translator => "struct usb_tt *"
  | .buffer => "char *"

structure HcdParameter where
  name : String
  type : HcdAbiType
  deriving Repr

structure HcdSignature where
  result : HcdAbiType
  parameters : List HcdParameter
  deriving Repr

def HcdSignature.functionPointer (signature : HcdSignature) : String :=
  signature.result.spelling ++ " (*) (" ++
    ", ".intercalate (signature.parameters.map (·.type.spelling)) ++ ")"

inductive HcdContext where
  /-- Callback may run with interrupts disabled and must be non-sleeping. -/
  | atomic
  /-- Task context. The implementation must still respect any locks it acquires. -/
  | task
  /-- May be called from atomic context. Use the supplied GFP flags for allocations. -/
  | allocationFlags
  /-- Optional hook called by a particular HCD engine. Inspect that engine's call site. -/
  | engine
  deriving Repr

inductive HcdFeature where
  | interrupt | pciPowerManagement | customDma | rootHubPowerManagement | otg
  | companionHandoff | transactionTranslator | deviceContext | bulkStreams | bandwidthSchedule
  | hardwareAddressing | usb2LinkPower | usb3LinkPower | sharedController | portPower
  | usb2ElectricalTest
  deriving Repr

inductive HcdAvailability where
  /-- Baseline slot called without testing its pointer on the corresponding usbcore path. -/
  | required
  | optional
  /-- Capability-specific slot. The contract records any required pairing or fallback. -/
  | feature (feature : HcdFeature)
  deriving Repr

/-- The ABI and implementation obligations from USB core and consumer call sites. -/
structure HcdContract where
  fieldName : String
  signature : HcdSignature
  context : HcdContext
  availability : HcdAvailability
  precondition : String
  postcondition : String
  deriving Repr

private def hcdContract (fieldName : String) (result : HcdAbiType) (parameters : List HcdParameter)
    (context : HcdContext) (availability : HcdAvailability) (precondition postcondition : String) :
    HcdContract :=
  ⟨fieldName, ⟨result, ⟨"hcd", .hcd⟩ :: parameters⟩, context, availability, precondition, postcondition⟩

private def urbParam : HcdParameter := ⟨"urb", .urb⟩
private def devParam : HcdParameter := ⟨"udev", .device⟩
private def endpointParam : HcdParameter := ⟨"ep", .endpoint⟩
private def flagsParam : HcdParameter := ⟨"mem_flags", .gfp⟩

def HcdCallback.contract : HcdCallback → HcdContract
  | .irq => hcdContract "irq" .irqReturn [] .atomic (.feature .interrupt)
      "The interrupt route points to this HCD. For usb_hcd_irq, hardware is accessible and the HCD is alive."
      ("Return IRQ_NONE for an unclaimed interrupt or report it handled. Acknowledge owned interrupts and " ++
       "serialize scheduling and completion with enqueue and dequeue. Set bounded actual lengths and any " ++
       "isochronous packet results. Retire DMA, unlink under the HCD lock, release private URB state and " ++
       "drop HCD locks before giveback. The client may reuse or free the URB at giveback.")
  | .reset => hcdContract "reset" .int [] .task .optional
      "usb_add_hcd has allocated the root hub. Setup runs before start and before the root hub is registered."
      "Return 0 with controller and root-hub geometry ready for start, or a negative errno after rolling back partial setup."
  | .start => hcdContract "start" .int [] .task .required
      "Setup has succeeded or is unnecessary. Resources and the interrupt route required by this HCD are available."
      ("Return 0 once frames, requests and root-hub events can be serviced. A negative errno means startup failed. " ++
       "Release partial allocations and leave hardware quiescent on failure.")
  | .pciSuspend => hcdContract "pci_suspend" .int [⟨"do_wakeup", .bool⟩] .task (.feature .pciPowerManagement)
      "Root hubs are suspended and downstream traffic is quiescent. PCI registers remain accessible."
      ("Save or quiesce controller state for PCI powerdown and arrange wakeup according to do_wakeup. Return 0 " ++
       "when the core can disable the PCI function, or a negative errno with the controller safe to resume.")
  | .pciResume => hcdContract "pci_resume" .int [⟨"state", .pmMessage⟩] .task (.feature .pciPowerManagement)
      "The PCI function has been enabled and bus mastering restored. Root-hub resume is still pending."
      "Restore controller access and report lost controller state as required by the engine. Return 0 or a negative errno."
  | .pciPoweroffLate => hcdContract "pci_poweroff_late" .int [⟨"do_wakeup", .bool⟩]
      .task (.feature .pciPowerManagement)
      "The PCI poweroff sequence has reached the late hibernation phase before the final low-power state."
      "Complete late controller poweroff preparation while respecting do_wakeup. Return 0 or a negative errno."
  | .stop => hcdContract "stop" .void [] .task .required
      "Root-hub polling is stopped. On removal usbcore disconnects the registered root hub before stopping the HCD."
      ("Stop controller I/O, IRQ generation and DMA. Synchronize driver work and release private scheduling resources " ++
       "before usbcore frees interrupts, DMA buffers or the bus wrapper unmaps registers.")
  | .shutdown => hcdContract "shutdown" .void [] .task .optional
      "Bus glue invokes controller shutdown when this hook is present. Normal device removal need not have run."
      "Leave the hardware quiescent, in particular with interrupts and DMA stopped before reboot, kexec or poweroff."
  | .getFrameNumber => hcdContract "get_frame_number" .int [] .atomic .required
      "The root hub is running. usbcore may call from any context."
      "Return the current USB frame number in the controller's wrapping frame-number domain, or a negative errno on failure."
  | .urbEnqueue => hcdContract "urb_enqueue" .int [urbParam, flagsParam] .allocationFlags .required
      "usbcore has validated a non-root-hub URB and prepared any DMA mapping. Allocation honors mem_flags."
      ("Link with usb_hcd_link_urb_to_ep while holding the private lock with IRQs disabled. Return 0 on acceptance " ++
       "and schedule only the prepared transfer segments in the specified direction. Take responsibility for exactly " ++
       "one giveback. On a negative errno undo endpoint linkage and private queueing state under the lock. " ++
       "usbcore will unmap on failure.")
  | .urbDequeue => hcdContract "urb_dequeue" .int [urbParam, ⟨"status", .int⟩] .atomic .required
      "usbcore requests cancellation of a non-root-hub URB with a completion error. Completion can race with this call."
      ("Check usb_hcd_check_unlink_urb under the private lock with IRQs disabled. Return 0 on accepted cancellation " ++
       "and synchronize it with normal IRQ completion. Giveback may occur later, using the recorded unlink status. " ++
       "After hardware retirement, unlink, release HCD locks, and give back once. " ++
       "Report a negative errno if unlink was rejected.")
  | .mapUrbForDma => hcdContract "map_urb_for_dma" .int [urbParam, flagsParam] .allocationFlags (.feature .customDma)
      "A non-root-hub URB is being prepared before enqueue. Respect mem_flags and any caller-owned DMA mappings."
      ("Return 0 with setup and payload DMA state prepared, or a negative errno with all partial work undone. " ++
       "Pair custom mappings with the matching unmap hook. usbcore supplies generic mapping by default.")
  | .unmapUrbForDma => hcdContract "unmap_urb_for_dma" .void [urbParam] .atomic (.feature .customDma)
      "A prepared URB failed enqueue or reached giveback after the controller stopped accessing its buffers."
      "Undo driver-owned DMA or bounce-buffer state, restore CPU access and preserve any caller-owned mapping."
  | .endpointDisable => hcdContract "endpoint_disable" .void [endpointParam] .task .optional
      "New submissions to this endpoint are blocked and usb_hcd_flush_endpoint has drained its queue."
      "Synchronize with hardware and clear HCD endpoint resources and ep->hcpriv before the endpoint can be freed or reused."
  | .endpointReset => hcdContract "endpoint_reset" .void [endpointParam] .task .optional
      "The core requests reset of an enabled endpoint's protocol state, for example after clear-halt."
      ("Restore toggle or sequence state and any controller window. Synchronize with endpoint activity, including " ++
       "any required drain before reconfiguring hardware. usbcore resets generic toggles by default.")
  | .hubStatusData => hcdContract "hub_status_data" .int [⟨"buf", .buffer⟩] .atomic .required
      "usbcore polls the root hub from its timer or an HCD-triggered path with a temporary six-byte buffer."
      ("Write a bounded change bitmap with hub at bit 0 and ports at one-based bit positions. Return the byte count " ++
       "when reporting status, 0 when idle, or a negative errno on hardware failure. Keep polling when progress requires it.")
  | .hubControl => hcdContract "hub_control" .int
      [⟨"typeReq", .u16⟩, ⟨"wValue", .u16⟩, ⟨"wIndex", .u16⟩, ⟨"buf", .buffer⟩, ⟨"wLength", .u16⟩]
      .task .required
      ("usbcore routes a synchronous root-hub request with host-endian setup fields. typeReq combines request type " ++
       "and request. The temporary buffer holds at least max(wLength, sizeof(struct usb_hub_descriptor)).")
      ("Validate the request and indices, update port or hub state and encode response fields in USB byte order. " ++
       "Return 0 for success with the core's default response size, a positive explicit byte count, or a negative errno. " ++
       "Use -EPIPE for unsupported hub requests. The response buffer is borrowed only for the call.")
  | .busSuspend => hcdContract "bus_suspend" .int [] .task (.feature .rootHubPowerManagement)
      "The core has stopped accepting normal root-hub traffic and is quiescing the bus."
      "Quiesce the schedule and configure port wakeup. Return 0 when suspended, or a negative errno so the core restores its state."
  | .busResume => hcdContract "bus_resume" .int [] .task (.feature .rootHubPowerManagement)
      "The root hub has entered its resume sequence. Any controller-level PCI resume precedes this callback."
      "Restart bus operation and wakeup handling. Return 0 once the schedule can run, or a negative errno."
  | .startPortReset => hcdContract "start_port_reset" .int [⟨"port_num", .uint⟩] .atomic (.feature .otg)
      "OTG enumeration requests an immediate reset of a one-based root port."
      "Validate the port and begin the reset without waiting for enumeration. Return 0 on start or a negative errno."
  | .getResumingPorts => hcdContract "get_resuming_ports" .ulong [] .task (.feature .rootHubPowerManagement)
      "Root-hub resume reporting asks which ports already started wakeup signaling."
      "Return the zero-origin bitmap of ports in the interval between wakeup signaling and completion of resume."
  | .relinquishPort => hcdContract "relinquish_port" .void [⟨"port1", .int⟩] .task (.feature .companionHandoff)
      "Hub enumeration hands over a one-based port from a high-speed controller to a full-speed companion."
      "Transfer port ownership safely and avoid scheduling subsequent traffic on the handed-over port."
  | .portHandedOver => hcdContract "port_handed_over" .int [⟨"port1", .int⟩] .task (.feature .companionHandoff)
      "The core checks ownership of a one-based root port during enumeration recovery."
      "Return nonzero when the port belongs to the companion, and 0 when it is still owned by this HCD."
  | .clearTtBufferComplete => hcdContract "clear_tt_buffer_complete" .void [endpointParam]
      .task (.feature .transactionTranslator)
      "The transaction translator work item finished a clear for the supplied endpoint."
      "Release the endpoint from the pending TT-clear state and allow scheduling or cleanup to proceed safely."
  | .allocDev => hcdContract "alloc_dev" .int [devParam] .task (.feature .deviceContext)
      "usb_alloc_dev is creating a non-root-hub device and the HCD needs private device state."
      "Return nonzero on success with an owned controller context. Return 0 on failure and release all partial allocations."
  | .freeDev => hcdContract "free_dev" .void [devParam] .task (.feature .deviceContext)
      "usb_disconnect is releasing an allocated device after endpoint shutdown."
      "Release controller slots and private device state after the hardware no longer references them."
  | .allocStreams => hcdContract "alloc_streams" .int
      [devParam, ⟨"eps", .endpoints⟩, ⟨"num_eps", .uint⟩, ⟨"num_streams", .uint⟩, flagsParam]
      .task (.feature .bulkStreams)
      "All num_eps endpoints are configured SuperSpeed bulk endpoints without streams. Supply alloc and free hooks together."
      "Allocate stream state for the endpoint group and return the number provided. A negative errno rolls the group back."
  | .freeStreams => hcdContract "free_streams" .int
      [devParam, ⟨"eps", .endpoints⟩, ⟨"num_eps", .uint⟩, flagsParam] .task (.feature .bulkStreams)
      "The endpoint group owns allocated streams. The caller must stop and drain its stream URBs first."
      "Return 0 once normal bulk scheduling is restored and stream resources can be released, or a negative errno."
  | .addEndpoint => hcdContract "add_endpoint" .int [devParam, endpointParam] .task (.feature .bandwidthSchedule)
      "Stage one addition for this endpoint in a bandwidth transaction. The new descriptor supplies its parameters."
      "Stage new endpoint resources and return 0 or a negative errno. Keep the active schedule recoverable until commit."
  | .dropEndpoint => hcdContract "drop_endpoint" .int [devParam, endpointParam] .task (.feature .bandwidthSchedule)
      "Stage one removal before a possible replacement add for the endpoint. usbcore serializes bandwidth changes."
      "Stage removal and return 0 or a negative errno. Delay irreversible changes until the schedule is committed."
  | .checkBandwidth => hcdContract "check_bandwidth" .int [devParam] .task (.feature .bandwidthSchedule)
      "Add/drop changes are staged before SET_CONFIGURATION or SET_INTERFACE. Supply the add, drop and rollback hooks."
      ("Commit a schedulable endpoint set and return 0. On resource or bandwidth failure, return a negative errno. " ++
       "Keep the former schedule recoverable for reset_bandwidth.")
  | .resetBandwidth => hcdContract "reset_bandwidth" .void [devParam] .task (.feature .bandwidthSchedule)
      "The current bandwidth transaction failed while staging or checking changes."
      "Discard pending additions and removals, release staged resources, and restore the last committed schedule."
  | .addressDevice => hcdContract "address_device" .int [devParam, ⟨"timeout_ms", .uint⟩]
      .task (.feature .hardwareAddressing)
      "A device in the default state needs an address. usbcore supplies a control-transfer timeout."
      "Program the hardware-chosen address and EP0 state within the timeout, returning 0 or a negative errno."
  | .enableDevice => hcdContract "enable_device" .int [devParam] .task (.feature .deviceContext)
      "The device is in the default state and must be made ready for controller-directed commands."
      "Prepare the device context for communication, returning 0 on success or a negative errno on failure."
  | .updateHubDevice => hcdContract "update_hub_device" .int [devParam, ⟨"tt", .translator⟩, flagsParam]
      .task (.feature .deviceContext)
      "The core has fetched hub parameters or is updating an existing hub. TT information is supplied where applicable."
      "Update controller hub context and TT routing data with the current hub geometry. Return 0 or a negative errno."
  | .resetDevice => hcdContract "reset_device" .int [devParam] .task (.feature .deviceContext)
      "USB reset or device recovery has invalidated the hardware device context or its endpoint state."
      "Reset controller state to match the default USB device state and retire stale resources. Return 0 or a negative errno."
  | .updateDevice => hcdContract "update_device" .int [devParam] .task (.feature .deviceContext)
      "The core notifies the HCD after device connection and address assignment, with descriptors available."
      "Refresh hardware context and device capabilities. Return 0 or a negative errno."
  | .setUsb2HwLpm => hcdContract "set_usb2_hw_lpm" .int [devParam, ⟨"enable", .int⟩]
      .task (.feature .usb2LinkPower)
      "usbcore requests USB 2 link power management for a suitable device. The enable flag is 0 or 1."
      "Configure or disable hardware LPM. Return 0 only when the new policy is installed, otherwise a negative errno."
  | .enableUsb3LpmTimeout => hcdContract "enable_usb3_lpm_timeout" .int [devParam, ⟨"state", .usb3LinkState⟩]
      .task (.feature .usb3LinkPower)
      "The core is enabling a permitted U1 or U2 link state. The disable hook is required for rollback."
      "Budget exit latency in the schedule. Return the positive hub-encoded timeout, 0 to decline, or a negative errno."
  | .disableUsb3LpmTimeout => hcdContract "disable_usb3_lpm_timeout" .int [devParam, ⟨"state", .usb3LinkState⟩]
      .task (.feature .usb3LinkPower)
      "The core removes a U1 or U2 timeout, including rollback after parent-hub programming failure."
      "Disable the timeout and restore scheduling assumptions. Return 0 or a negative errno if the command fails."
  | .findRawPortNumber => hcdContract "find_raw_port_number" .int [⟨"port1", .int⟩]
      .task (.feature .sharedController)
      "The core asks for the physical number corresponding to a logical one-based root-hub port."
      "Return the controller's one-based raw port number. The core uses the original number when this hook is absent."
  | .portPower => hcdContract "port_power" .int [⟨"portnum", .int⟩, ⟨"enable", .bool⟩]
      .engine (.feature .portPower)
      "An HCD engine requests extra board power control for a port. The EHCI engine passes a zero-based index."
      "Apply the requested port power state within the caller's locking rules. Return 0 or a negative errno where consumed."
  | .submitSingleStepSetFeature => hcdContract "submit_single_step_set_feature" .int [urbParam, ⟨"is_setup", .int⟩]
      .task (.feature .usb2ElectricalTest)
      "USB 2 electrical certification requests an EP0 test stage. The selector is 1 for SETUP or 0 for DATA and STATUS."
      "Return 0 after queuing the requested stage for one giveback, or a negative errno if submission fails."

def HcdCallback.fieldName (callback : HcdCallback) : String := callback.contract.fieldName

def HcdCallback.required : List HcdCallback :=
  HcdCallback.all.filter fun callback =>
    match callback.contract.availability with
    | .required => true
    | _ => false

theorem HcdCallback.fieldNamesNodup : (HcdCallback.all.map HcdCallback.fieldName).Nodup := by
  decide

/-- Kbuild checks the catalog's ABI against the configured kernel header. -/
def emitHcdAbiAssertions : String :=
  String.join (HcdCallback.all.map fun callback =>
    s!"static_assert(__builtin_types_compatible_p(typeof(((struct hc_driver *)0)->{callback.fieldName}), " ++
      callback.contract.signature.functionPointer ++ "));\n")

end Driver.Linux.Usb
