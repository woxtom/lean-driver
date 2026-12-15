import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from collections import Counter


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "usb-inventory.py"
MODULE = runpy.run_path(str(SCRIPT))
INVENTORY = ROOT / "docs" / "usb" / "inventory" / "linux-7.1.8.json"
KERNEL = os.environ.get("USB_INVENTORY_TEST_KERNEL")


def parse_header(text, path="include/linux/usb/example.h"):
    source = MODULE["Source"](path, text, include_macros=True)
    source.parse_declarations()
    return source.entries


def query(*arguments):
    return subprocess.run([sys.executable, str(SCRIPT), "query", *arguments], text=True,
                          capture_output=True, check=False)


class ContractQueryTests(unittest.TestCase):
    def test_every_operation_has_a_unique_reviewed_contract(self):
        data = json.loads(INVENTORY.read_text())
        MODULE["with_contracts"](data, data["entries"])
        operations, aliases = {}, {}
        for entry in data["entries"]:
            name = MODULE["qualified"](entry)
            if "operation_alias" in entry:
                aliases[name] = entry["operation_alias"]
            elif entry["kind"] in {"function", "macro", "export", "tracepoint-export", "variable"}:
                contract = entry["operation_contract"]
                self.assertIn(name, contract["names"])
                self.assertEqual(operations.setdefault(name, contract), contract, name)
                for key in ("role", "context", "lifetime", "returns"):
                    self.assertTrue(contract[key].strip(), (name, key))
            else:
                self.assertNotIn("operation_contract", entry, name)
        self.assertEqual(aliases, {"usb_put_urb": "usb_free_urb", "usb_unblock_urb": "usb_unpoison_urb"})
        self.assertEqual(operations["usb_submit_urb"]["id"], "host-submit")
        self.assertIn("usb_serial_tty_driver", operations)
        self.assertIn("xhci_dbg_quirks", operations)
        self.assertIn("ucsi_create", operations)

    def test_alias_and_c_tag_collision(self):
        resolved, = json.loads(query("usb_put_urb", "--contracts").stdout)
        target = json.loads(query("usb_free_urb", "--contracts").stdout)[0]
        self.assertEqual(resolved["operation_contract"], target["operation_contract"])
        self.assertEqual(resolved["capabilities"], target["capabilities"])
        self.assertEqual(resolved["header_scope"], "kernel")
        for row in json.loads(query("usb_string", "--contracts").stdout):
            if row["kind"] in {"struct", "field"}:
                self.assertEqual(row["access"], ["unmapped"])
                self.assertNotIn("operation_contract", row)
            else:
                self.assertIn("host-strings", row["operation_contract"]["id"])
        self.assertIn("host-submit", query("usb_submit_urb", "--contracts", "--list").stdout)
        plain = json.loads(query("usb_submit_urb").stdout)
        self.assertTrue(all("operation_contract" not in e for e in plain))

    def test_function_argument_contracts(self):
        entries = json.loads(query("--kind", "callback", "--contracts").stdout)
        parameters = {MODULE["qualified"](row): row for row in entries if row.get("form") == "parameter"}
        self.assertEqual(len(parameters), 20)
        completion = parameters["usb_fill_int_urb.complete_fn"]
        self.assertEqual(completion["parameter"], 6)
        self.assertEqual(completion["callback_type"], "usb_complete_t")
        self.assertIn("(*usb_complete_t)(struct urb *)", completion["callback_type_signature"])
        self.assertEqual(completion["callback_contract"]["context"], "atomic")
        self.assertEqual(completion["access"], ["managed"])
        self.assertEqual(parameters["usb_add_config.bind"]["parameter"], 3)
        self.assertEqual(parameters["usb_add_config.bind"]["path"], "drivers/usb/gadget/composite.c")
        self.assertEqual(parameters["usb_for_each_dev.fn"]["access"], ["missing"])
        for function in ("usb_fill_int_urb", "usb_add_config", "usb_for_each_dev"):
            rows = json.loads(query(function, "--contracts").stdout)
            self.assertTrue(rows)
            for row in rows:
                arg, = row["parameter_contracts"]
                direct = parameters[arg["name"]]
                for key in ("callback_contract", "signature", "parameter", "capabilities"):
                    self.assertEqual(arg[key], direct[key])

    def test_header_scope_and_nested_slot(self):
        for name, header, scope in [("usbip_device.eh_ops.reset", "drivers/usb/usbip/*", "driver-local"),
                                    ("ucsi_operations.sync_control", "drivers/usb/typec/*", "driver-local"),
                                    ("USBDEVFS_CONNINFO_EX", "include/uapi/*", "uapi")]:
            result = query(name, "--contracts", "--header", header)
            self.assertEqual(result.returncode, 0, (name, result.stderr))
            row, = json.loads(result.stdout)
            self.assertEqual(row["header_scope"], scope)
            if scope == "driver-local":
                self.assertEqual(row["access"], ["missing"])
                self.assertIn("callback_contract", row)

    def test_reject_duplicate_stale_or_incomplete_operations(self):
        load = MODULE["operation_contracts"]
        item = {"kind": "function", "name": "usb_test"}
        fields = dict(role="Example.", context="May sleep.", lifetime="Borrowed.", returns="Void.")
        group = dict(fields, names=["usb_test"], id="sample-operation")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, "sample.json")
            for groups in [[group, dict(group, id="sample-again")], [], [dict(group, context=" ")],
                           [dict(group, names=["usb_wrong"])], [group, group]]:
                path.write_text(json.dumps(dict(schema_version=1, linux_version="7.1.8", groups=groups)))
                with self.assertRaises(ValueError):
                    load(path.parent, [item])
            path.write_text(json.dumps(dict(schema_version=1, linux_version="7.1.7", groups=[group])))
            with self.assertRaises(ValueError):
                load(path.parent, [item])

    def test_owner_context_and_list_output(self):
        response = query("--contracts", "usb_driver.probe")
        self.assertEqual(response.returncode, 0, response.stderr)
        row, = json.loads(response.stdout)
        self.assertEqual(row["access"], ["managed"])
        self.assertEqual(row["callback_contract"]["context"], "sleepable")
        self.assertIn("commands", row["capabilities"][0]["profiles"])
        self.assertIn("interface-lifetime=managed", query("usb_driver.probe", "--contracts", "--list").stdout)
        self.assertNotIn("callback_contract", json.loads(query("usb_driver.probe").stdout)[0])

    def test_unmapped_symbol_and_multiple_contracts(self):
        direction, = json.loads(query("USB_DIR_IN", "--profile", "commands").stdout)
        self.assertEqual(direction["access"], ["author"])
        entry, = json.loads(query("USB_REQ_GET_ENCRYPTION", "--contracts").stdout)
        self.assertEqual(entry["access"], ["unmapped"])
        self.assertEqual(entry["capabilities"], [])
        for entry in json.loads(query("usb_set_interface", "--contracts").stdout):
            self.assertEqual(entry["access"], ["managed", "missing"])
            self.assertNotIn("callback_contract", entry)

    def test_profile_query_limits_capabilities_and_uses_exact_owners(self):
        rows = json.loads(query("--profile", "commands").stdout)
        names = {MODULE["qualified"](row) for row in rows}
        self.assertIn("usb_interrupt_msg", names)
        self.assertIn("usb_driver.disconnect", names)
        self.assertNotIn("usb_device_driver.disconnect", names)
        self.assertNotIn("usb_submit_urb", names)
        self.assertTrue(all("commands" in c["profiles"] for row in rows for c in row["capabilities"]))
        self.assertIn("interrupt-out=author", query("--profile", "commands", "--list").stdout)
        self.assertEqual(query("usb_submit_urb", "--profile", "commands").returncode, 1)
        self.assertEqual(query("--profile", "nonexistent").returncode, 2)
        for row in json.loads(query("usb_set_interface", "--profile", "cdc-ethernet", "--contracts").stdout):
            self.assertEqual(row["access"], ["managed"])

    def test_reject_different_kernel_or_callback_set(self):
        for version in ["0.0.0", "7.1.8"]:
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "other.json"
                path.write_text(json.dumps({"schema_version": 1, "linux_version": version, "entries": []}))
                self.assertEqual(query("--contracts", "--inventory", path).returncode, 2)


