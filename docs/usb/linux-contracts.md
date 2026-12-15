# Linux 7.1.8 USB interface-driver contracts

A host-side peripheral driver usually implements `struct usb_driver` and binds to one interface of an enumerated device. Usbcore owns enumeration, standard configuration bookkeeping and host transfer dispatch. The interface driver selects endpoints, defines the device protocol and coordinates the Linux subsystem that consumes or supplies its data. The device's own protocol still defines register requests, report layouts, sequencing, frame boundaries, retries and recovery.

This reference describes the pinned Linux **7.1.8** behavior. Kernel paths at the end of each section provide provenance. Check [USB roles](roles.md) for controller and device-side work.

## Choose a transfer and describe setup

| Need | Linux contract | Information the device specification must supply |
| --- | --- | --- |
| Device, interface or endpoint request | Endpoint zero control transfer with SETUP, an optional DATA stage and a STATUS stage | Direction, request type and recipient, request, value, index, data length, timeout, minimum or exact reply length |
| Reliable application data at available bandwidth | Bulk IN or OUT, blocking message, queued URBs, or scatter/gather | Active endpoint per direction, framing and short-packet policy, ordering, device-specific error recovery |
| Periodic bounded data | Interrupt IN or OUT, queued URBs for recurring service | Active endpoint, packet bounds, interval, short or malformed-report policy |
| Time-sensitive best-effort data | Isochronous IN or OUT, multiple queued URBs with per-packet descriptors | Alternate settings, bytes per interval, packet layout, lead time and missed-packet policy |
| Independent queues through one endpoint | SuperSpeed bulk streams, when the device protocol and HCD support them | Endpoint group, requested and minimum stream count, stream-to-command mapping |

USB direction is from the host's point of view. An endpoint address includes the direction bit and the endpoint number. Supply the number to `usb_snd*pipe` or `usb_rcv*pipe` and select the matching type. EP0 serves the whole device, while a class or vendor request may target one interface or endpoint through its recipient and `wIndex`. Protocol request fields are host-order in the synchronous API. An explicit control URB uses an 8-byte `struct usb_ctrlrequest` with little-endian `wValue`, `wIndex`, and `wLength`. Its setup packet remains live through completion, and `wLength` must equal the transfer-buffer length. A zero-length control request uses the OUT pipe and has no data buffer.

Kernel references `include/uapi/linux/usb/ch9.h`, `include/linux/usb.h` and `drivers/usb/core/urb.c`.

## Match and bind an interface

- Use `module_usb_driver` for one ordinary module registration or pair `usb_register` with `usb_deregister`. Supply a name, probe, disconnect and a zero-terminated `usb_device_id` table. `MODULE_DEVICE_TABLE(usb, ids)` exports modalias data. Use the specific VID/PID or vendor and interface match before general class matches in the static table. Match flags select the fields that participate. Device revision bounds compare the descriptor's `bcdDevice`. `driver_info` carries match-specific policy or quirks.
- Matching uses the current alternate setting for interface class, subclass, protocol and number. If the device class is vendor-specific (`0xff`), an entry using any interface match field also needs a vendor match. `USB_DEVICE` matches a device identity and can match **each** interface on that device. Qualify the table or validate the interface and descriptor layout in probe to avoid taking an unrelated function. An interface association descriptor (IAD) groups related interfaces and conveys function class. Each interface still needs its own binding or claim.
- Usbcore tries dynamic IDs before the static table in probe. A dynamic ID can override the intended static selection. Validate endpoints and required capabilities after every match. `no_dynamic_id` suppresses this driver's sysfs dynamic ID facility. Usbcore also rejects probe if the device or interface is unauthorized or the device is otherwise owned.
- Probe runs in task context with the USB device and current interface serialized, and usbcore autoresumes the device. Return 0 for ownership, `-ENODEV` or `-ENXIO` to decline, or a specific errno for initialization failure. Unwind resources acquired by a failed probe on its error path. Publish private state and client callbacks only once their prerequisites are initialized. Use `usb_set_intfdata` and `usb_get_intfdata` for binding-local state.
- A driver quirk is local protocol policy, commonly selected via `id->driver_info`. Usbcore quirks are device-wide policy and can alter descriptors, wait times, reset and resume, LPM, or endpoint visibility. The descriptor tree has already passed through usbcore's parser and quirk processing. Keep the driver's device-specific exceptions separate from the raw descriptor values.

