# USB HID report fixups and input mapping

## Choose the HID binding

On Linux 7.1.8, `usbhid` is the `struct usb_driver` that matches USB HID interfaces. It creates a child `hid_device`, installs its `hid_ll_driver`, reads the report descriptor and registers the child on the HID bus. `usbhid` owns the USB endpoints, URBs, report requests, polling and transport recovery. A device-specific `struct hid_driver` binds to that child and supplies descriptor or input policy. HID core owns report parsing and dispatch. HID Input configures the Linux input devices and delivers events. See `drivers/hid/usbhid/hid-core.c:1342`, `:1363`, `:1676` and `drivers/hid/hid-core.c:2987`, `:3134`.

Use the HID driver boundary when the device speaks HID report descriptors and needs a fixup or a different input mapping. The [fixed interrupt input profile](input.md) takes ownership of the USB interface and decodes a specified packet layout. The [callback map](callbacks.md) covers the two HID driver tables and the transport-provided force-feedback and hiddev hooks.

## Repair the report descriptor

```c
const __u8 *(*report_fixup)(struct hid_device *hdev, __u8 *buf,
                           unsigned int *size);
```

The transport reads the original descriptor during `hid_add_device()`. HID core can scan it to determine a device group and apply HID BPF descriptor fixups before the device-specific driver probes. The driver's `hid_parse()` calls `hid_open_report()`, which copies the selected descriptor into a writable buffer, calls `report_fixup()`, then copies the returned bytes before parsing collections. Driver fixup therefore changes the descriptor used for parsing after matching has already occurred. See `drivers/hid/hid-core.c:1344`, `:2774`, `:2788` and `:2987`.

Return the input buffer, a valid slice of it, or valid replacement storage. Set `*size` to the readable descriptor length if it changes. Core frees the temporary input and owns its copy of the result. Replacement allocation remains the driver's responsibility. Keep the returned bytes valid for at least the lifetime of the temporary input. To leave an unrecognized descriptor alone, return `buf` with its original size. The hook has no error-pointer convention. A guarded in-place patch can check the size and expected bytes before writing each offset. See `include/linux/hid.h:872`, `drivers/hid/hid-core.c:1358` and `drivers/hid/hid-cherry.c:25`.

## Map one usage to Linux Input

```c
int (*input_mapping)(struct hid_device *hdev, struct hid_input *hidinput,
                     struct hid_field *field, struct hid_usage *usage,
                     unsigned long **bit, int *max);
int (*input_mapped)(struct hid_device *hdev, struct hid_input *hidinput,
                    struct hid_field *field, struct hid_usage *usage,
                    unsigned long **bit, int *max);
```

These are setup callbacks, called for eligible usages while HID Input builds an input device. HID Input skips constant fields, fields with zero report count and output usages outside the supported LED and haptic pages before invoking `input_mapping`. A separate `feature_mapping` hook visits feature usages. `hid_map_usage()` sets `usage->type` and `usage->code`, takes the matching capability bitmap from `hidinput->input`, and writes the bitmap and maximum code through `bit` and `max`. The out-parameter addresses are valid only for the current call. See `include/linux/hid.h:910`, `:1129` and `drivers/hid/hid-input.c:709`, `:2028`.

| Hook | Result | What HID Input does |
| --- | --- | --- |
| `input_mapping` | Negative | Ignore the usage and clear its input type and code. |
| `input_mapping` | Zero | Run generic usage mapping. |
| `input_mapping` | Positive | Use the hook's mapping. Continue at the common mapped step, which requires a valid bitmap. |
| `input_mapped` | Negative | Stop the remaining generic setup for the usage. Any type, code or capabilities already set remain in place. |
| `input_mapped` | Zero or positive | Continue with generic capability handling, including duplicate-code checks and applicable axis setup. |

An absent hook has the same effect as zero. `input_mapped` is reached after either custom or generic mapping yields a bitmap. It runs before HID Input reserves the event code in that bitmap. `hid_map_usage_clear()` clears an existing capability bit so it affects duplicate handling. Use it only when the duplicate policy calls for that behavior. See `include/linux/hid.h:1174` and `drivers/hid/hid-input.c:757`, `:1410`, `:1442`, `:1506`.

## Readiness and teardown

1. HID core installs the bound driver and opens its devres group before probe. A custom probe prepares private state before invoking `hid_parse()` and then `hid_hw_start()`, since both can call the driver's hooks. The core's default probe performs those two operations and uses `HID_CONNECT_DEFAULT`.
2. `hid_hw_start()` starts the transport before connecting listeners. `input_configured` runs for each candidate input after mapping and before its registration. A nonzero result unwinds HID Input registration. HID can still bind if another listener such as hidraw connects. Check the actual input device and advertised capabilities when validating an input profile.
3. Probe and remove begin with `driver_input_lock` held. Normal report dispatch tries this semaphore and returns `-EBUSY` when the acquisition would block. Only the probe or remove thread can explicitly enable early dispatch with `hid_device_io_start()`. USB interrupt and control completions can invoke `raw_event`, `event` and `report` in non-sleeping context. The first hardware open and last hardware close are serialized separately under `ll_open_lock`. The first-open notification also runs after a failed transport open.
4. The core's default remove calls `hid_hw_stop()`, which disconnects listeners and stops the transport. A custom remove must stop any I/O that it started and drain its own work before releasing state. Reports, fields and usages belong to the parsed HID device and are freed when the binding closes. USB can restart I/O before calling HID resume hooks, so those hooks need synchronization for any state shared with report dispatch.

See `include/linux/hid.h:1077`, `drivers/hid/hid-core.c:2116`, `:2400`, `:2424`, `:2466`, `:2788`, `:2874`, `drivers/hid/hid-input.c:2386` and `drivers/hid/usbhid/hid-core.c:1585`.

## Scope for a reusable remapping profile

A small profile could match known USB VID/PID pairs and describe guarded, in-place descriptor repairs plus a table of input usage rules. A useful starting domain is stateless remapping of simple button or consumer-key inputs to valid Linux `EV_KEY` codes. Select rules by full HID usage and, when a device repeats a usage, by parsed report type, report ID or application. Let unmatched usages follow generic mapping. Keep report layout, values and press/release semantics in the native parser. A mapping result depends on the rest of that input device's capability bitmap, so validate collisions with neighboring custom and generic mappings. See `drivers/hid/hid-cherry.c:25`, `:38` and `drivers/hid/hid-input.c:1442`, `:1718`.

A HID VID/PID match can cover multiple HID interfaces on the same USB peripheral. Establish which interfaces the table may bind. Check whether binding the remapper would replace device-specific quirks, native input grouping or reset behavior. In 7.1.8, `hid-generic` can treat a match in another driver's ID table as sufficient reason to yield. An overbroad ID table can therefore suppress the fallback even when the remapper's `match` or `probe` declines the device. See `include/linux/hid.h:814`, `drivers/hid/hid-core.c:2754` and `drivers/hid/hid-generic.c:26`, `:59`, `:73`.

Descriptor patches need guarded bounds and a known report-layout contract. A static mapping table chooses Linux input capabilities and codes. Stateful key translation, runtime report rewriting, vendor feature exchanges and multitouch sequencing need separate callback logic with its own concurrency and I/O contracts. Verification of table lookup and descriptor editing covers those transformations. End-to-end input behavior also depends on the native parser, HID driver selection and the registered input capabilities.