class DeclarationTests(unittest.TestCase):
    def test_parameter_names_and_exported_function_pointer_variables(self):
        entries = parse_header('''
typedef void (*example_cb)(unsigned, int);
int usb_start(int flags, example_cb done, int (*)(int, void *));
int usb_start(int flags, example_cb done, int (*)(int, void *));
int usb_no_name(void (*)(int));
void usb_pointer(example_cb *out);
''')
        entries += [
            dict(kind="export", name="usb_start", area="core", path="source.c", line=14,
                 definition_line=6, signature="int usb_start(int n, example_cb cb, int (*init)(int, void *))"),
            dict(kind="export", name="usb_hook", area="core", path="source.c", line=15,
                 signature="void (*usb_hook)(struct urb *urb)"),
        ]
        params = MODULE["callback_parameters"](entries)
        self.assertEqual({(r["owner"], r["name"], r["parameter"]) for r in params},
                         {("usb_start", "done", 2), ("usb_start", "init", 3), ("usb_no_name", "arg1", 1)})
        self.assertEqual(next(r["line"] for r in params if r["name"] == "init"), 6)

    def test_configuration_variants_and_inline_body(self):
        entries = parse_header('''/* #define USB_GHOST 1 */
#ifndef EXAMPLE_H
#define EXAMPLE_H
#if IS_ENABLED(CONFIG_USB_TEST)
int usb_test(struct usb_device *device, int (*report)(int));
#elif defined(CONFIG_USB_OTHER)
int usb_test(struct usb_device *device, int (*report)(int));
#else
static inline int usb_test(struct usb_device *device, int (*report)(int))
{
    int a_local_only = 47;
    const char *message = "/* left alone */";
    return report(a_local_only);
}
#endif
#endif
''')
        self.assertEqual([entry["name"] for entry in entries], ["usb_test"] * 3)
        self.assertEqual([entry["line"] for entry in entries], [5, 7, 9])
        self.assertEqual([entry["conditions"] for entry in entries], [
            ["IS_ENABLED(CONFIG_USB_TEST)"],
            ["!(IS_ENABLED(CONFIG_USB_TEST)) && (defined(CONFIG_USB_OTHER))"],
            ["!(IS_ENABLED(CONFIG_USB_TEST)) && !(defined(CONFIG_USB_OTHER))"],
        ])
        self.assertEqual([entry["form"] for entry in entries], ["prototype", "prototype", "inline-definition"])
        self.assertNotIn("a_local_only", json.dumps(entries))
        self.assertNotIn("EXAMPLE_H", json.dumps(entries))

    def test_aggregate_members_and_callback_typedef(self):
        entries = parse_header('''typedef void (*usb_cb_t)(struct urb *);
struct usb_debug {
    int (*probe)(void *data);
    union {
        struct { int first, second; };
        int by_array[2];
    } layout;
    unsigned enabled:1;
    DECLARE_BITMAP(flags, 128);
    usb_cb_t complete;
} __attribute__((packed));
enum status { READY = 1, ERROR = 1 << 4 };
''')
        by_name = {(entry.get("owner"), entry["name"], entry["kind"]): entry for entry in entries}
        self.assertEqual(by_name[(None, "usb_cb_t", "typedef")]["form"], "function-pointer")
        self.assertEqual(by_name[("usb_debug", "probe", "callback")]["signature"], "int (*probe)(void *data)")
        self.assertEqual(by_name[("usb_debug.layout", "by_array", "field")]["signature"], "int by_array[2]")
        self.assertIn(("usb_debug.layout", "first", "field"), by_name)
        self.assertIn(("usb_debug.layout", "second", "field"), by_name)
        self.assertEqual(by_name[(None, "usb_debug", "struct")]["signature"], "struct usb_debug __attribute__((packed))")
        self.assertEqual(by_name[("usb_debug", "enabled", "field")]["signature"], "unsigned enabled:1")
        self.assertEqual(by_name[("usb_debug", "flags", "field")]["signature"], "DECLARE_BITMAP(flags, 128)")
        self.assertEqual(by_name[("status", "ERROR", "enumerator")]["signature"], "ERROR = 1 << 4")
        self.assertNotIn((None, "probe", "function"), by_name)

    def test_macro_forms_and_literal_content(self):
        entries = parse_header('''#define USB_NAME "example  // device"
#define USB_MASK (1 << 6) \\
    | (1 << 2)
#define USB_CUSTOM_EP(_type, _dir) ({ do_not_copy_me(); })
#define USB_MARKER
#define USB_USE(x) unusual_helper(x)
''')
        indexed = {entry["name"]: entry for entry in entries}
        self.assertEqual(indexed["USB_NAME"]["signature"], 'USB_NAME = "example  // device"')
        self.assertEqual(indexed["USB_MASK"]["signature"], "USB_MASK = (1 << 6) | (1 << 2)")
        self.assertEqual(indexed["USB_CUSTOM_EP"]["signature"], "USB_CUSTOM_EP(_type, _dir)")
        self.assertEqual(indexed["USB_MARKER"]["kind"], "macro")
        self.assertNotIn("unusual_helper", json.dumps(entries))
        self.assertNotIn("do_not_copy_me", json.dumps(entries))

    def test_export_provenance_and_nonexported_code(self):
        source = MODULE["Source"]("drivers/usb/core/example.c", '''
/* EXPORT_SYMBOL_GPL(comment_only); */
static int usb_unexported(void) { return -ENOSYS; }
#ifdef CONFIG_USB_TEST
int usb_exported(void (*callback)(void)) { return 0; }
EXPORT_SYMBOL_NS_GPL(
    usb_exported, "EXAMPLE");
#endif
DEFINE_MUTEX(exported_lock);
EXPORT_SYMBOL(exported_lock);
''')
        uses = list(MODULE["EXPORT"].finditer(source.code))
        entries = MODULE["exported_entries"](source, uses, {})
        self.assertEqual([entry["name"] for entry in entries], ["usb_exported", "exported_lock"])
        function, lock = entries
        self.assertEqual(function["signature"], "int usb_exported(void (*callback)(void))")
        self.assertEqual(function["conditions"], ["defined(CONFIG_USB_TEST)"])
        self.assertEqual(function["definition_line"], 5)
        self.assertEqual(function["namespace"], "EXAMPLE")
        self.assertTrue(function["gpl_only"])
        self.assertEqual(lock["signature"], "DEFINE_MUTEX(exported_lock)")
        self.assertFalse(lock["gpl_only"])


class InventoryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inventory = json.loads(INVENTORY.read_text(encoding="utf-8"))
        cls.index = {}
        for entry in cls.inventory["entries"]:
            cls.index.setdefault(entry["name"], []).append(entry)

    def test_default_symbol_namespaces_and_definition_locations(self):
        storage = [e for e in self.inventory["entries"] if e["kind"] == "export"
                   and e["path"].startswith("drivers/usb/storage/")]
        self.assertEqual(len(storage), 26)
        for e in storage:
            self.assertEqual("USB_STORAGE", e["namespace"])
            self.assertEqual({"path": "drivers/usb/storage/Makefile", "line": 11}, e["namespace_source"])
        for name, line in (("usb_bus_idr", 81), ("ehci_cf_port_reset_rwsem", 135)):
            symbol, = [e for e in self.index[name] if e["kind"] == "export"]
            self.assertEqual(line, symbol["definition_line"])
        self.assertTrue(all("definition_line" in e and "signature" in e
                            for e in self.inventory["entries"] if e["kind"] == "export"))
        self.assertNotIn("osc_sb_native_hp_control", self.index)

    @unittest.skipUnless(KERNEL, "set USB_INVENTORY_TEST_KERNEL to scan kernel include files")
    def test_named_usb_interfaces_across_include(self):
        # Check names independently of the inventory's chosen header globs.
        # Exclude FireWire OHCI-1394, typecheck and TCP MSS.
        family = rb"usb|[eux]hci|(?<!firewire_)ohci(?!1394)|typec(?!heck)|ulpi|thunderbolt|dwc[23]|tcpm(?!ss)|tcpci|ucsi"
        header_name = re.compile(family, re.I)
        trigger = re.compile(family)
        function = re.compile(rb"\b((?:[a-z0-9]+_)*(?:" + family + rb")[a-z0-9_]*)\s*\((?!\s*\*)")
        skip = re.compile(rb'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"', re.S)
        root = Path(KERNEL)
        missing = set()
        for path in (root / "include").rglob("*.h"):
            name = path.relative_to(root).as_posix()
            if header_name.search(path.name.encode()):
                self.assertIn(name, self.inventory["headers"])
            code = path.read_bytes()
            if not trigger.search(code):
                continue
            code = skip.sub(b" ", code.replace(b"\\\n", b" "))
            macros = re.findall(rb"^\s*#\s*define\s+(\w+)\(", code, re.M)
            code = re.sub(rb"^\s*#.*$", b"", code, flags=re.M)
            for symbol in function.findall(code) + [m for m in macros if function.fullmatch(m + b"(")]:
                if symbol.decode("ascii") not in self.index:
                    missing.add((name, symbol.decode("ascii")))
        self.assertEqual(missing, set())

    @unittest.skipUnless(KERNEL, "set USB_INVENTORY_TEST_KERNEL to scan the kernel for USB exports")
    def test_named_usb_exports_across_kernel(self):
        # Independent of the extractor's list of USB directories and companion drivers.
        # Check both names outside those directories and non-USB names in USB source files.
        sites = {(e["path"], e["name"]) for e in self.inventory["entries"] if e["kind"] == "export"}
        family = re.compile(rb"usb|[eoux]hci|typec|ulpi|thunderbolt|dwc[23]|tcpm|tcpci|ucsi", re.I)
        export = re.compile(rb"^\s*EXPORT_SYMBOL(?:_[A-Z]+)*\s*\(\s*(\w+)\s*[,)]", re.M)
        missing = set()
        for directory, children, files in os.walk(KERNEL):
            children[:] = [name for name in children if not name.startswith(".")]
            for name in files:
                if not name.endswith(".c"):
                    continue
                source = Path(directory, name)
                body = source.read_bytes()
                if b"EXPORT_SYMBOL" not in body:
                    continue
                for symbol in export.findall(body):
                    if "usb" in name or family.search(symbol):
                        key = source.relative_to(KERNEL).as_posix(), symbol.decode("ascii")
                        if key not in sites:
                            missing.add(key)
        self.assertEqual(missing, set())

    def test_snapshot_and_areas(self):
        data = self.inventory
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["linux_version"], "7.1.8")
        self.assertEqual(data["counts"], dict(Counter(entry["kind"] for entry in data["entries"])))
        self.assertEqual(len(data["headers"]), len(set(data["headers"])))
        expected = {
            "USBDEVFS_SUBMITURB": ("usbfs", "constant"),
            "USB_REQ_GET_DESCRIPTOR": ("protocol", "constant"),
            "usb_register_driver": ("core", "export"),
            "usb_endpoint_is_int_in": ("protocol", "function"),
            "usb_role_switch_register": ("dual-role", "function"),
            "typec_register_port": ("type-c-pd", "function"),
            "usb_add_hcd": ("host-controller", "function"),
            "usb_composite_probe": ("gadget", "function"),
            "usb_serial_register_drivers": ("serial", "macro"),
            "__usb_serial_register_drivers": ("serial", "function"),
            "snd_soc_usb_connect": ("audio-midi", "export"),
            "usbnet_probe": ("networking", "export"),
            "hid_hw_start": ("input", "export"),
            "HIDIOCGRAWINFO": ("input", "constant"),
            "usb4_usb3_port_match": ("usb4", "export"),
            "tb_service_id": ("usb4", "struct"),
            "osc_sb_native_usb4_support_confirmed": ("usb4", "export"),
            "media_device_usb_allocate": ("media", "export"),
            "media_device_usb_init": ("media", "macro"),
            "uvc_format_by_guid": ("video", "export"),
            "UVCIOC_CTRL_QUERY": ("video", "constant"),
            "xen_dbgp_reset_prep": ("virtualization", "export"),
            "kill_pid_usb_asyncio": ("usbfs", "export"),
            "kcov_remote_start_usb": ("monitoring", "function"),
            "btmtk_usb_suspend": ("bluetooth", "export"),
            "rt2x00usb_vendor_request": ("networking", "export"),
            "mt76u_alloc_queues": ("networking", "export"),
            "gaokun_ec_ucsi_write": ("type-c-pd", "function"),
            "alchemy_usb_control": ("platform", "export"),
            "PHY_MODE_USB_DEVICE": ("phy", "enumerator"),
            "POWER_SUPPLY_USB_TYPE_PD": ("power", "enumerator"),
            "EXTCON_USB_HOST": ("power", "constant"),
            "xhci_dbg_quirks": ("host-controller", "tracepoint-export"),
            "US_FL_IGNORE_UAS": ("storage", "enumerator"),
        }
        for name, wanted in expected.items():
            with self.subTest(name=name):
                self.assertIn(wanted, {(entry["area"], entry["kind"]) for entry in self.index.get(name, [])})
        self.assertFalse("IS_ENABLED" in self.index)
        self.assertFalse("pci_device_id" in self.index and any(
            entry["path"] == "include/linux/mod_devicetable.h" for entry in self.index["pci_device_id"]
        ))
        self.assertFalse("__LINUX_USB_H" in self.index)
        self.assertNotIn("init_ohci1394_dma_on_all_controllers", self.index)

    def test_query_exact_wildcard_and_absent_names(self):
        completion = query("urb.complete", "--kind", "callback")
        self.assertEqual(completion.returncode, 0, completion.stderr)
        self.assertEqual(json.loads(completion.stdout)[0]["callback_type"], "usb_complete_t")
        wildcard = query("USBDEVFS_*", "--glob", "--kind", "constant", "--header", "include/uapi/linux/*", "--list")
        self.assertEqual(wildcard.returncode, 0, wildcard.stderr)
        self.assertIn("\tconstant\tUSBDEVFS_SUBMITURB", wildcard.stdout)
        absent = query("usb_interface.missing_field")
        self.assertEqual(absent.returncode, 1)
        self.assertEqual(json.loads(absent.stdout), [])
        filtered = query("probe", "--owner", "usb_driver", "--area", "gadget")
        self.assertEqual(filtered.returncode, 1)

    @unittest.skipUnless(KERNEL, "set USB_INVENTORY_TEST_KERNEL to an extracted Linux 7.1.8 tree")
    def test_kernel_snapshot_and_drift(self):
        generated = MODULE["generate"](Path(KERNEL))
        self.assertEqual(generated, self.inventory)
        with tempfile.TemporaryDirectory() as directory:
            changed = Path(directory) / "changed.json"
            changed.write_text(INVENTORY.read_text(encoding="utf-8") + "\n", encoding="utf-8")
            check = subprocess.run([sys.executable, str(SCRIPT), "check", "--kernel", KERNEL,
                                    "--inventory", str(changed)], text=True, capture_output=True, check=False)
            self.assertEqual(check.returncode, 1, check.stdout)
            self.assertIn("+++ regenerated", check.stderr)


if __name__ == "__main__":
    unittest.main()