Kernel references `drivers/usb/core/{driver,config,quirks}.c`, `include/linux/{usb,mod_devicetable}.h`, `include/linux/usb/quirks.h` and `Documentation/driver-api/usb/{callbacks,hotplug}.rst`.

## Find descriptors and own the right objects

| Operation | Lifetime and meaning |
| --- | --- |
| `interface_to_usbdev(intf)` | Borrows the parent `usb_device`. An independent lifetime needs `usb_get_dev` and `usb_put_dev`. |
| `usb_get_intf` and `usb_put_intf` | Hold/release an interface object reference. A reference keeps memory live, while binding, configuration, transport availability and private state have separate lifetimes. |
| `usb_ifnum_to_if`, `usb_altnum_to_altsetting`, `usb_find_alt_setting` | Borrow a descriptor-selected object or return NULL. Look up the descriptor's number, since the arrays can be sparse or out of order. Hold the applicable binding or USB device lock and keep the configuration/current setting stable as required by the operation. |
| `cur_altsetting->endpoint` and `usb_find_common_endpoints` | Parsed endpoints of that alternate setting. The helper picks the first requested bulk/interrupt endpoints and returns an error if any requested direction is missing. The reverse helper searches from the end. Choose an exact address or enforce additional properties when the protocol requires them. |
| `intf_assoc`, `extra` and `extralen`, `usb_get_extra_descriptor` | Borrow class-specific descriptor data. Walk length-prefixed descriptors within the enclosing bounds. Check type, subtype, minimum length and any internal indexes. Treat any pointer into the descriptor data as borrowed. |
| `usb_endpoint_*()` | Classify direction and type, extract the number and decode the lower 11 bits of `wMaxPacketSize` as the maximum for an individual packet. `usb_endpoint_max_periodic_payload` computes the bytes per service interval from speed, transaction multipliers and companion descriptors. Use protocol lengths for reports and bulk messages. |
| `usb_find_interface(driver, minor)` | Borrow an interface by USB minor and driver, or return NULL. The implementation drops its temporary device reference before returning. Serialize lookup and acquisition of driver state against deregistration and disconnect. |
| `usb_get_descriptor`, `usb_string`, `usb_get_status` | Sleepable control requests. Descriptor reads can be short and expose a byte count or errno. `usb_string` produces a NUL-terminated UTF-8 string on success and returns its byte count. `usb_get_status` returns zero with host-order output for the requested status type, or a negative error. |

Little-endian descriptor members need conversion before arithmetic. Validate lengths before decoding replies or indexing companion descriptors. Preserve the distinction between a discovered descriptor and an endpoint currently enabled for submission.

Kernel references `include/linux/usb.h`, `include/uapi/linux/usb/ch9.h`, `drivers/usb/core/{usb,message,config}.c` and `drivers/usb/core/file.c`.

## Change interface settings and manage sibling claims

- Use `usb_set_interface(udev, ifnum, alt)` in task context for an interface the driver owns. Stop new submissions and retire all I/O on that interface first. On success, rebuild the endpoint selection from the new current alternate setting. Toggle state and host bandwidth allocation can change, and changing settings can release streams. A failure can leave endpoints disabled even when the previous `cur_altsetting` pointer still appears in place. Treat recovery as an explicit state transition.
- `usb_reset_configuration` sends `SET_CONFIGURATION` for the active configuration under the device lock. It preserves bindings but resets alternate settings, endpoint halts and host state across the configuration. It can leave endpoints disabled on failure. Prefer a per-interface operation for a composite device. A normal `usb_set_configuration` destroys existing interface objects and bindings. The exceptional interface-driver API `usb_driver_set_configuration` reports queueing only, and cannot report the configuration change's eventual result.
- A composite function may span control and data interfaces. Resolve sibling numbers from the protocol's functional descriptor or IAD, validate the sibling's role and endpoints, and call `usb_driver_claim_interface(driver, sibling, data)` under the USB device lock. Probe already has that lock. Claim bypasses the sibling's ordinary probe, establishes binding data and can fail with `-EBUSY` for an already bound interface or `-ENODEV` for an absent or unauthorized interface. Unwind successful claims on partial probe failure.
- `usb_driver_release_interface` is synchronous and can invoke the sibling's disconnect before returning. Call in task context with the USB **device** lock. Probe and disconnect already have that lock. Plan one shared teardown owner, clear each published association at the appropriate time, and avoid holding a driver's private lock over release if the sibling callback needs it. Balance each independently acquired interface or device reference.

