# Linux 7.1.8 USB declaration inventory

The [generated inventory](linux-7.1.8.json) contains 13,198 records, including declarations from 168 headers, 1,249 explicit symbol exports, and two tracepoint export sites. A driver author can look up declaration signatures, callback slots, matching-table fields, USB descriptors, protocol constants, and module symbol namespaces directly from the checked-in data.

## Look up an interface

Run these commands from the repository root with Python 3.9 or newer. Queries read the checked-in JSON and require no kernel checkout.

```bash
python3 scripts/usb-inventory.py query usb_submit_urb --contracts
python3 scripts/usb-inventory.py query --profile commands --list
python3 scripts/usb-inventory.py query --profile commands usb_interrupt_msg
python3 scripts/usb-inventory.py query --header 'drivers/usb/host/*' --kind callback --list
python3 scripts/usb-inventory.py query usb_driver.probe --contracts
python3 scripts/usb-inventory.py query urb.complete
python3 scripts/usb-inventory.py query usb_complete_t
python3 scripts/usb-inventory.py query usb_fill_int_urb.complete_fn --contracts
python3 scripts/usb-inventory.py query --owner usb_gadget_ops --kind callback --list
python3 scripts/usb-inventory.py query --area type-c-pd --kind function --kind export --list
python3 scripts/usb-inventory.py query 'USBDEVFS_*' --glob --header 'include/uapi/linux/*' --list
```

Use `--contracts` to look up [Lean capabilities](../capabilities.json), [operation contracts](../operations/README.md) and [callback contracts](../callbacks.md) in the same offline query. The additional `capabilities` array lists each operation, status, profile set, context and contract. `access` contains their distinct statuses or `["unmapped"]`. A managed use of a symbol can coexist with an unsupported general use. Only the listed operation is available. For callback fields and arguments, `callback_contract` also gives the role, locking, lifetime, results and source locations. If a typedef is involved, `callback_type_signature` contains its declaration. A function with callback arguments has `parameter_contracts` for those arguments, including on export records. For functions, callable macros, variables, exports and direct aliases, `operation_contract` supplies a group with the operation's role, context, lifetime and return conventions. Direct aliases also name their `operation_alias` target. Header records identify `header_scope` as `kernel`, `driver-local`, `uapi` or `device-tree`. With `--list` the extra columns show access statuses and an operation group or callback context.

`--profile ID` implies `--contracts` and narrows both the result set and the associated Lean capabilities to this profile. Use `scripts/usb-driver list` to find the IDs. The filter describes relevant interfaces, including helpers managed by the binding. It is independent of which calls a particular generated program uses. The test suite requires explicit mappings for every callback slot and every function, function-like macro and callback in `include/linux/usb.h`. It also checks the generated example files against their profile lookup for inventoried operations, constants, defined tags and callback table initializers. This lexical check targets the templates used here. It cannot discover indirect kernel calls or replace the real kernel build.

An exact name can match more than one entry. For example, `usb_submit_urb` returns its declaration and its GPL export. `usb_role_switch_get` also has an inline fallback under the alternate configuration. The optional `--glob` matches exact case and shell wildcards. Quote patterns to pass them through the shell. `--owner` selects members of one type, `--header` matches any indexed header path, and `--path` can also match export sources. JSON output is an array. `--list` displays paths, line numbers, kinds, and qualified names. The query exits with status 1 when the result is empty and status 2 on input errors.

## Records

The JSON root contains `schema_version`, `linux_version`, `source_archive`, `headers`, `export_roots`, `related_export_patterns`, `counts`, and `entries`. The `headers` array is the exact set of scanned header paths. Each entry is on its own JSON line inside the `entries` array, so ordinary text search and line-based diffs also work. The entries sort by path, source line, kind, and name.

Each entry has `kind`, `name`, `area`, `path`, and a one-based `line`. `area` is a subsystem label for filtering. `signature` gives the declaration, macro parameters, or unevaluated constant expression. `conditions`, when present, contains the preprocessor branch conditions around the source location, joined by logical AND. Common header guards are omitted. For a type or function, `form` identifies a forward declaration, anonymous definition, prototype, or inline definition when applicable.

| Kind | Record contents |
| --- | --- |
| `function`, `variable` | Header function signatures and declared objects. Inline functions retain signatures and configuration conditions. |
| `callback` | A function pointer field or argument qualified by `owner`. Arguments carry `form: parameter` and a one-based `parameter` position. Their line locates the start of the owning declaration or definition. A named header argument takes precedence, followed by the name at the same position in a source definition. A remaining unnamed argument uses `argN`. The optional `callback_type` identifies a typedef. |
| `struct`, `union`, `enum` | Aggregate tags and definitions. Query `--owner NAME` for contents. Unnamed aggregates have descriptive labels when needed. |
| `field`, `enumerator`, `typedef` | Aggregate members, enum members, and type aliases, with source arrays, bitfield widths, annotations, and explicit enum values where present. `generated_by` identifies a supported declaration or enumeration macro. |
| `constant`, `macro` | Object-like replacement expressions, callable macro parameter lists, and marker macro names. |
| `declaration` | Recognized declaration-macro invocations and declaration fragments that lack a separate named declarator. |
| `export` | An explicit export site. `export_macro`, `gpl_only`, and an optional `namespace` identify the export. `definition_line` locates the matching definition in the same file, and `headers` lists matching inventoried declarations when available. For the directory-wide literal namespace used by USB storage, `namespace_source` identifies the Kbuild location. |
| `tracepoint-export` | An explicit `EXPORT_TRACEPOINT_SYMBOL_GPL` site indexed by event name. These macros emit a configuration-dependent set of symbols. The event name itself is not an importable kernel function. |

