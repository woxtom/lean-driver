#!/usr/bin/env python3
"""Exercise the exact public workflow, including rejected device packages."""

import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "examples/usb"
BUILD = ROOT / "build/usb"
CLI = ROOT / "scripts/usb-driver"
SIGNATURES = {}
REQUIRED = {"interrupt-input": "Driver.Usb.InputDriver.events",
            "commands": "Driver.Usb.Commands.CommandDriver.responseCorrect",
            "packet-channel": "Driver.Usb.Channel.PacketDriver.receiveCorrect",
            "serial": "Driver.Usb.Serial.Decoder.correct",
            "hid-keys": "Driver.Usb.HidKeys.KeyDriver.assign",
            "cdc-ethernet": "Driver.Usb.Ecm.FrameDriver.correct",
            "pci-ohci": "Driver.Usb.standardOhci"}
GUIDES = {}
DESCRIPTIONS = {}
INVENTORY = json.loads((ROOT / "docs/usb/inventory/linux-7.1.8.json").read_text())


def qualified_name(entry):
    return (entry["owner"] + "." if "owner" in entry else "") + entry["name"]


def check_generated_references(code, profile, mapped):
    """A second check on the binding, independent of the catalog's source lists.

    Inspect the known template syntax, including function pointers used as
    values and the initializer's exact owner for same-named callbacks.
    """
    c = re.sub(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"', " ", code.decode(), flags=re.S)
    tokens = set(re.findall(r"\b[A-Za-z_]\w*\b", c))
    tags = set(re.findall(r"\b(?:struct|union|enum)\s+(\w+)", c))
    assignments = set()
    for owner, body in re.findall(
            r"^static (?:const )?struct (\w+)[ \t]+\w+(?:[ \t]+__\w+)*\s*=\s*\{(.*?)^\};", c, re.M | re.S):
        assignments.update(f"{owner}.{field}" for field in re.findall(r"\.(\w+)\s*=", body))
    callbacks, used = set(), set()
    for row in INVENTORY["entries"]:
        name, kind = row["name"], row["kind"]
        if kind == "callback" and qualified_name(row) in assignments:
            callbacks.add(qualified_name(row))
        if kind in {"struct", "union", "enum"} and name in tags and row.get("form") != "forward-declaration":
            used.add(qualified_name(row))
        if name in tokens and (kind in {"function", "variable", "macro", "export", "tracepoint-export"}
                               or kind in {"constant", "enumerator"} and name.isupper()):
            used.add(qualified_name(row))
    assert callbacks and used, profile
    missing = (used | callbacks) - mapped
    assert not missing, (profile, sorted(missing))


def invoke(*args, expect=0, env=None):
    result = subprocess.run([CLI, *args], cwd=ROOT, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, env=env)
    if result.returncode != expect:
        raise RuntimeError(f"{args!r} returned {result.returncode}\n{result.stdout}{result.stderr}")
    return result.stdout + (result.stderr if expect else "")


def public_catalog():
    catalog = json.loads(invoke("list", "--json"))
    inventory = INVENTORY
    assert inventory["linux_version"] == catalog["linux"]
    assert (ROOT / "lean-toolchain").read_text().strip().endswith(":v" + catalog["lean"])
    profiles = {p["id"] for p in catalog["profiles"]}
    assert len(profiles) == len(catalog["profiles"])
    assert profiles == REQUIRED.keys()
    assert profiles == catalog["authoring"].keys()
    offline = dict(os.environ, LAKE="/nonexistent/no-lake-required")
    assert "Unknown USB profile" in invoke("describe", "isochronous", expect=2, env=offline)
    for profile in catalog["profiles"]:
        identifier = profile["id"]
        reference = json.loads(invoke("describe", identifier, "--json", env=offline))
        DESCRIPTIONS[identifier] = reference
        assert "model_source" not in reference and "source_sha256" not in reference
        assert reference["profile"] == profile
        assert reference["command"] == "scripts/usb-driver context PACKAGE_DIRECTORY --json"
        path = ROOT / reference["example_path"]
        assert path.name == "UsbDevice.lean" and path.parent.parent == EXAMPLES
        assert reference["example_model"] == path.read_text()
        assert reference["lean_api"] == catalog["authoring"][identifier]["lean_api"]
        plain = invoke("describe", identifier, env=offline)
        assert reference["example_model"] in plain and reference["guide"] in plain
    GUIDES.update({p["guide"]: p["id"] for p in catalog["profiles"]})
    assert len(GUIDES) == len(profiles)
    features = catalog["capabilities"]
    assert len({f["id"] for f in features}) == len(features)
    for f in features:
        assert f["status"] in ("author", "managed", "model", "missing")
        assert bool(f["profiles"]) == (f["status"] in ("author", "managed"))
        assert set(f["profiles"]) <= profiles
        assert f["context"] and f["contract"]

    known = {qualified_name(entry) for entry in inventory["entries"]}
    referenced = {symbol for f in features for symbol in f["symbols"]}
    assert referenced <= known, sorted(referenced - known)
    core = {qualified_name(entry) for entry in inventory["entries"]
            if entry["path"] == "include/linux/usb.h" and
            entry["kind"] in ("function", "macro", "callback")}
    assert core <= referenced, sorted(core - referenced)
    callbacks = {qualified_name(e) for e in inventory["entries"] if e["kind"] == "callback"}
    assert callbacks <= referenced, sorted(callbacks - referenced)
    rows = json.loads(subprocess.check_output(
        [sys.executable, ROOT / "scripts/usb-inventory.py", "query", "--contracts", "--kind", "callback"], text=True))
    assert {qualified_name(e) for e in rows} == callbacks
    for row in rows:
        assert row["callback_contract"]["lifetime"] and row["capabilities"]
        assert {f["id"] for f in row["capabilities"]} == {
            f["id"] for f in features if qualified_name(row) in f["symbols"]}
    slots = {qualified_name(e): e for e in rows}
    assert slots["usb_driver.probe"]["access"] == ["managed"]
    assert slots["usb_device_driver.probe"]["access"] == ["missing"]
    assert slots["hc_driver.hub_control"]["access"] == ["author", "model"]
    assert slots["driver_info.rx_fixup"]["access"] == ["author"]
    assert slots["ci_hdrc_platform_data.hub_control"]["access"] == ["missing"]
    assert slots["urb.complete"]["callback_contract"]["context"] == "atomic"
    assert "single-urb" in invoke("list", "--symbol", "usb_submit_urb")
    for alias, operation in [("usb_put_urb", "usb_free_urb"), ("usb_unblock_urb", "usb_unpoison_urb")]:
        assert invoke("list", "--symbol", alias, "--json") == invoke("list", "--symbol", operation, "--json")
    assert "interface-lifetime" in invoke("list", "--symbol", "usb_driver.probe")
    assert "interrupt-input" in invoke("plan", "input-events", "interrupt-in")
    assert "hid-keys" in invoke("plan", "hid-keys", "hid-transport")
    assert "serial" in invoke("plan", "serial", "tty-stream")
    assert "cdc-ethernet" in invoke("plan", "ecm", "ethernet-frames", "cdc-data-interface")
    assert "commands" in invoke("plan", "control-out", "bulk-in")
    assert "commands" in invoke("plan", "interrupt-out", "interrupt-in", "checked-response")
    assert "commands" in invoke("plan", "bulk-out", "interrupt-response", "sysfs-read")
    assert "packet-channel" in invoke("plan", "packet-channel", "bulk-queue", "packet-node")
    for requirements in (["bulk-in", "input-events"], ["isochronous"],
                         ["packet-node", "tty-stream"],
                         ["interrupt-out", "input-events"], ["interrupt-stream", "sysfs-read"],
                         ["gadget-udc"], ["ecm", "alternate-settings"], ["custom-network"], ["imaginary-transfer"]):
        rejected = json.loads(invoke("plan", "--json", *requirements, expect=1))
        assert not rejected["supported"] and not rejected["profiles"]
    print(f"Checked {len(core)} USB core API names, {len(callbacks)} callbacks, "
          f"{len(features)} capabilities and {len(DESCRIPTIONS)} offline profiles")


def package(directory, name, profile):
    source = EXAMPLES / directory
    out = BUILD / name
    handoff = json.loads(invoke("context", source, "--json"))
    assert handoff["profile"]["id"] == profile
    assert "example_model" not in handoff and "example_path" not in handoff
    for field in ("schema", "linux", "lean", "tcb", "profile", "guide", "lean_api", "linux_lookup", "capabilities"):
        assert handoff[field] == DESCRIPTIONS[profile][field], (profile, field)
    if source / "UsbDevice.lean" == ROOT / DESCRIPTIONS[profile]["example_path"]:
        assert DESCRIPTIONS[profile]["example_model"] == handoff["model_source"]
    signatures = {entry["name"]: entry["type"] for entry in handoff["lean_api"]}
    assert all(signatures.values()) and len(signatures) == len(handoff["lean_api"])
    lookup = f"python3 scripts/usb-inventory.py query --profile {profile}"
    assert handoff["linux_lookup"] == lookup
    related = json.loads(subprocess.check_output(lookup.split(), text=True, cwd=ROOT))
    mapped = {qualified_name(r) for r in related}
    assert mapped == {s for c in handoff["capabilities"] for s in c["symbols"]}
    assert all(r["capabilities"] and all(profile in c["profiles"] for c in r["capabilities"])
               for r in related)
    assert "Driver.Usb.VerifiedDriver" in signatures
    for declaration, typ in signatures.items():
        assert SIGNATURES.setdefault(declaration, typ) == typ
    assert REQUIRED[profile] in signatures
    assert handoff["model_source"] == (source / "UsbDevice.lean").read_text()
    assert handoff["guide"] == (ROOT / "docs/usb" / handoff["profile"]["guide"]).read_text()
    assert handoff["profile"] in json.loads((ROOT / "docs/usb/capabilities.json").read_text())["profiles"]
    assert handoff["capabilities"] and all(profile in c["profiles"] for c in handoff["capabilities"])
    pin = handoff["source_sha256"]["UsbDevice.lean"]
    assert pin in handoff["command"]
    if profile == "packet-channel":
        plain = invoke("context", source)
        assert pin in plain and lookup in plain and handoff["guide"] in plain
        for key in ("config", "theorems", "assumptions"):
            assert all(entry in plain for entry in handoff["profile"][key])
    invoke("build", source, "--out", out, "--device-sha256", pin)
    code = (out / (name + ".c")).read_bytes()
    check_generated_references(code, profile, mapped)
    manifest = json.loads((out / "manifest.json").read_text())
    assert manifest["profile"]["id"] == profile and manifest["name"] == name
    assert manifest["profile"] == handoff["profile"]
    assert manifest["profile"]["theorems"] and manifest["tcb"]
    assert hashlib.sha256(code).hexdigest() == manifest["c_sha256"]
    for filename in ("UsbDevice.lean", "UsbDriver.lean"):
        assert hashlib.sha256((source / filename).read_bytes()).hexdigest() == manifest["source_sha256"][filename]
    assert f"obj-m += {name}.o" in (out / "Kbuild").read_text()
    return code


def rejected_packages():
    model = (EXAMPLES / "volume-buttons/UsbDevice.lean").read_text()
    driver = (EXAMPLES / "volume-buttons/UsbDriver.lean").read_text()
    descriptor = (EXAMPLES / "descriptor/UsbDevice.lean").read_text()
    reader = (EXAMPLES / "descriptor/UsbDriver.lean").read_text()
    bad_proof = driver.replace("by intro bytes; rfl", "by sorry")
    axiom = driver.replace("def usbDriver", "axiom lie : False\n\ndef usbDriver")
    axiom = axiom.replace("by intro bytes; rfl", "False.elim lie")
    setup = model.replace("capacity :=", "setup := [Interface.ControlRequest.interfaceOutNoData "
                          ".standard 11 0 ⟨1000, by decide⟩]\n    capacity :=")
    wrong = reader.replace("⟨idx 1, byte 1⟩", "⟨idx 1, byte 2⟩")
    extra = reader.replace("⟨idx 1, byte 1⟩", "⟨idx 1, byte 1⟩, ⟨idx 2, byte 0⟩")
    contradictory = reader.replace("⟨idx 1, byte 1⟩", "⟨idx 0, byte 1⟩")
    impossible = descriptor.replace("b (idx 1) = 1", "b (idx 0) = 1")
    serial_model = (EXAMPLES / "serial/UsbDevice.lean").read_text()
    serial_driver = (EXAMPLES / "serial/UsbDriver.lean").read_text()
    channel = (EXAMPLES / "packet-channel/UsbDevice.lean").read_text()
    packet = (EXAMPLES / "packet-channel/UsbDriver.lean").read_text().split("#guard")[0]
    interrupt = (EXAMPLES / "interrupt-command/UsbDevice.lean").read_text()
    command = (EXAMPLES / "interrupt-command/UsbDriver.lean").read_text().split("#guard")[0]
    ecm = (EXAMPLES / "ecm/UsbDevice.lean").read_text()
    frames = (EXAMPLES / "ecm/UsbDriver.lean").read_text()
    hid = (EXAMPLES / "hid-keys/UsbDevice.lean").read_text()
    keys = (EXAMPLES / "hid-keys/UsbDriver.lean").read_text().split("#guard")[0]
    same_axis = model[:model.index("  expected b")] + """
  expected b :=
    let x := (b (idx 0)).toNat + (b (idx 0)).toNat * 256
    [.absolute .x (min x 1000), .absolute .x (min x 100), .sync]
""" + model[model.index("def usbDevice"):]
    conflicting_maxima = driver[:driver.index("  fields :=")] + """
  fields := [.absolute16 .x (idx 0) (idx 0) ⟨1000, by decide⟩,
             .absolute16 .x (idx 0) (idx 0) ⟨100, by decide⟩]
  correct := by intro b; rfl
"""
    cases = [
        (same_axis, conflicting_maxima, "decide"),
        (hid, keys.replace("usage 7 4", "usage 7 8"), "rfl"),
        (hid, keys.replace("usage 7 4", "usage 7 3"), "decide"),
        (hid, keys.replace("usage 7 4", "usage 0x0d 0x3c"), "decide"),
        (hid.replace(".volumeDown", ".volumeUp"), keys.replace(".volumeDown", ".volumeUp"), "decide"),
        (hid.replace("0x00070005", "0x00070004"), keys.replace("usage 7 5", "usage 7 4"), "decide"),
        (ecm, frames.replace("0x88b5", "0x88b6"), "rfl"),
        (ecm, frames.replace("0x88b5", "1500"), "decide"),
        (ecm.replace("data := byte 1", "data := byte 0"), frames, "decide"),
        (ecm.replace("segment := ⟨1514", "segment := ⟨1515"), frames, "decide"),
        (ecm.replace("activeAlt := ⟨1", "activeAlt := ⟨0"), frames, "decide"),
        (model, driver.replace("(idx 7)", "(idx 6)"), "rfl"),
        (model, driver.replace("(idx 7)", "(idx 8)"), "decide"),
        (model.replace("byte 255", "byte 256"), driver, "decide"),
        (model.replace("lean-volume-buttons", "../escape"), driver, "decide"),
        (model.replace("minPacketBytes := ⟨1", "minPacketBytes := ⟨0"), driver, "decide"),
        (setup, driver, "decide"),
        (model, bad_proof, "sorry"),
        (model, axiom, "unexpected axiom lie"),
        (descriptor, reader.replace("byte 6,", "byte 7,"), "decide"),
        (descriptor, wrong, "unsolved goals"),
        (descriptor, extra, "unsolved goals"),
        (impossible, contradictory, "decide"),
        (serial_model, serial_driver.replace("skip := ⟨2", "skip := ⟨1"), "rfl"),
        (serial_model.replace("rxPackets := ⟨4", "rxPackets := ⟨9"), serial_driver, "decide"),
        (channel.replace('"lean-usb-channel"', '"node-stem-too-long"', 1), packet, "decide"),
        (channel.replace("depth := ⟨4", "depth := ⟨17"), packet, "decide"),
        (channel.replace("timeout := ⟨1000", "timeout := ⟨0"), packet, "decide"),
        (channel, packet.replace("skip := ⟨2", "skip := ⟨1"), "rfl"),
        (channel, packet.replace("header := []", "header := [byte 1]"), "rfl"),
        (interrupt, command.replace("⟨⟨7, by decide⟩⟩", "⟨⟨0, by decide⟩⟩"), "decide"),
        (interrupt, command.replace("⟨⟨5, by decide⟩⟩", "⟨⟨16, by decide⟩⟩"), "decide"),
        (interrupt, command.replace(".interrupt", ".bulk", 1), "decide"),
        (interrupt, command.replace("1500", "1501"), "decide"),
        # An exact trace cannot make one address both bulk and interrupt.
        (interrupt.replace("[.interrupt 0x07", "[.bulk 0x07 0 1500 [], .interrupt 0x07"),
         command.replace("[.interrupt", "[.bulk ⟨⟨7, by decide⟩⟩ timeout ⟨[], by decide⟩, .interrupt"),
         "consistentEndpoints"),
    ]
    with TemporaryDirectory(prefix="usb-rejected-") as tmp:
        root = Path(tmp)
        original = model.replace("\n", "\r\n").encode()
        (root / "UsbDevice.lean").write_bytes(original)
        handoff = json.loads(invoke("context", root, "--json"))
        assert original == handoff["model_source"].encode()
        assert handoff["source_sha256"]["UsbDevice.lean"] == hashlib.sha256(original).hexdigest()
        (root / "UsbDevice.lean").write_text(model)
        (root / "UsbDriver.lean").write_text(driver)
        result = invoke("build", root, "--device-sha256", handoff["source_sha256"]["UsbDevice.lean"],
                        "--out", root / "published", expect=2)
        assert "differs" in result and not (root / "published").exists()
        result = invoke("build", root, "--device-sha256", "", "--out", root / "published", expect=2)
        assert "differs" in result and not (root / "published").exists()
        for device, implementation, why in cases:
            (root / "UsbDevice.lean").write_text(device)
            (root / "UsbDriver.lean").write_text(implementation)
            result = invoke("build", root, "--out", root / "published", expect=1)
            assert why in result, (why, result)
            assert not (root / "published").exists()
    print(f"Rejected {len(cases)} invalid USB packages before publication")


def verify_author_guides():
    # Typecheck what is actually handed to an agent, including the delaborated
    # binder names and implicit arguments in the generated API reference.
    with TemporaryDirectory(prefix="usb-guides-") as tmp:
        root = Path(tmp)
        reference = root / "Signatures.lean"
        # Types preserve constructor argument names even for non-dependent fields.
        reference.write_text("import Driver.Agent.Usb\nset_option linter.unusedVariables false\n\n" + "\n".join(
            f"example : {typ} := @{decl}" for decl, typ in sorted(SIGNATURES.items())))
        subprocess.run([os.environ.get("LAKE", "lake"), "env", "lean", "-DwarningAsError=true",
                        reference], cwd=ROOT, check=True)
        for filename, profile in GUIDES.items():
            guide = Path(filename).stem
            text = DESCRIPTIONS[profile]["guide"]
            snippets = re.findall(r"```lean\n(.*?)\n```", text, re.DOTALL)
            assert len(snippets) == (2 if guide == "commands" else 1), guide
            owner = snippets[0] if len(snippets) == 2 else DESCRIPTIONS[profile]["example_model"]
            (root / "UsbDevice.lean").write_text(owner)
            (root / "UsbDriver.lean").write_text(snippets[-1])
            invoke("build", root, "--out", root / guide)
            manifest = json.loads((root / guide / "manifest.json").read_text())
            assert manifest["profile"]["id"] == profile
    print(f"Typechecked {len(SIGNATURES)} public Lean signatures and {len(GUIDES)} author guides")


def main():
    public_catalog()
    assert package("ohci", "ohci-usb", "pci-ohci") == (ROOT / "generated/ohci_usb.c").read_bytes()
    remote = package("volume-buttons", "lean-volume-buttons", "interrupt-input")
    assert (ROOT / "build/rendered/usb_input_reuse.c").read_bytes().startswith(remote)
    descriptor = package("descriptor", "lean-usb-descriptor", "commands")
    assert descriptor == (ROOT / "build/rendered/usb_descriptor.c").read_bytes()
    package("serial", "lean-usb-serial", "serial")
    package("packet-channel", "lean-usb-channel", "packet-channel")
    package("hid-keys", "lean-usb-hid", "hid-keys")
    package("ecm", "lean-usb-ecm", "cdc-ethernet")
    package("tablet", "lean-usb-tablet", "interrupt-input")
    mixed = package("mixed-command", "lean-usb-bulk-fixture", "commands")
    assert mixed == (ROOT / "build/rendered/usb_command_reuse.c").read_bytes()
    package("bulk-loopback", "lean-usb-bulk-loopback", "commands")
    package("interrupt-command", "lean-usb-interrupt", "commands")
    verify_author_guides()
    rejected_packages()


if __name__ == "__main__":
    main()