Kernel references `drivers/usb/core/{driver,message,config,usb}.c`.

## Run a synchronous transfer

Each call can sleep. Keep the device, binding, endpoint and buffer usable for the entire operation. The blocking message functions hide the URB handle. Disconnect must stop new calls and wait for callers already inside them. Avoid waiting under a lock those callers need to finish.

| API | Result and buffer |
| --- | --- |
| `usb_control_msg` | Nonnegative actual byte count, including short success and zero for no data, or a negative errno. Nonempty data uses a DMA-safe buffer. Errors expose no partial length through this API. |
| `usb_control_msg_send` | Copies nonempty OUT data to an internal buffer, so caller memory can be on the stack. Returns 0 for any nonnegative underlying transfer result, or a negative errno. |
| `usb_control_msg_recv` | Copies into the caller's buffer only on an exact-length reply. Returns 0 on success, `-EREMOTEIO` for a nonnegative mismatched byte count, or the underlying negative error. Zero requested length and NULL output are invalid. |
| `usb_bulk_msg` and `usb_interrupt_msg` | Zero or negative errno, with a separate actual length after the submit/wait path. Short success and partial data on error are possible. Initialize caller-owned length before calling if reading it on every error path, since validation or allocation can fail before it is written. `usb_interrupt_msg` forwards to the bulk helper, which uses an interrupt URB for an interrupt endpoint. A nonempty buffer must be DMA-safe. |
| `usb_bulk_msg_killable` | Same data contract with a signal-killable wait. Linux 7.1.8 allows a potentially unbounded wait for a nonpositive timeout. This still uses a hidden URB. |

A nonkillable wait in Linux 7.1.8 uses the 60,000 ms maximum when given a nonpositive timeout or a timeout above that maximum. Submission, scheduling, cancellation and quirks can add latency outside the wait. A transfer that completes as the timeout fires may supply its own status. Bound requested time explicitly when disconnect must drain synchronous operations.

Kernel references `drivers/usb/core/message.c` and `include/linux/usb.h`.

## Submit and complete URBs

1. Allocate with `usb_alloc_urb(0, gfp)` for a non-ISO request or the required number of packet descriptors for ISO. Fill device, pipe, transfer buffer and length, completion, context and applicable flags. Fill helpers configure control, bulk and interrupt fields. For interrupt, give `usb_fill_int_urb` the descriptor's raw `bInterval`. It decodes high-speed and SuperSpeed intervals to microframes while full/low-speed interrupt intervals are in frames. Check the actual scheduled interval after completion when it matters.
2. Save any references and publish state required by completion **before** `usb_submit_urb`. Use an allocation mask compatible with the call path, such as `GFP_ATOMIC` from a completion handler. A zero return transfers request ownership to usbcore/HCD and promises one completion for that submission, including if canceled later. Completion can race with the submitting thread. A negative return leaves ownership with the caller and produces no completion for that submission. Roll back accounting, anchors and references on this path.
3. Leave URB fields, setup data, transfer contents, context and all backing memory stable while the HCD owns the URB. Completion returns ownership. Its code must be atomic-safe even if invoked in the caller's context. Read the completion status and actual length there. Validate success and lengths before publishing data. Short success can be valid, invalid or meaningful according to the protocol. `URB_SHORT_NOT_OK` requests `-EREMOTEIO` on short non-ISO IN. `URB_ZERO_PACKET` requests short-packet termination for bulk OUT with an extra ZLP when needed. Use it only if the wire protocol calls for it.
4. Before returning, a completion can free or resubmit the URB, queue work, or hand it off to a client whose lifetime is synchronized. Each successful resubmission starts another ownership interval. Stop submission and drain callback tails before releasing client state. For bulk and interrupt endpoint errors or unlinks, the physical endpoint queue stops until affected givebacks are retired. Drivers can use this to remove queued dependents on failure. Control has a short-read exception and ISO scheduling continues.