`owner.name` resolves directly for named fields and callback slots. For example, `usb_ext_compat_desc.IDs.CompatibleID` describes the grouped member, and `usb_ext_compat_desc.CompatibleID` describes its promoted access path. A packed struct entry carries its source annotation and lists fields separately. A signature containing `{ ... }` identifies an aggregate declarator whose members are listed as separate entries.

## Coverage and extraction

The extractor scans `include/linux/usb*.h`, `include/linux/usb/`, `include/uapi/linux/usb*.h`, and `include/uapi/linux/usb/` recursively. The checked-in header list also covers ULPI, USB PHY and platform data, HID core, HID raw, USB HID, USB4, Thunderbolt, UVC and selected generic input, PHY, platform, power and media declarations, USB audio offload, RNDIS, DVB USB IDs, Xen USB, Comedi USB, card readers, and selected USB device-tree binding headers. Eleven selected driver-local headers add shared callback tables for USB ATM, storage, USB/IP, gadget functions, UCSI and HCD overrides. The native OHCI profile also uses the local controller state, register layout and accessors. The device-table entries are restricted to USB, HID, USB Type-C alternate modes, Thunderbolt service IDs and ULPI. The exact paths and selectors are defined in the [extractor](../../../scripts/usb-inventory.py).

The export scan includes C sources under `drivers/usb/`, `drivers/net/usb/`, `drivers/hid/usbhid/`, `drivers/media/usb/`, `drivers/thunderbolt/` and `sound/usb/`. It also includes selected USB-related sources and symbols in the HID, ACPI, Xen, media, platform, PHY, ASoC, Comedi and card-reader trees. The `drivers/usb/` subset includes 797 direct export sites plus two xHCI tracepoints. All 26 exports in `drivers/usb/storage/` inherit `USB_STORAGE` from its Makefile, including one compiled only for storage debugging. Each export describes linkage in the source. The active kernel configuration and module set determine which symbols a given build provides.

The extractor separates comments, preprocessor directives, declarations, and function bodies using lexical tokens and balanced delimiters. It collects both sides of conditional branches and normalizes whitespace while preserving literals. It omits routine and callable macro bodies, comments, and object initializers. Common declaration macros are captured as invocations or indexed members, and the USB storage X macro yields its generated flag names and values. General preprocessor or Kbuild evaluation, implicit enum values, computed ioctl numbers, target layout, unselected private driver headers, and configuration dependency evaluation are outside this extraction. Use the surrounding USB reference for operating contracts, including ownership, sleepability, completion, teardown, and user-facing management facilities.

## Regenerate and check

The snapshot was generated from the local `linux-7.1.8.tar.xz` archive with SHA-256 `ff01dcb449279d5b4cfccdb01fee639cf5ff1803f1749a77844dd33915422c49`. The hash identifies the local input. Upstream signature verification was outside this run. Use a freshly extracted copy so patches or QEMU fixtures in a working kernel tree do not affect declaration and export locations.

```bash
python3 scripts/usb-inventory.py generate --kernel /path/to/linux-7.1.8
python3 scripts/usb-inventory.py check --kernel /path/to/linux-7.1.8
make usb-inventory-check KERNEL_SRC=/path/to/linux-7.1.8
```

`generate` writes the pinned JSON path by default. `check` regenerates the inventory in memory, compares it byte-for-byte, and emits a diff when they differ. Both commands accept `--inventory PATH` to select an alternate output or comparison path. The extractor uses the Python standard library and checks the kernel Makefile version. Its JSON provenance records the archived input hash independently of the extracted-tree check.

The Make target also checks the [ABI snapshot](../abi/README.md) and runs the source-dependent tests. One independent test walks the pristine tree's C sources for explicit `EXPORT_SYMBOL` family sites whose file name contains `usb` or whose exported name matches `usb|[eoux]hci|typec|ulpi|thunderbolt|dwc[23]|tcpm|tcpci|ucsi` case-insensitively. All matching sites must appear in the snapshot. A separate scan checks the family names in public header filenames, lowercase function-like names and macro declarations across `include/`, excluding unrelated spellings such as FireWire OHCI-1394, `typecheck` and TCP MSS. This supplements the directory and symbol selectors. Indirect exports or unrelated names outside those selectors can still escape detection.

Run the parser and query tests without a kernel checkout. Set `USB_INVENTORY_TEST_KERNEL` to an extracted tree to also test full regeneration and drift detection.

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests/usb-inventory -v
USB_INVENTORY_TEST_KERNEL=/path/to/linux-7.1.8 PYTHONDONTWRITEBYTECODE=1 \
  python3 -m unittest discover -s tests/usb-inventory -v
```
