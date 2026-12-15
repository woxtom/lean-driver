# SPDX-License-Identifier: GPL-2.0-only
import json
import os
import subprocess
import sys


def qmp_command(qemu, command, **arguments):
    request = {"execute": command, "arguments": arguments}
    qemu.stdin.write(json.dumps(request).encode() + b"\n")
    qemu.stdin.flush()
    for line in qemu.stdout:
        reply = json.loads(line)
        if "return" in reply:
            return reply["return"]
        if "error" in reply:
            raise RuntimeError(f"QMP {command}: {reply['error']}")
    raise RuntimeError(f"QEMU exited during QMP {command}")


def select_pointer(qemu, absolute):
    devices = [d for d in qmp_command(qemu, "query-mice") if d["absolute"] == absolute]
    if len(devices) != 1:
        raise RuntimeError(f"Unexpected pointer selection {devices!r}")
    if not devices[0]["current"]:
        qmp_command(qemu, "human-monitor-command",
                    **{"command-line": f"mouse_set {devices[0]['index']}"})


def inject_tablet(qemu, down):
    select_pointer(qemu, True)
    x, y = (0x1234, 0x2345) if down else (0x2468, 0x468A)
    events = [
        {"type": "abs", "data": {"axis": "x", "value": x}},
        {"type": "abs", "data": {"axis": "y", "value": y}},
        {"type": "btn", "data": {"button": "left", "down": down}},
        {"type": "btn", "data": {"button": "wheel-up" if down else "wheel-down", "down": True}},
    ]
    qmp_command(qemu, "input-send-event", events=events)


def inject_mouse(qemu, x, y, down):
    select_pointer(qemu, False)
    events = [
        {"type": "rel", "data": {"axis": "x", "value": x}},
        {"type": "rel", "data": {"axis": "y", "value": y}},
    ]
    events.extend(
        {"type": "btn", "data": {"button": button, "down": down}}
        for button in ("left", "right", "middle")
    )
    qmp_command(qemu, "input-send-event", events=events)


def inject_keys(qemu, keys, down):
    qmp_command(qemu, "input-send-event", events=[
        {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": key}}}
        for key in keys
    ])


def boot(command):
    # Give QMP stdio and forward the separate guest serial stream to the log.
    # Injection waits for evdev to open and each prior frame to be consumed.
    read_fd, write_fd = os.pipe()
    with os.fdopen(read_fd, "rb") as serial, os.fdopen(write_fd, "wb") as writer:
        with subprocess.Popen(
            [*command, "-qmp", "stdio", "-serial", f"file:/proc/self/fd/{write_fd}",
             "-serial", "null"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, pass_fds=(write_fd,),
        ) as qemu:
            writer.close()
            try:
                if "QMP" not in json.loads(qemu.stdout.readline() or b"{}"):
                    raise RuntimeError("QEMU failed to start its QMP monitor")
                qmp_command(qemu, "qmp_capabilities")
                for line in serial:
                    sys.stdout.buffer.write(line)
                    sys.stdout.buffer.flush()
                    marker = line.rstrip(b"\r\n")
                    if marker == b"lean-usb-tablet: ready for press":
                        inject_tablet(qemu, True)
                    elif marker == b"lean-usb-tablet: ready for release":
                        inject_tablet(qemu, False)
                    elif marker == b"lean-usb-mouse: ready for motion and press":
                        inject_mouse(qemu, 19, -11, True)
                    elif marker == b"lean-usb-mouse: ready for motion and release":
                        inject_mouse(qemu, -7, 13, False)
                    elif marker == b"lean-usb-hid: ready for A press":
                        inject_keys(qemu, ["a"], True)
                    elif marker == b"lean-usb-hid: ready for A release":
                        inject_keys(qemu, ["a"], False)
                    elif marker == b"lean-usb-hid: ready for C and B press":
                        inject_keys(qemu, ["c", "b"], True)
                    elif marker == b"lean-usb-hid: ready for C and B release":
                        inject_keys(qemu, ["c", "b"], False)
                return qemu.wait()
            except (OSError, ValueError, RuntimeError) as error:
                qemu.kill()
                print(f"USB mouse QEMU test: {error}", file=sys.stderr)
                return 1


if __name__ == "__main__":
    sys.exit(boot(sys.argv[1:]))