Most callers supply `kmalloc`-backed DMA-ready storage and let usbcore map and unmap it. Keep stack, vmalloc and arbitrary caller pointers out of the default direct DMA path. Usbcore handles the mapping for a control setup packet, which also needs DMA-safe backing. `URB_FREE_BUFFER` calls `kfree` on `transfer_buffer` when the final URB reference drops. Track control setup storage separately. Get a temporary URB reference with `usb_get_urb` before concurrent cancellation when completion could otherwise free it. `usb_free_urb` drops one reference. Use the cancellation or drain operation when ownership is still with the HCD.

For `usb_alloc_coherent`, retain the CPU pointer and DMA handle, set `URB_NO_TRANSFER_DMA_MAP` and `transfer_dma`, and pair with `usb_free_coherent` after I/O drains. `usb_alloc_noncoherent` also returns a scatter/gather table. With the default DMA path, set `urb->sgt` in addition to the premapped buffer fields so usbcore synchronizes the buffer on ownership changes. Match direction and allocation arguments in `usb_free_noncoherent`. `usb_intf_get_dma_device` acquires a reference to the underlying DMA device or returns NULL. Release a successful lookup with `put_device`. Leave DMA mask policy to the controller because its DMA device is shared by the bus.

Kernel references `include/linux/usb.h`, `drivers/usb/core/{urb,hcd,usb}.c` and `Documentation/driver-api/usb/{URB,dma}.rst`.

## Cancel a request or a queue

| Operation | Contract |
| --- | --- |
| `usb_unlink_urb` | Asynchronous cancellation. `-EINPROGRESS` means accepted and completion will use `-ECONNRESET`. Other returns can mean the transfer is no longer linked, even while its callback is pending. Completion can run during unlink. Keep a live URB reference and release any lock completion needs before calling. |
| `usb_kill_urb` | Task context. Requests synchronous cancellation, normally giving `-ENOENT` if it wins. Rejects submissions while running and waits until the URB and its completion handlers are idle. It can be reused once the lifecycle permits another submission. |
| `usb_poison_urb`, `usb_unpoison_urb` | Same synchronous drain and a submission prohibition that persists until reversed. The block/unblock helpers change the rejection count without draining. Balance the relevant calls on any reusable path. |
| `init_usb_anchor`, `usb_anchor_urb`, `usb_unanchor_urb` | The driver owns the anchor storage. An anchor takes a URB reference. Anchor before submitting and unanchor on every submit failure. An idle URB left on the list can stall the anchor drain because giveback will never remove it. Giveback removes the anchor reference before calling completion and suppresses anchor-idle wakeups around the callback. |
| `usb_kill_anchored_urbs`, `usb_poison_anchored_urbs` | Drain anchored submissions and their completion handlers from task context. Poison also rejects submissions of subsequently anchored URBs. The caller still needs to gate producers, synchronize anchor/submit transitions and handle URBs which have already been explicitly unanchored. |
| `usb_wait_anchor_empty_timeout`, `usb_anchor_empty` | The timed wait returns nonzero on anchor quiescence and zero on timeout. It observes giveback's wakeup suppression. The plain test only checks the list at the instant of observation. |
| `usb_get_from_anchor`, `usb_scuttle_anchored_urbs` | Take the oldest anchored URB with a reference, or remove all anchor references. Use the cancellation APIs to stop transfers that are still active. |

A sleepable drain must run outside any spinlock and any other lock taken by a completing request. For a reusable queue, gate submission first, drain in a sleepable context, then reopen only after the state change is complete. For disconnect, make the gate permanent, cancel deferred work and drain all sources before freeing the anchor, requests, buffers or private state. An anchor covers only submissions tracked under its own lifetime and synchronization.

Kernel references `drivers/usb/core/{urb,hcd}.c`, `include/linux/usb.h` and `Documentation/driver-api/usb/anchors.rst`.

## Scatter/gather, bulk streams and isochronous queues

