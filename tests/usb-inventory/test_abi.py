import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/usb-abi.py"
INVENTORY = ROOT / "docs/usb/abi/linux-7.1.8.json"
MODULE = runpy.run_path(str(SCRIPT))
KERNEL = os.environ.get("USB_INVENTORY_TEST_KERNEL")


def cli(*arguments):
    return subprocess.run([sys.executable, str(SCRIPT), *arguments], cwd=ROOT,
                          text=True, capture_output=True, check=False)


class AbiParsingTests(unittest.TestCase):
    def test_alternative_paths_share_metadata_but_not_following_entries(self):
        example = """What: /sys/bus/usb/devices/.../power/link_u1,
      /sys/bus/usb/devices/.../power/link_u2
What: /sys/bus/usb/devices/<bus num>/power/link_u3
KernelVersion: 7.1
Date: April 2026
Description: The files are read only.
      /sys/example/in-description
What: /sys/bus/usb/devices/.../name
Description: This attribute reports whether the disk is read-only.
"""
        first, second = MODULE["blocks"](example.splitlines())
        self.assertEqual(first.names, [
            (1, "/sys/bus/usb/devices/.../power/link_u1"),
            (2, "/sys/bus/usb/devices/.../power/link_u2"),
            (3, "/sys/bus/usb/devices/<bus num>/power/link_u3"),
        ])
        self.assertEqual(first.metadata, {"kernel_version": "7.1", "date": "April 2026"})
        self.assertEqual(MODULE["prose_access"](first), (6, "read-only"))
        self.assertEqual(second.names, [(8, "/sys/bus/usb/devices/.../name")])
        self.assertEqual(second.metadata, {})
        self.assertIsNone(MODULE["prose_access"](second))

    def test_configfs_table_and_row_specific_access(self):
        example = """What: /config/usb-gadget/gadget/functions/example.name
Description:
    All attributes read/write:
    ============  ====================================
    limit         a configurable value
                  continuation with more description
    event_count   number of events received
                  read-only
    flush         This write-only file clears the queue.
    ============  ====================================
"""
        block, = MODULE["blocks"](example.splitlines())
        attributes = MODULE["configfs_attributes"](block, "configfs-usb-gadget-example")
        self.assertEqual(list(map(tuple, attributes)), [
            (5, "limit", (3, "read-write")),
            (7, "event_count", (8, "read-only")),
            (9, "flush", (9, "write-only")),
        ])

    def test_configfs_list_and_single_attribute(self):
        example = """What: /config/usb-gadget/gadget/functions/ecm.name
Description:
    The attributes:

    ifname
        - name selected by Linux
    qmult - queue length multiplier
What: /config/usb-gadget/gadget/functions/acm.name
Description: This item contains just one readonly attribute: port_num.
"""
        ecm, acm = MODULE["blocks"](example.splitlines())
        self.assertEqual(MODULE["configfs_attributes"](ecm, "configfs-usb-gadget-ecm"), [
            (5, "ifname", None), (7, "qmult", None),
        ])
        self.assertEqual(MODULE["configfs_attributes"](acm, "configfs-usb-gadget-acm"), [
            (9, "port_num", (9, "read-only")),
        ])

    def test_configfs_group_access_keeps_exceptions(self):
        example = """What: /config/usb-gadget/gadget/functions/example.name
Description:
    All attributes read only,
    except enable and interval:
    ========  ==============
    enable    optional feature
    interval  polling interval
    state     current state
    ========  ==============
"""
        block, = MODULE["blocks"](example.splitlines())
        attributes = MODULE["configfs_attributes"](block, "configfs-usb-gadget-example")
        self.assertEqual(list(map(tuple, attributes)), [
            (6, "enable", None), (7, "interval", None), (8, "state", (3, "read-only")),
        ])

    def test_shared_file_selection(self):
        area = MODULE["area_for"]
        self.assertEqual(area("sysfs-class-power", "/sys/class/power_supply/<supply_name>/usb_type"), "power")
        self.assertIsNone(area("sysfs-class-power", "/sys/class/power_supply/<supply_name>/technology"))
        self.assertEqual(area("sysfs-devices-power", "/sys/devices/.../power/control"), "power")
        self.assertEqual(area("sysfs-platform-wilco-ec", "/sys/bus/platform/devices/GOOG000C:00/usb_charge"), "power")
        self.assertEqual(area("sysfs-driver-hid-picolcd", "/sys/bus/usb/devices/.../operation_mode"), "host-class")
        self.assertEqual(area("sysfs-driver-hid", "/sys/class/hidraw/hidraw<num>/device/country"), "host-class")
        self.assertIsNone(area("sysfs-driver-hid", "/sys/class/bluetooth/hci<addr>/<hid-bus>/country"))
        self.assertEqual(area("sysfs-module", "/sys/module/ehci_hcd/drivers/.../uframe_periodic_max"), "host")
        self.assertIsNone(area("sysfs-module", "/sys/module/*/import_ns"))
        self.assertEqual(area("sysfs-class-net", "/sys/class/net/<iface>/ifindex"), "host-class")
        self.assertEqual(area("sysfs-class-net-statistics", "/sys/class/net/<iface>/statistics/tx_dropped"), "host-class")
        self.assertIsNone(area("sysfs-class-net-statistics", "/sys/class/net/<iface>/statistics/rx_crc_errors"))
        self.assertIsNone(area("sysfs-driver-other", "/sys/bus/usbfoo/devices/attribute"))


