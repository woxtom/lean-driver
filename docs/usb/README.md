# Write a USB driver in Lean

Start with the device protocol and the intended Linux behavior. Run the commands here from the repository root. Python 3.9 or later suffices for `list`, `plan`, `describe` and offline lookups. The `context` and `build` steps require Lean 4.19.0 with Lake on `PATH` or `LAKE` set to that executable. Linux headers are needed when compiling the generated C. The target ABI is Linux 7.1.8.

## Decide whether the device fits

1. Identify the role. A host talking to a peripheral normally binds one interface. A host controller talks to the bus. A gadget presents functions to another host. See [roles](roles.md) for the boundaries.
2. Specify what a user of the driver should observe. Identify the Linux sink, matching identity and active alternate setting, each endpoint and direction, packet limits, control requests, initialization, errors and reset policy. Specify at least one successful trace and how malformed input is handled. Resolve missing protocol details with the device owner.
3. Run the planner with **all** required capabilities. Read the selected profile's limits and assumptions. A match only checks the requested capability set. The Lean types and proofs check the concrete device. When the planner fails or a required operation falls outside the contract, report the missing operation, context, lifetime and example trace as a framework extension. Do not replace it with inline C or erase an obligation.

```sh
scripts/usb-driver list
scripts/usb-driver plan match-interface interrupt-in input-events
scripts/usb-driver plan interrupt-out interrupt-in checked-response
scripts/usb-driver plan packet-channel bulk-queue packet-node
scripts/usb-driver plan hid-keys hid-transport
scripts/usb-driver plan ecm ethernet-frames cdc-data-interface
scripts/usb-driver plan bulk-out bulk-in checked-response sysfs-read --json
scripts/usb-driver list --symbol usb_kill_urb
scripts/usb-driver plan isochronous audio-video   # exits 1
```

| Profile ID and Lean tag | Device model and author obligation | Supported result |
| --- | --- | --- |
| `interrupt-input` · `.interruptInput` | `InputDevice`. Prove that bounded fields produce the expected frame for every report prefix. | One interrupt IN endpoint, fixed setup, bit keys, signed relative bytes and bounded 16-bit absolute axes. See [input](input.md). |
| `commands` · `.commands` | `Commands.Device`. Prove the exact submission sequence, consistent endpoint types and that satisfiable byte checks accept precisely the valid responses. | Mix control, bulk and interrupt transfers. Up to four fixed OUT requests followed by one exact IN response, read via a binary sysfs attribute. See [commands](commands.md). |
| `packet-channel` · `.channel` | `Channel.Device`. Prove IN prefix removal and OUT header insertion for one packet. | A numbered character device with a shared queue of 1–16 bulk requests, timeout, cancellation and drain. See [packet channel](channel.md). |
| `serial` · `.serial` | `Serial.Device`. Prove the payload after skipping a prefix on each bounded packet. | A fixed pair of bulk endpoints with raw writes and Linux USB serial TTY handling. See [serial](serial.md). |
| `hid-keys` · `.hidKeys` | `HidKeys.Device`. Prove a one-to-one usage table implements the initial policy for all usages. | Native USB HID report parsing for an exact single-interface device, with selected non-relative keys and buttons. See [HID keys](hid-keys.md). |
| `cdc-ethernet` · `.ecm` | `Ecm.Device`. Prove the RX and TX length and EtherType predicate. | A two-interface CDC function with a fixed active data setting, one bulk pair and a Linux network interface. See [CDC Ethernet](ecm.md). |
| `pci-ohci` · `.ohci` | `Hardware.OHCI.PciDevice`. Reuse `standardOhci` on the standard port bank or prove your own `OhciDriver`. | Two certified root-port callbacks with the native OHCI engine. See [OHCI](ohci.md). |

The [machine-readable catalog](capabilities.json) lists model and program types, operations, execution contexts, required configuration, theorem names and trust assumptions. Each capability is `author` (specify it in Lean), `managed` (the selected profile supplies it), `model` (a formal model exists without a complete binding) or `missing`. Each program has exactly one profile. Combining two program types requires a shared lifecycle and a new composition contract. A Linux name in the catalog is a reference to the related operation. It does not grant access to an arbitrary kernel call.

## Turn a protocol into a model