- **Scatter/gather.** `usb_sg_init` prepares bulk or interrupt I/O over a scatterlist. `usb_sg_wait` submits, blocks and releases internal allocations. Then read `io->status` and `io->bytes`. `usb_sg_cancel` can prevent submission or asynchronously stop an in-progress request. Keep the scatterlist and request block alive until the wait's cleanup and the cancellation caller are finished. A zero requested length uses the entire supplied list. For manual SG URBs, usbcore can impose max-packet multiples for all but the last entry, according to the bus capability. Select the supported path and let usbcore handle mapping for this API.
- **Bulk streams.** `usb_alloc_streams` requires configured SuperSpeed or faster device, an HCD that implements stream allocation and a group of bulk endpoints of the current alternate setting. With I/O quiesced, request at least two streams. Use the returned stream count, which can be smaller than requested. Set `urb->stream_id` to 1 through that count. ID 0 is reserved while streams are configured. Use a protocol-level command identifier and handle differing completion order across stream IDs. Drain I/O before `usb_free_streams`, which returns 0 or a negative error in Linux 7.1.8. Usbcore attempts stream cleanup at interface unbind, and alternate-setting changes can invalidate the allocation.
- **Isochronous.** Configure the alternate setting that supports the needed bandwidth. Allocate one descriptor per packet, set `number_of_packets`, `interval` in linear units, and each packet's `offset` and requested `length` within the buffer. Packet size limits depend on speed, transaction multiplier and endpoint companions, including high-speed eUSB2 or SuperSpeedPlus rules when applicable. Keep multiple URBs in service to avoid scheduling gaps. Even on URB-level success, check each descriptor's `status` and `actual_length`, and bound every subspan before decoding.
- **ISO timing.** An active endpoint queue normally schedules a new URB after the previous one. If that slot already expired, `URB_ISO_ASAP` selects the first unexpired slot, which may break stream phase. Without it an expired slot can cause skipped packets or submission failure. On giveback, use `start_frame` and the HCD's frame-counter range when associating samples with time. ISO queues continue after errors and cancellation. `usb_get_current_frame_number` exposes the bus frame counter, whose horizon is HCD-specific.

Kernel references `include/linux/usb.h`, `drivers/usb/core/{message,urb,hcd,usb}.c` and `Documentation/driver-api/usb/{URB,bulk-streams}.rst`.

## Quiesce, recover and resume

| Event | Driver actions and guarantees |
| --- | --- |
| **Disconnect, unbind or module removal** | Disconnect is sleepable and can race with open files, workers, queued I/O and completions. Withdraw public entry points, mark disconnected, stop producers, and make blocked waiters exit. Retire asynchronous requests and drain synchronous calls, workers and callbacks before returning. Keep state separately referenced if existing file handles need to survive to return a disconnected error. Usbcore normally disables endpoints and drains URBs before the callback. A present device with `soft_unbind` skips that step. Handle transfer failures even before the callback. |
| **Bulk or interrupt STALL** | `-EPIPE` at completion can indicate an endpoint halt. Gate new I/O, retire queued requests, then call sleepable `usb_clear_halt` for that endpoint. It clears the device halt and resets the host endpoint state on success. `usb_reset_endpoint` resets host-side state only. A control STALL can signal a rejected or unsupported request. Recovery on EP0 follows the control protocol. |
| **Runtime autosuspend** | Set `supports_autosuspend` only with a PM design. A successful sleepable `usb_autopm_get_interface` resumes and holds a usage reference. Balance it with a put after I/O. A failed get leaves no reference. The atomic `_async` get/put queue PM work and need driver synchronization. Success of the async get can precede actual resume. The `_no_resume` and `_no_suspend` forms only change accounting. Remote wakeup requirements are per interface and checked across the device. |
| **Suspend and resume** | Suspend stops submissions and drains requests so the device can sleep. Runtime suspend can reject a busy transition. System suspend can proceed despite an interface suspend error or a runtime PM reference, and usbcore can unbind drivers lacking suspend/resume hooks. Resume restarts eligible I/O after state and endpoints are ready. `reset_resume` restores state lost across a reset in suspend. Without it, usbcore can unbind and later rebind. A suspend may also be followed by disconnect. |
| **Device reset** | Sleepable `usb_reset_device` takes effect across all interfaces and requires the USB device lock. Outside a callback that already holds it, use `usb_lock_device_for_reset` and release the lock on success of acquisition. This helper fails if disconnected, suspended, unbinding or unable to acquire promptly. Atomic callers can schedule with `usb_queue_reset_device`, which can be skipped if its interface unbinds before the work runs. |
| **Reset callbacks** | A successful `pre_reset` stops submissions, drains active URBs and saves state. `post_reset` can run even when the reset failed. Restore state only after validating transport availability and allow I/O when ready. A nonzero `pre_reset` leads to forced unbind, so that binding may never see `post_reset`. Missing callback pairs or a nonzero post-reset result can also cause rebinding. Reset paths use a no-I/O allocation context. |

