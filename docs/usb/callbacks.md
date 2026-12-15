# Linux 7.1.8 USB callback contracts

The [callback map](callbacks.json) covers 438 callbacks in 237 groups from the [Linux 7.1.8 declaration inventory](inventory/linux-7.1.8.json). These include 418 fields across 79 types and 20 function arguments. It includes the USB core, host controllers, usbnet, USB serial, HID, USB4 and Thunderbolt, gadget and composite drivers, Type-C and Power Delivery, PHYs, and platform glue. Callback names are qualified by their owner. A name such as `probe`, `setup`, or `set_vbus` can mean different things in each interface.

```bash
python3 scripts/usb-inventory.py query --contracts usb_driver.probe
python3 scripts/usb-inventory.py query --contracts hc_driver.hub_status_data
python3 scripts/usb-inventory.py query --contracts usb_fill_int_urb.complete_fn
python3 scripts/usb-inventory.py query --contracts usb_for_each_dev
python3 scripts/usb-inventory.py query --contracts usb_add_config.bind
python3 scripts/usb-inventory.py query --contracts ucsi_operations.sync_control
python3 scripts/usb-inventory.py query --profile commands --kind callback --list
python3 scripts/usb-inventory.py query --contracts --owner usb_ep_ops --kind callback
```

The query joins the declaration, the callback's operating contract and any Lean capability entries for that qualified name. The [capability catalog](capabilities.json) describes which interfaces this repository models, generates, or accesses through native Linux code.

A callback can be passed directly to a function. For example, `usb_fill_int_urb.complete_fn` describes the completion later called through `urb.complete`. The fill helper stores the pointer. The execution context in the callback record concerns giveback. The owning operation shows the argument under `parameter_contracts`. Querying `usb_add_config.bind` also works when the public prototype leaves that argument unnamed. The index pairs argument positions with the exported definition.

The snapshot includes 50 slots from eleven selected driver-local headers. They cover USB ATM, storage, USB/IP event handling, gadget audio, Ethernet and serial helpers, UCSI, host-controller overrides, OHCI host negotiation and xHCI platform hooks. The query marks these headers as `driver-local`. A local callback can require participation in its owning driver. See the [operation contracts](operations/README.md) for the related functions, macros and exports.

## Read a contract

Each group identifies a type or function `owner` and its field or argument names in `slots`. Every callback appears in exactly one group. A group describes the operation's `role`, its `context` and `locking`, any `lifetime` obligations, and how callers interpret `returns`. If grouped slots differ, the entry names the affected slots. The `sources` array gives paths relative to the pinned kernel tree and one-based line numbers for declaration comments, dispatch sites, or representative implementations.

| Context | Meaning |
| --- | --- |
| `sleepable` | The referenced dispatch is in task context. A caller can still hold a mutex or impose allocation and lock-order restrictions. |
| `atomic` | The callback must be safe in a non-sleeping path. The entry identifies IRQ, bottom-half or spinlock constraints where established. |
| `mixed` | Execution can originate in either context under API rules such as allocation flags, or the callback enters with an IRQ-safe lock and can only sleep after explicitly dropping it. |
| `caller-dependent` | The wrapper forwards inline or the platform owns the dispatch. Check the concrete call path before relying on any sleepability or lock guarantee. A few legacy slots have declaration evidence without a verified dispatch in the pinned tree. |

A root-hub `hc_driver.hub_control` request runs synchronously in task context. Status polling through `hc_driver.hub_status_data` must be atomic-safe because it can run in a root-hub timer or controller event path. The `ci_hdrc_platform_data.hub_control` override enters with the EHCI lock held and IRQ state saved. Tegra releases that lock and restores IRQ state for its reset delays, then reacquires the lock before returning. [Read the host-controller overview](roles.md#host-controllers-and-pciplatform-attachment).

Both `urb.complete` and `usb_request.complete` are atomic-safe ownership handoffs. On the host, the HCD retires its resources and usbcore unmaps before invoking the transfer callback. On the gadget side, a successful queue commits the UDC to one giveback, and the UDC may give back a canceled request after dequeue returns. [Read the host URB lifecycle](linux-contracts.md#submit-and-complete-urbs) and [gadget request lifecycle](roles.md#gadget-controllers-gadget-drivers-and-composite-functions).

USB serial lifecycle callbacks run through USB core or the TTY port lifecycle. Completions can run concurrently with the TTY paths. In usbnet, receive and transmit framing hooks run in non-sleeping paths, while link-reset and receive-filter hooks have workqueue dispatch. Follow the source references for the callbacks in use, especially when the same driver calls a hook from more than one path. [Read the USB serial authoring reference](serial.md).

## Verify the source references

The test compares callback owners and field names against the checked-in declaration inventory. An extracted Linux 7.1.8 tree additionally lets it check that the source locations exist. The tests check coverage and source locations. Callback semantics are reviewed against the referenced call paths.

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests/usb-inventory -p test_callbacks.py -v
USB_INVENTORY_TEST_KERNEL=/path/to/linux-7.1.8 PYTHONDONTWRITEBYTECODE=1 \
  python3 -m unittest discover -s tests/usb-inventory -p test_callbacks.py -v
```
