from collections import Counter
import json
import os
from pathlib import Path, PurePosixPath
import unittest


ROOT = Path(__file__).resolve().parents[2]
USB_DOCS = ROOT / "docs" / "usb"
KERNEL = os.environ.get("USB_INVENTORY_TEST_KERNEL")


class CallbackContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.contracts = json.loads((USB_DOCS / "callbacks.json").read_text(encoding="utf-8"))
        cls.inventory = json.loads(
            (USB_DOCS / "inventory" / "linux-7.1.8.json").read_text(encoding="utf-8")
        )

    def test_every_inventory_callback_has_one_contract(self):
        self.assertEqual(self.contracts["schema_version"], 1)
        self.assertEqual(self.contracts["linux_version"], self.inventory["linux_version"])
        expected = {
            (entry["owner"], entry["name"]): 1
            for entry in self.inventory["entries"]
            if entry["kind"] == "callback"
        }
        self.assertTrue(expected)
        covered = Counter(
            (group["owner"], slot)
            for group in self.contracts["groups"]
            for slot in group["slots"]
        )
        self.assertEqual(covered, expected)

    def test_groups_supply_operating_contract_and_provenance(self):
        fields = {"owner", "slots", "context", "role", "locking", "lifetime", "returns", "sources"}
        contexts = {"sleepable", "atomic", "mixed", "caller-dependent"}
        for group in self.contracts["groups"]:
            with self.subTest(owner=group.get("owner"), slots=group.get("slots")):
                self.assertEqual(set(group), fields)
                self.assertIn(group["context"], contexts)
                self.assertTrue(group["slots"])
                for field in ("role", "locking", "lifetime", "returns"):
                    self.assertIsInstance(group[field], str)
                    self.assertTrue(group[field].strip(), field)
                self.assertTrue(group["sources"])
                for source in group["sources"]:
                    self.assertEqual(set(source), {"path", "line"})
                    path = PurePosixPath(source["path"])
                    self.assertTrue(path.parts)
                    self.assertFalse(path.is_absolute())
                    self.assertNotIn("..", path.parts)
                    self.assertIs(type(source["line"]), int)
                    self.assertGreater(source["line"], 0)

    @unittest.skipUnless(KERNEL, "set USB_INVENTORY_TEST_KERNEL to check callback source locations")
    def test_source_references_resolve_in_pinned_kernel(self):
        kernel = Path(KERNEL)
        files = {}
        for group in self.contracts["groups"]:
            for source in group["sources"]:
                relative = source["path"]
                line = source["line"]
                with self.subTest(owner=group["owner"], path=relative, line=line):
                    path = kernel / relative
                    self.assertTrue(path.is_file(), path)
                    if relative not in files:
                        files[relative] = path.read_text(encoding="utf-8", errors="replace").splitlines()
                    self.assertGreaterEqual(line, 1)
                    self.assertLessEqual(line, len(files[relative]))
                    self.assertTrue(files[relative][line - 1].strip())
