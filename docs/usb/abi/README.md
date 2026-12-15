# Linux 7.1.8 USB userspace interfaces

The [checked-in snapshot](linux-7.1.8.json) indexes 1,095 entries from 161 Linux files. Use it to identify what userspace can observe or control and find the upstream contract. Use the [declaration inventory](../inventory/README.md) for C types, callbacks, ioctl definitions and exports. Use the [authoring profiles](../README.md) to check which operations a generated driver can provide.

## Find a userspace interface

Run these commands from the repository root with Python 3.9 or newer. Queries use the snapshot and work without an extracted kernel tree.

```sh
python3 scripts/usb-abi.py query authorized --list
python3 scripts/usb-abi.py query --area type-c-pd --list
python3 scripts/usb-abi.py query --source '*/sysfs-devices-power' --list
python3 scripts/usb-abi.py query '*mass_storage.name*' --glob --kind attribute --list
python3 scripts/usb-abi.py query '*acm.<instance>/console' --glob --status reference
python3 scripts/usb-abi.py query 'usbcore.*' --glob --kind parameter --list
python3 scripts/usb-abi.py query '/sys/bus/usb/drivers/<driver>/*bind' --glob --list
python3 scripts/usb-abi.py query USB_CHARGER_STATE
python3 scripts/usb-abi.py query MODALIAS --glob --kind event --area host
python3 scripts/usb-abi.py query usbmon --list
python3 scripts/usb-abi.py query 'MON_IOC*' --glob --source '*/mon_bin.c'
python3 scripts/usb-abi.py query 'LPIOC_*' --glob
python3 scripts/usb-inventory.py query 'USBDEVFS_*' --glob --list
python3 scripts/usb-inventory.py query 'FUNCTIONFS_*' --glob --list
```

The default text match ignores case and searches the documented name and any uevent keys. `--glob` uses a case-sensitive shell wildcard pattern. With text omitted, filters alone select entries. Repeat `--area`, `--kind` or `--status` to match any of the specified values within that filter. `--source` matches a kernel-relative path with shell wildcards. The default output is a JSON array. `--list` prints a source location, status, name and any indexed access annotation per line. The command returns 1 for an empty result or snapshot drift and 2 for an error.

Each entry stores the kernel-relative `source` and one-based `line`. Entries from `Documentation/ABI` retain the spelling and placeholders of the source. That includes the historical `/config/usb-gadget/gadget` spelling. At runtime, the native gadget group is `usb_gadget` under the actual configfs mount, and `gadget` stands for the user-selected name. `kind` distinguishes a path, an attribute listed under a directory, a uevent, a kernel command-line parameter, and a UAPI family or symbol. `parent_line` locates the surrounding `What` for an attribute from a configfs document. `date` and `kernel_version` reproduce source annotations when present. `access` and `access_line` index explicit access wording or the mode declared in source. `conditions` lists applicable kernel configuration predicates. The running kernel, mount, provider and calling process determine actual access and availability. An absent access field means that the extractor recorded no annotation.

`status` values `stable`, `testing`, `obsolete` and `removed` are the source directory classifications described in Linux `Documentation/ABI/README`. Preserve the record's source when comparing duplicates. Documentation can describe successive spellings or retain historical paths in several files. `reference` identifies kernel documentation, a header or an implementation outside `Documentation/ABI`. For uevent producers in C, `keys` lists the indexed keys and `key_lines` maps each key to its source line. Where present, `definition` holds the source declaration for an ioctl, data structure, module parameter or configfs attribute. The monitor's compatibility records identify the `CONFIG_COMPAT` condition. These references describe the pinned source. Follow the upstream contract for assumptions about stability, privileges and state changes.

## Choose what a fixture should exercise