Independently synchronize file operations, URB callbacks, subsystem calls and deferred work with usbcore's binding lifecycle. Establish one lock order across process callbacks and the I/O path. A callback holding the USB device lock can deadlock if it waits for a worker acquiring that lock. Managed allocation and minor deregistration leave the driver responsible for draining asynchronous users of private state.

PM resume can invoke the driver's callbacks during a sleepable PM get. Acquire the PM reference before taking a private lock needed by resume, or design an explicit ordering that allows the callback to run. Use the same care for synchronous PM put, reset and sibling interface release. Probe, disconnect and reset paths should avoid waiting for userspace.

Kernel references `drivers/usb/core/{driver,hub,usb,message,file}.c` and `Documentation/driver-api/usb/{callbacks,power-management,persist}.rst`.

## Publish to a Linux subsystem

Use the target subsystem's registration, open/close and disconnect or removal contracts alongside USB binding. For a USB-major character device, `usb_register_dev` allocates a minor and creates a device node through the usbmisc class. `usb_deregister_dev` withdraws that minor. Open files may still use their own references and file operations after the minor is withdrawn. With sysfs use device attribute groups, and synchronize state across attribute handlers and teardown. The optional `usb_driver.unlocked_ioctl` is the USBFS delegation hook. A normal protocol driver should expose its supported subsystem ABI through that subsystem.

For observation across the bus, pair `usb_register_notify` and `usb_unregister_notify` to receive blocking-notifier events for USB device and bus add/remove. These events do not establish interface ownership. Keep event objects properly referenced if deferring work and coordinate against hardware removal.

Kernel references `include/linux/usb.h`, `drivers/usb/core/{file,devio,notify}.c` and `Documentation/driver-api/usb/writing_usb_driver.rst`.

## Interpret errors by phase

| Phase | Examples and meaning |
| --- | --- |
| Probe | `-ENODEV` or `-ENXIO` declines ownership. Allocation, malformed required protocol data and hardware setup can fail separately. |
| Submission | `-EBUSY` already active, `-EPERM` blocked or poisoned, `-ENOENT` missing or disabled endpoint, `-ENODEV` absent or unusable device state, `-EHOSTUNREACH` submission suspended, `-ESHUTDOWN` controller shutdown. Examples of other errors are `-ENOEXEC` for missing control setup, `-EBADR` for a control length mismatch, `-EMSGSIZE` for invalid transfer or packet size, and `-ENOSPC` for unavailable bandwidth. Validate pipe type and direction before submitting. The core type check can warn and continue submission. |
| Giveback | `0` success, `-ENOENT` synchronous cancellation, `-ECONNRESET` asynchronous cancellation, `-ESHUTDOWN` shutdown or unplug. `-EPIPE` is transfer STALL. `-EREMOTEIO` indicates a short read with short-read rejection enabled, or a receive helper's length mismatch. `-EOVERFLOW` indicates excess data. `-EPROTO`, `-EILSEQ` and `-ETIME` can represent bus faults or loss of contact. The HCD cannot always distinguish them. |
| Blocking wait | `-ETIMEDOUT` is a software wait timeout when cancellation wins. The device might have performed part of a timed-out command. Follow the device's retry/idempotency rules before sending it again. Bulk actual length can be positive on errors. |
| Individual ISO packet | Check packet status independently. `-EXDEV` can represent an unserviced packet. Preserve sample order and gaps using the packet descriptors. |

Keep separate representations for submission result, final transfer status, transferred length and protocol validity. Treat physical disconnection as possible during every phase.

Kernel references `drivers/usb/core/{urb,hcd,message}.c` and `Documentation/driver-api/usb/error-codes.rst`. Where older prose differs from Linux 7.1.8, the pinned implementation governs. In this version, `usb_free_streams` returns an integer. `usb_kill_urb` cancels synchronously and `usb_unlink_urb` cancels asynchronously.
