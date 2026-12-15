# Linux USB operation contracts

Use this reference to check what Linux expects of a caller without a kernel checkout. Start with the [author guide](../README.md) to select a supported Lean profile. Its constructors, proof obligations and limits determine what an author can express.

## Find a contract

Run from the repository root with Python 3.9 or later.

```sh
python3 scripts/usb-inventory.py query --profile commands --list
python3 scripts/usb-inventory.py query --profile commands usb_interrupt_msg
python3 scripts/usb-inventory.py query usb_submit_urb --kind function --contracts
python3 scripts/usb-inventory.py query usb_put_urb --contracts
python3 scripts/usb-inventory.py query usb_fill_int_urb --contracts
python3 scripts/usb-inventory.py query usb_set_interface --contracts
python3 scripts/usb-inventory.py query usb_driver.disconnect --contracts
```

For example, `usb_submit_urb` can race completion. Prepare the callback state first. A synchronous rejection requires local cleanup. An accepted request stays with USB until giveback and has a single completion for that submission, even if canceled. Check the corresponding [completion contract](../callbacks.md) and [drain rules](../linux-contracts.md#submit-and-complete-urbs) before releasing resources. A [packet channel](../channel.md) delegates this lifecycle to the binding.

`--contracts` joins each [inventory record](../inventory/README.md) with these fields.

| Field | How to read it |
| --- | --- |
| `operation_contract.id`, `names` | Stable group identifier and the exact operation names discussed together. Only the queried name is being matched. Read any qualifications for individual members. |
| `role` | What the operation does, including the service or registration it belongs to. |
| `context` | Execution and locking constraints, including sleep and allocation rules where applicable. A macro may inherit its caller's context. |
| `lifetime` | Object ownership, borrowing, references and teardown, or the validity of a computed value. |
| `returns` | Result conventions, failure behavior and any separate completion or output fields. |
| `capabilities`, `access` | Exact Lean capability matches and their statuses. These are independent of the Linux description. |
| `parameter_contracts` | Callback arguments with one-based positions, signatures, execution rules and Lean mappings. Look up the qualified name, such as `usb_fill_int_urb.complete_fn`, for an individual callback. |
| `operation_alias` | Target of a direct object-like macro alias. The snapshot resolves `usb_put_urb` to `usb_free_urb` and `usb_unblock_urb` to `usb_unpoison_urb`. |

The four explanatory fields live inside `operation_contract`. For callbacks the query instead supplies `callback_contract` keyed by `owner.slot`. Use the enclosing record's `path`, `line`, `signature`, `conditions` and, for exports, `definition_line` to identify the actual declaration or implementation. Identically spelled names in different C namespaces can be unrelated. The function `usb_string` and the gadget structure `usb_string` are one example.

A single symbol can serve several purposes. For example, `usb_set_interface` has a managed CDC use, while arbitrary alternate-setting changes remain unsupported. `--profile cdc-ethernet` implies `--contracts` and retains only matching symbols and Lean capabilities. Omit that filter to see the other uses. In `--list` output the last column gives the operation group or callback context. A source export, a documented helper, and a supported Lean operation each answer a separate question.

## Coverage and maintenance

The Linux 7.1.8 [snapshot](../inventory/linux-7.1.8.json) contains 2,854 records of kind `function`, `macro`, `variable`, `export` or `tracepoint-export`. These share 1,974 distinct names across 867 groups. Declarations, inline fallbacks, configuration variants and export sites can describe the same operation. The two direct aliases are additional constant records.

| Contract file | Groups | Names | Examples |
| --- | ---: | ---: | --- |
| [Host](host.json) | 163 | 457 | Matching, control and data transfers, URBs, anchors, PM, hub and HCD services |
| [Classes](classes.json) | 201 | 408 | HID, USB serial, usbnet, storage, audio and media helpers |
| [Gadget](gadget.json) | 208 | 465 | UDC, endpoint requests, composite functions, descriptors, UAPI and virtual transports |
| [Connector](connector.json) | 228 | 546 | Type-C, power delivery, PHY, role switching, USB4 and platform integration |
| [Related](related.json) | 67 | 98 | Companion platform, network, media and other cross-subsystem helpers |

The groups summarize the pinned source and its documented assumptions. Some names are local, configuration-dependent, declaration-only or trace events. The index does not establish linkage in a particular build, model every private driver helper or prove the kernel implements the descriptions. The [Lean catalog](../capabilities.json) states which parts of these interfaces have checked models and generators.

When changing the inventory, update the corresponding group and recheck all configuration variants, callers and lifetimes. Run `make check` for local consistency and `make usb-inventory-check KERNEL_SRC=/path/to/pristine/linux-7.1.8` for regeneration and the independent export scan. The join rejects duplicate, stale, missing, empty or wrongly versioned contracts. Human review is still necessary for their content.