Skip this step if the owner has already supplied `UsbDevice.lean`. Given a profile ID from `plan`, hand the model author the protocol and the output of `describe`.

```sh
scripts/usb-driver describe commands --json
scripts/usb-driver describe packet-channel
```

The offline description contains the profile guide, capabilities, kernel configuration, checked declarations, assumptions and a working `example_model`. The example is a syntax reference. Use the actual device identity, endpoint descriptors, expected requests, timeouts and acceptance rules from the supplied protocol. Leave unspecified fields open for review. If a required behavior cannot be stated, record the gap and stop before generating a driver.

Review the resulting `UsbDevice.lean` independently. Check at least one successful trace and a negative example. For an echo protocol with two leading status bytes, the response predicate may need to accept *every* status pair while rejecting a single wrong echo byte. Checking only one example reply could silently narrow the device contract.

To reproduce the two-author exercise, give the first author just the [loopback fixture protocol](../../examples/usb/bulk-loopback/PROTOCOL.md) and the output of `scripts/usb-driver describe commands --json`. Have them write `UsbDevice.lean` in a new directory. After review, give the second author the `context` output for that directory. The [reference package](../../examples/usb/bulk-loopback) and QEMU's bulk exchange serve as independent checks once both files are ready. Exact C equality is a useful regression check for the same command sequence and byte-test order. Other proved check orders can produce different C.

## Hand a reviewed model to a driver author

With only the owner's `UsbDevice.lean` in a directory, the following commands audit the model and prepare the instructions for its selected profile. Both forms include the exact model source, author guide, compiled Lean signatures in `lean_api`, operation contracts, configuration, theorem names, assumptions and build invocation.

```sh
scripts/usb-driver context examples/usb/tablet
scripts/usb-driver context examples/usb/interrupt-command --json
```

The JSON field `model_source` holds the supplied device file. The driver author can work from this brief alone for a self-contained model that imports the public API. The `linux_lookup` field gives an optional offline command to inspect Linux operations related to that profile. Append a symbol or `--list` to limit the output.

A successful `context` checks the model's type and axiom dependencies. A well-typed model can still specify an impossible trace or a predicate outside the selected program language. The `build` step requires the concrete program and its evidence. Report a mismatch to the model owner and keep the reviewed specification intact.

The author needs to create only `UsbDriver.lean`. Keep the device SHA-256 from the handoff and use the supplied `--device-sha256` argument when building. It pins the original model bytes, including comments and whitespace. The build checks this before running Lean. Review the driver tests and manifest against the required protocol. The hash identifies the file, without authenticating its source or covering imported dependencies.

## Package layout and build

Start a directory with two Lean files. The device owner supplies **UsbDevice.lean**. The driver author supplies **UsbDriver.lean**. Keep the model independent of the implementation. In particular, avoid defining expected behavior by running the decoder being proved.

| File | Required declarations |
| --- | --- |
| `UsbDevice.lean` | `import Driver.Agent.Usb`, then `open Driver Driver.Usb`. Define the model, then a top-level `def usbDevice : DeviceSpec := ⟨⟨"lean-example", by decide⟩, .interruptInput, model⟩` with the appropriate profile. |
| `UsbDriver.lean` | `import UsbDevice`, then `open Driver Driver.Usb`. Define a public, top-level `def usbDriver : VerifiedDriver usbDevice` with the fields and evidence described by its profile. Extra definitions and tests can stay in the same file. |

For numeric subtypes such as `skip` use `⟨value, by decide⟩`. Use `idx i` for a `Fin n`, `byte v` for a `UInt8` and `word v` for a `UInt16`. They require a proof that the number fits, automatically discharged for valid literals. Lean's bare fixed-width and Fin numeral notation can wrap. Choose a unique driver name starting with a lowercase ASCII letter and containing at most 48 lowercase ASCII letters, digits, underscores and hyphens in total. The name is also a Kbuild basename. Linux may normalize hyphens to underscores for module lookup.

```sh
scripts/usb-driver build examples/usb/tablet
scripts/usb-driver build examples/usb/packet-channel
scripts/usb-driver build examples/usb/serial
scripts/usb-driver build examples/usb/hid-keys
scripts/usb-driver build examples/usb/ecm
scripts/usb-driver build examples/usb/mixed-command
scripts/usb-driver build examples/usb/volume-buttons
scripts/usb-driver build examples/usb/descriptor
scripts/usb-driver build examples/usb/bulk-loopback
scripts/usb-driver build examples/usb/interrupt-command
scripts/usb-driver build examples/usb/ohci
```