| Interface | Native Linux behavior and fixture checks |
| --- | --- |
| USB sysfs descriptors and topology | Use device, interface and endpoint attributes to identify the actual binding before checking higher-level behavior. Match VID/PID, the interface identity and parent topology. Resolve the kernel-assigned bus and device numbers at runtime. For a composite device, check the intended interface's `driver` link. For reconnect, wait for removal of the old instance and resolve the new instance. |
| USB authorization, matching and power | `authorized`, `new_id`, `bConfigurationValue`, driver bind/unbind, and PM controls change Linux state. Isolate writes in the test guest or a dedicated device fixture. For PM, check the permitted transition and restart behavior. For authorization or binding, check both the result of the write and which interface subsequently binds. Check whether the relevant power, wakeup or link-PM capability exists on the fixture. |
| `/dev/bus/usb/BBB/DDD` and `USBDEVFS_*` | Native usbfs exposes a device handle. Descriptor and status queries can help locate a device. Interface claims, transfers, resets and driver detachment have lifecycle effects. A userspace test that claims an interface should use a separate fixture or phase from a kernel driver that owns it. Check completion status and actual length for transfers and close handles before reconnect. Linux documents synchronous requests and asynchronous submissions in `Documentation/driver-api/usb/usb.rst`. Get ioctl definitions from `include/uapi/linux/usbdevice_fs.h`. |
| usbmon and debugfs | Use `/dev/usbmonN` to observe requests and completions at the HCD boundary. Bus zero covers all buses. Match completion to submission by the request identifier and check for dropped records before making absence claims. `/sys/kernel/debug/usb/devices` is a topology view. The usbmon debugfs text API is deprecated. These views depend on the kernel configuration and access policy, and a request trace cannot establish the exact signal sequence on the wire. See `Documentation/usb/usbmon.rst`. |
| Configfs gadget and `/sys/class/udc` | Create an isolated gadget instance under the configfs `usb_gadget` directory, create native functions and a configuration, and link the functions into that configuration. Writing `UDC` binds the gadget to a controller, and an empty string unbinds it. Observe the UDC `function` and `state`, then verify host enumeration and the function's actual I/O. Unbind before dismantling the fixture. To test storage, use a dedicated backing image and check the data read on the host side. See `Documentation/usb/gadget_configfs.rst` and `Documentation/usb/gadget-testing.rst`. |
| FunctionFS, GadgetFS and Raw Gadget | FunctionFS serves a native composite function from userspace. Mount the named instance, write descriptors and strings via `ep0`, and consume setup and lifecycle events there. Data endpoints appear after descriptors and strings are accepted. `ready` reports readiness of that function. Use a native UDC or `dummy_hcd` for a controlled test. GadgetFS is another native userspace gadget interface with its own lifecycle. Upstream documents Raw Gadget as a debugging feature. See `Documentation/usb/functionfs{,-desc}.rst`, `Documentation/driver-api/usb/gadget.rst` and `Documentation/usb/raw-gadget.rst`. |
| Type-C, PD, role, PHY and extcon | Read the Type-C port and partner attributes alongside `/sys/class/usb_role/<switch>/role` and the resulting host or UDC state. The Type-C ABI handles Type-C role requests. Data role, power role, negotiated capabilities and active controller state can change independently. Sysfs shows provider-reported state. Check partner arrival and departure, accepted or rejected role requests, and I/O after a transition. A software fixture can exercise driver and role-policy integration. Physical signaling, PD negotiations and mux timing require a capable hardware fixture. |
| Class interfaces, USB/IP and uevents | Select the consumer-facing sink the device needs. Examples include evdev, TTY, block, ALSA, netdev and V4L2. Verify meaningful data there. A USB sysfs match or uevent establishes identity or a transition. USB/IP has a separate native transport and protocol documented in `Documentation/usb/usbip_protocol.rst`. Device numbers, paths and event timing depend on the fixture. |