class AbiSnapshotTests(unittest.TestCase):
    def test_index_contains_paths_annotations_and_references(self):
        index = json.loads(INVENTORY.read_text(encoding="utf-8"))
        entries = index["entries"]
        by_name = {entry["name"]: entry for entry in entries}
        self.assertEqual(index["counts"]["entries"], len(entries))
        self.assertEqual(index["counts"]["sources"], len({entry["source"] for entry in entries}))
        self.assertEqual(entries, sorted(entries, key=lambda entry: (entry["source"], entry["line"], entry["name"])))
        self.assertEqual(by_name["/config/usb-gadget/gadget/functions/ffs.name/ready"]["access"], "read-only")
        self.assertIn("/sys/bus/usb/devices/.../power/usb3_hardware_lpm_u2", by_name)
        self.assertIn("/sys/class/typec/<port|partner|cable>/<dev>/svid", by_name)
        self.assertEqual(by_name["/sys/class/udc/<udc>/state"]["status"], "stable")
        self.assertEqual(by_name["/dev/usbmonN"]["status"], "reference")
        self.assertEqual({entry["source"] for entry in entries if entry["name"] == "MON_IOCX_GETX"},
                         {"Documentation/usb/usbmon.rst", "drivers/usb/mon/mon_bin.c"})
        self.assertIn("<configfs-mount>/usb_gadget/<gadget>", by_name)
        self.assertEqual(by_name["USBDEVFS_*"]["source"], "include/uapi/linux/usbdevice_fs.h")

    def test_host_class_references_and_source_definitions(self):
        entries = json.loads(INVENTORY.read_text(encoding="utf-8"))["entries"]
        records = {(entry["name"], entry["source"]): entry for entry in entries}
        hidraw, = [entry for entry in entries if entry["name"] == "/dev/hidraw<N>"]
        self.assertEqual(hidraw["source"], "Documentation/hid/hidraw.rst")
        hidraw_sysfs = records[("/sys/class/hidraw/hidraw<num>/device/report_descriptor",
                                "Documentation/ABI/testing/sysfs-driver-hid")]
        self.assertEqual((hidraw_sysfs["status"], hidraw_sysfs["line"]), ("testing", 3))
        uvc = records[("UVCIOC_CTRL_QUERY", "include/uapi/linux/uvcvideo.h")]
        self.assertEqual((uvc["status"], uvc["line"]), ("reference", 86))
        self.assertIn(("UVCIOC_CTRL_QUERY", "Documentation/userspace-api/media/drivers/uvcvideo.rst"), records)
        usbmon = "drivers/usb/mon/mon_bin.c"
        command = records[("MON_IOCX_GETX32", usbmon)]
        self.assertEqual((command["line"], command["conditions"]), (51, ["defined(CONFIG_COMPAT)"]))
        self.assertIn("_IOW(MON_IOC_MAGIC, 10, struct mon_bin_get32)", command["definition"])
        self.assertNotIn("conditions", records[("MON_IOCX_GETX", usbmon)])
        self.assertNotIn(("MON_IOCX_URB", usbmon), records)
        layout = records[("mon_bin_hdr", usbmon)]
        self.assertEqual(layout["line"], 91)
        self.assertIn("struct iso_rec", layout["definition"])
        self.assertTrue(layout["definition"].endswith("\n};"))
        printer = "drivers/usb/class/usblp.c"
        command = records[("LPIOC_GET_VID_PID", printer)]
        self.assertEqual((command["status"], command["line"]), ("reference", 89))
        self.assertIn("IOCNR_GET_VID_PID", command["definition"])
        self.assertTrue(records[("IOCNR_GET_VID_PID", printer)]["definition"].endswith("6"))
        self.assertIn(("LPGETSTATUS", "include/uapi/linux/lp.h"), records)
        self.assertNotIn(("usblp", printer), records)

    def test_source_event_queries_find_keys_at_their_emission_sites(self):
        result = cli("query", "MODALIAS", "--glob", "--kind", "event", "--area", "host", "--status", "reference")
        self.assertEqual(result.returncode, 0, result.stderr)
        row, = json.loads(result.stdout)
        self.assertEqual(row["name"], "usb_if_uevent")
        self.assertEqual(row["source"], "drivers/usb/core/message.c")
        self.assertEqual(row["key_lines"], {"INTERFACE": 1891, "MODALIAS": 1898})
        result = cli("query", "USB4_TYPE", "--glob", "--kind", "event", "--area", "usb4")
        self.assertEqual(result.returncode, 0, result.stderr)
        row, = json.loads(result.stdout)
        self.assertEqual(row["source"], "drivers/thunderbolt/switch.c")
        self.assertEqual(row["key_lines"]["USB4_TYPE"], 2361)

    def test_driver_binding_wdm_and_usb_core_parameters(self):
        result = cli("query", "/sys/bus/usb/drivers/<driver>/*bind", "--glob", "--source", "drivers/base/bus.c")
        self.assertEqual(result.returncode, 0, result.stderr)
        bind, = [row for row in json.loads(result.stdout) if row["name"].endswith("/bind")]
        self.assertEqual((bind["status"], bind["line"], bind["access"]), ("reference", 277, "write-only"))
        self.assertIn("defined(CONFIG_SYSFS)", bind["conditions"])
        result = cli("query", "cdc-wdm<N>", "--kind", "path")
        self.assertEqual(result.returncode, 0, result.stderr)
        wdm, = json.loads(result.stdout)
        self.assertEqual((wdm["source"], wdm["line"]), ("drivers/usb/class/cdc-wdm.c", 819))
        self.assertEqual(wdm["conditions"], ["IS_ENABLED(CONFIG_USB_WDM)"])

        result = cli("query", "usbcore.*", "--glob", "--kind", "parameter")
        self.assertEqual(result.returncode, 0, result.stderr)
        parameters = {row["name"]: row for row in json.loads(result.stdout)}
        self.assertEqual(len(parameters), 11)
        autosuspend = parameters["usbcore.autosuspend"]
        self.assertEqual((autosuspend["source"], autosuspend["line"]),
                         ("Documentation/admin-guide/kernel-parameters.txt", 8061))
        self.assertIn("defined(CONFIG_PM)", autosuspend["conditions"])
        result = cli("query", "/sys/module/usbcore/parameters/nousb", "--glob")
        self.assertEqual(result.returncode, 0, result.stderr)
        nousb, = json.loads(result.stdout)
        self.assertEqual((nousb["source"], nousb["line"], nousb["access"]), ("drivers/usb/core/usb.c", 55, "read-only"))
        self.assertIn("defined(CONFIG_SYSFS)", nousb["conditions"])

    def test_source_configfs_paths_and_permissions(self):
        result = cli("query", "--area", "gadget", "--kind", "attribute", "--status", "reference")
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = json.loads(result.stdout)
        self.assertEqual(len(rows), 9)
        by_name = {row["name"].split("/functions/", 1)[1]: row for row in rows}
        console = by_name["acm.<instance>/console"]
        self.assertEqual((console["source"], console["line"], console["access"]),
                         ("drivers/usb/gadget/function/f_acm.c", 814, "read-write"))
        self.assertIn("defined(CONFIG_U_SERIAL_CONSOLE)", console["conditions"])
        self.assertEqual(by_name["hid.<instance>/dev"]["access"], "read-only")
        self.assertEqual(by_name["mass_storage.<instance>/lun.<N>/inquiry_string"]["line"], 3259)
        self.assertIn("SourceSink.<instance>/bulk_buflen", by_name)
        self.assertIn("Loopback.<instance>/bulk_buflen", by_name)
        self.assertNotIn("SourceSink.<instance>/buflen", by_name)

    def test_query_combines_glob_and_filters(self):
        result = cli("query", "*/typec/*/active", "--glob", "--status", "obsolete", "--area", "type-c-pd")
        self.assertEqual(result.returncode, 0, result.stderr)
        row, = json.loads(result.stdout)
        self.assertEqual(row["kind"], "path")
        self.assertEqual(row["name"], "/sys/class/typec/<port|partner|cable>/<dev>/mode<index>/active")
        result = cli("query", "usb_charger_state", "--kind", "event", "--source", "*/usb-charger-uevent", "--list")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Documentation/ABI/testing/usb-charger-uevent:1", result.stdout)
        empty = cli("query", "nonexistent_usb_abi")
        self.assertEqual(empty.returncode, 1, empty.stderr)
        self.assertEqual(json.loads(empty.stdout), [])

    def test_wrong_kernel_version_is_an_error(self):
        with tempfile.TemporaryDirectory() as directory:
            makefile = Path(directory) / "Makefile"
            makefile.write_text("VERSION = 7\nPATCHLEVEL = 1\nSUBLEVEL = 7\nEXTRAVERSION =\n", encoding="utf-8")
            result = cli("check", "--kernel", directory)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Expected Linux 7.1.8, found '7.1.7'", result.stderr)

    @unittest.skipUnless(KERNEL, "set USB_INVENTORY_TEST_KERNEL to check the pinned source tree")
    def test_regeneration_and_drift(self):
        with tempfile.TemporaryDirectory() as directory:
            alternate = Path(directory) / "inventory.json"
            args = ("--kernel", KERNEL, "--inventory", str(alternate))
            generated = cli("generate", *args)
            self.assertEqual(generated.returncode, 0, generated.stderr)
            self.assertEqual(alternate.read_bytes(), INVENTORY.read_bytes())
            checked = cli("check", *args)
            self.assertEqual(checked.returncode, 0, checked.stderr)
            alternate.write_bytes(alternate.read_bytes().replace(b'"schema_version": 1', b'"schema_version": 2'))
            drift = cli("check", *args)
            self.assertEqual(drift.returncode, 1, drift.stderr)
            self.assertIn('+  "schema_version": 1,', drift.stderr)


if __name__ == "__main__":
    unittest.main()