The builder compiles the model and driver into a fresh temporary directory, checks the exact generator input with the Lean axiom audit, and writes `<name>.c`, `Kbuild` and `manifest.json` to `build/usb/<name>/`. Use `--out DIRECTORY` to choose a dedicated output directory. No change to a registry, emitter, Makefile or C source is needed. Check the exit status. A failed check does not publish new files and earlier successful files may still exist. The manifest records source and C SHA-256 values, profile, kernel options, proof names and trust assumptions. Use the kernel's normal Kbuild workflow on a configured tree. For example, compile one object with the already prepared ARM64 build directory in `KERNEL_OUT`.

```sh
make -C "$KERNEL_OUT" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  M="$PWD/build/usb/lean-volume-buttons" lean-volume-buttons.o
```

A matching kernel built with module support and the required symbols can use the `modules` target in place of `lean-volume-buttons.o`. The QEMU test links all eleven example packages this way. The guest loads the native USB HID transport, generated HID policy and generated bulk packet channel as modules. Other runtime fixtures use selected built-in drivers. A module that competes with a built-in driver may never see the device. Test in a kernel with the intended binding and matching implementation first. See [the example packages](../../examples/usb) for complete inputs. The [public API](../../Driver/Agent/Usb.lean) is the only project import needed by the model.

## What the evidence means

- The Lean kernel checks the supplied proof terms. The generator requires a program for the chosen model. The audit follows the model, program and generated definition through proof fields. Its allowed axioms are `propext`, `Quot.sound` and `Classical.choice`. The repository tests also audit project theorems. Do not use `sorry`, `native_decide` or new axioms.
- The guarantees are profile-specific. A successful check proves the stated properties in the model. It does not prove the protocol was transcribed correctly, that the predicate is meaningful, that hardware eventually replies, or that Linux will deliver every event to a particular reader.
- Treat the build as execution of trusted Lean source. Macros, elaborators and compiler implementations are outside this proof audit. The audit is no sandbox. Device descriptions, Linux contracts, C printing, generated templates, compilation, kernel behavior and real hardware remain part of the trusted computing base (TCB).
- Keep failure and concurrency tests close to the actual device. Include short, oversized and malformed messages, stalls or errors, failed submissions, disconnect during use, rebind and recovery where supported. The repository's `make check` covers proof audit, generated-file consistency, negative packages, compilation of the profile guides and public signatures, and host differential tests. `make qemu` adds kernel builds and live fixture tests.

## Reference without a kernel tree

Read [HID contracts](hid.md) for the distinction between USB transport and report callbacks. Read [Linux interface contracts](linux-contracts.md) for ownership, sleepability, locking, error returns, PM, reset and composite devices. Use the [userspace ABI index](abi/README.md) to locate documented sysfs, configfs and device-node interfaces. Consult [the inventory](inventory/README.md) for exact declarations, configuration variants and export metadata. It is a source inventory of selected USB headers and export roots. It includes kernel-internal interfaces, UAPI declarations and alternatives that can never be enabled together. The [operation contracts](operations/README.md) explain roles, call context, ownership and return conventions for each inventoried operation. The [callback matrix](callbacks.md) records execution context, locking, lifetime, results and Linux source locations for every callback field and argument in that inventory. Add `--contracts` to join the matching Lean capabilities by exact name, including the owner of a callback. Multiple statuses can apply to distinct operations using the same symbol. Check the operation and its profiles before planning. An `unmapped` entry gives no permission to emit a call.

```sh
python3 scripts/usb-abi.py query authorized --list
python3 scripts/usb-inventory.py query --profile commands --list
python3 scripts/usb-inventory.py query usb_interrupt_msg --profile commands
python3 scripts/usb-inventory.py query usb_submit_urb --contracts
python3 scripts/usb-inventory.py query usb_driver.probe --contracts
python3 scripts/usb-inventory.py query urb.complete --contracts
python3 scripts/usb-inventory.py query usb_fill_int_urb.complete_fn --contracts
python3 scripts/usb-inventory.py query --owner usb_gadget_ops --kind callback --list
```