The HID raw device path is selected by userspace device management. Use `HIDIOCGRAWINFO` to check that a matching HID device uses the USB bus. The UVC host interface provides `UVCIOC_CTRL_MAP` and `UVCIOC_CTRL_QUERY` for extension unit controls. For a native printer at `/dev/usb/lp<N>`, the printer driver's `LPIOC_GET_PROTOCOLS`, `LPIOC_GET_BUS_ADDRESS` and `LPIOC_GET_VID_PID` return pairs of native C `int` values. `LPIOC_GET_DEVICE_ID` copies the IEEE 1284 device ID with its two-byte big-endian length prefix, bounded by the length encoded in the ioctl. The legacy `LPGETSTATUS` returns one C `int` through the caller's output pointer.

The driver core supplies the USB bus's `drivers_probe` and `drivers_autoprobe` files. The `bind` and `unbind` files require a registered driver that exposes them. The `/sys/module/usbcore/parameters/` entries describe access to parameters while the kernel runs. The `usbcore.*` records point to the boot option documentation. The same parameter names are used without the module prefix when loading usbcore as a module.

USB serial tests use the shared TTY ABI, USB input tests use evdev, and the CDC ECM fixture uses Linux netdev ioctls, packet sockets and network counters. The index links to the interfaces used by those fixtures. Match a selected TTY, input node or network interface to the USB interface through sysfs. For mass storage, resolve the block device from the matching USB device's descendants. A CDC WDM driver can publish a `/dev/cdc-wdm<N>` node when a matching interface registers with the driver.

Read attributes documented as status for observation. A file opened read-only can still initiate an operation. The repository's [command profile](../commands.md) runs USB transfers when userspace reads its binary response attribute. The [QEMU fixture](../../../tests/qemu/usb-system.c) uses native configfs mass storage and HID functions with a dummy UDC while checking Type-C role transitions and host access. The [roles guide](../roles.md) describes the DWC3 and physical-board boundaries. A new Lean profile is required when the requested implementation needs operations or lifetimes absent from the [capability catalog](../capabilities.json), such as arbitrary custom gadget functions, userspace ABI formats beyond the existing profiles, or full controller implementations.

## Coverage and regeneration

The [extractor](../../../scripts/usb-abi.py) walks all four `Documentation/ABI` directories. It selects USB-specific documents, USB namespace paths in shared documents, and explicit groups for generic power, connector and platform features that apply to USB. USB4 and Thunderbolt are included as adjacent connector and tunneling interfaces. The scope includes USB serial and class-specific paths in `Documentation/ABI`, with selected host HID and networking paths. It collects `What` labels, alternative path lines, configfs gadget attribute tables and the supported configfs attribute-list formats. Source-linked references add usbmon, debugfs, usbfs, userspace gadget interfaces and selected classes and protocols. The selectors and reference anchors are explicit in the script.

The index covers the selected documentation and the implementation references named in the extractor. The source-backed configfs entries use the native mount-relative spelling and include attributes such as the ACM and gser `console` control and the Loopback and SourceSink `bulk_buflen` control. The historical documentation keeps its `buflen` spelling. Extended debugfs controls, additional configfs attributes, distribution-specific udev names and the full generic class ABIs require their own sources. The source tree supplies every record. Use the target filesystem and kernel configuration to resolve patterns and check path availability, the upstream descriptions and code to determine permissions, and the target architecture's ioctl encoding to compute ioctl numbers.

The snapshot uses the same extracted `linux-7.1.8.tar.xz` input as the [declaration inventory](../inventory/README.md). Generate from a pristine tree so source line numbers identify the release. `check` regenerates in memory and compares bytes. Both accept `--inventory PATH` for an alternate snapshot. The extractor uses the Python standard library.

```sh
python3 scripts/usb-abi.py generate --kernel /path/to/linux-7.1.8
python3 scripts/usb-abi.py check --kernel /path/to/linux-7.1.8
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests/usb-inventory -v
USB_INVENTORY_TEST_KERNEL=/path/to/linux-7.1.8 PYTHONDONTWRITEBYTECODE=1 \
  python3 -m unittest discover -s tests/usb-inventory -v
```
