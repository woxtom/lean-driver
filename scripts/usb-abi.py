#!/usr/bin/env python3
"""Index USB userspace ABI documentation without accessing a running kernel."""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass, field
import difflib
import fnmatch
import json
from pathlib import Path
import re
import sys


LINUX_VERSION = "7.1.8"
DEFAULT_INVENTORY = Path(__file__).resolve().parents[1] / "docs/usb/abi" / f"linux-{LINUX_VERSION}.json"
ABI_STATUSES = ("stable", "testing", "obsolete", "removed")
KINDS = ("path", "attribute", "event", "parameter", "uapi")

# Include all What entries in these USB and connector subsystem documents.
DOCUMENTS = {
    "host": (
        "sysfs-bus-usb", "sysfs-bus-pci-drivers-ehci_hcd", "sysfs-bus-pci-drivers-xhci_hcd",
        "sysfs-class-led-trigger-usbport", "sysfs-driver-eud", "usb-uevent",
    ),
    "host-class": (
        "sysfs-bus-usb-devices-usbsevseg", "sysfs-bus-usb-lvstest", "sysfs-class-net-cdc_ncm",
        "sysfs-class-net-peak_usb", "sysfs-class-net-qmi", "sysfs-driver-usb-usbtmc",
        "sysfs-driver-hid-appletb-kbd", "sysfs-driver-hid-corsair", "sysfs-driver-hid-corsair-void",
        "sysfs-driver-hid-logitech-hidpp", "sysfs-driver-hid-logitech-lg4ff",
        "sysfs-driver-hid-ntrig", "sysfs-driver-hid-prodikeys", "sysfs-driver-hid-srws1",
    ),
    "gadget": ("configfs-usb-gadget*", "sysfs-class-udc", "sysfs-devices-platform-_UDC_-gadget"),
    "type-c-pd": (
        "sysfs-bus-typec", "sysfs-class-typec", "sysfs-class-usb_power_delivery",
        "sysfs-driver-typec-displayport", "sysfs-driver-ucsi-ccg",
    ),
    "role": (
        "sysfs-class-extcon", "sysfs-class-usb_role", "sysfs-bus-i2c-devices-fsa9480",
        "sysfs-platform-chipidea-usb-otg", "sysfs-platform-chipidea-usb2",
        "sysfs-platform-phy-rcar-gen3-usb2", "sysfs-platform-renesas_usb3",
        "sysfs-platform-tahvo-usb", "sysfs-platform-twl4030-usb",
    ),
    "power": ("sysfs-bus-platform-onboard-usb-dev", "usb-charger-uevent"),
    "usb4": ("sysfs-bus-thunderbolt", "sysfs-platform-intel-wmi-thunderbolt"),
    "usbip": ("sysfs-platform-usbip-vudc",),
}

# Document-specific selectors for entries shared with other Linux subsystems.
SHARED_DOCUMENTS = {
    "sysfs-class-power": ("power", {
        "type", "current_max", "voltage_max", "voltage_min", "voltage_now", "input_current_limit",
        "input_voltage_limit", "input_power_limit", "online", "usb_type",
    }),
    "sysfs-class-power-rt9471": ("power", {"port_detect_enable"}),
    "sysfs-class-power-twl4030": ("power", {"twl4030_usb/mode"}),
    "sysfs-devices-power": ("power", {
        "wakeup", "control", "autosuspend_delay_ms", "runtime_status", "runtime_active_time",
        "runtime_suspended_time",
    }),
    "sysfs-class-chromeos": ("type-c-pd", {"usbpdmuxinfo"}),
    "sysfs-class-net": ("host-class", {"address", "carrier", "ifindex", "mtu", "operstate"}),
    "sysfs-class-net-statistics": ("host-class", {"rx_errors", "tx_dropped"}),
    "sysfs-devices-removable": ("host", {"removable"}),
    "sysfs-driver-hid": ("host-class", {"hidraw<num>/device/report_descriptor", "hidraw<num>/device/country"}),
    "sysfs-driver-wacom": ("host-class", {
        "wacom_led/led", "wacom_led/status0_luminance", "wacom_led/status1_luminance",
        "wacom_led/status_led0_select", "wacom_led/status_led1_select", "wacom_led/buttons_luminance",
        "wacom_led/button<n>_rawimg", "wacom_remote/unpair_remote",
    }),
    "sysfs-module": ("host", {"ehci_hcd/drivers/.../uframe_periodic_max"}),
    "sysfs-uevent": ("host", {"uevent"}),
}
POWER_COMPONENT = r"usb_(?:c_power_priority|charge|charging|rapid_charge|sleep_charge|sleep_music|three)|usbphy_rst"
NAMESPACES = {
    "host": r"^/sys/bus/(?:usb|usb-serial)(?:/|$)|^/dev/bus/usb(?:/|$)",
    "gadget": r"^/(?:sys/kernel/)?config/usb-gadget(?:/|$)|^/sys/class/udc(?:/|$)",
    "type-c-pd": r"^/sys/(?:class/typec|class/usb_power_delivery|bus/typec)(?:/|$)",
    "role": r"^/sys/class/usb_role(?:/|$)",
    "power": rf"/(?:{POWER_COMPONENT})$",
    "usb4": r"^/sys/bus/thunderbolt(?:/|$)",
    "monitor": r"^/sys/kernel/debug/usb(?:/|$)|^/dev/usbmon",
}

# Each entry names a search term, a kernel-relative source, a source anchor, and optional metadata.
# These references are outside Documentation/ABI and have no ABI directory status.
USB_SYSFS = ["defined(CONFIG_SYSFS)", "IS_ENABLED(CONFIG_USB)"]
REFERENCES = (
    ("host", "path", "/dev/bus/usb/BBB/DDD", "Documentation/driver-api/usb/usb.rst", "^/dev/bus/usb/BBB/DDD$"),
    ("host", "uapi", "USBDEVFS_*", "include/uapi/linux/usbdevice_fs.h", r"^#define\s+USBDEVFS_SUBMITURB\s"),
    ("host", "path", "/sys/bus/usb/drivers_probe", "Documentation/usb/authorization.rst", r"/sys/bus/usb/drivers_probe"),
    ("host", "path", "/sys/bus/usb/drivers_probe", "drivers/base/bus.c", r"^static BUS_ATTR_WO\(drivers_probe\);",
     {"access": "write-only", "conditions": USB_SYSFS}),
    ("host", "path", "/sys/bus/usb/drivers_autoprobe", "drivers/base/bus.c", r"^static BUS_ATTR_RW\(drivers_autoprobe\);",
     {"access": "read-write", "conditions": USB_SYSFS}),
    ("host", "path", "/sys/bus/usb/drivers/<driver>/bind", "drivers/base/bus.c",
     r"^static DRIVER_ATTR_IGNORE_LOCKDEP\(bind, 0200, NULL, bind_store\);",
     {"access": "write-only", "conditions": USB_SYSFS}),
    ("host", "path", "/sys/bus/usb/drivers/<driver>/unbind", "drivers/base/bus.c",
     r"^static DRIVER_ATTR_IGNORE_LOCKDEP\(unbind, 0200, NULL, unbind_store\);",
     {"access": "write-only", "conditions": USB_SYSFS}),
    ("host", "path", "/sys/bus/usb/devices/usbX/authorized_default", "Documentation/usb/authorization.rst", r"/usbX/authorized_default"),
    ("power", "path", "/sys/module/usbcore/parameters/autosuspend", "Documentation/driver-api/usb/power-management.rst", "/sys/module/usbcore/parameters/autosuspend"),
    ("monitor", "path", "/sys/kernel/debug/usb/devices", "Documentation/driver-api/usb/usb.rst", "^/sys/kernel/debug/usb/devices$"),
    ("monitor", "path", "/dev/usbmonN", "Documentation/usb/usbmon.rst", "character device is usually called /dev/usbmonN"),
    ("monitor", "path", "/sys/kernel/debug/usb/usbmon/<bus>u", "Documentation/usb/usbmon.rst", r"cat /sys/kernel/debug/usb/usbmon/3u"),
    ("monitor", "path", "/sys/kernel/debug/usb/usbmon/<bus>t", "Documentation/usb/usbmon.rst", "0s  0u  1s  1t  1u"),
    ("monitor", "path", "/sys/kernel/debug/usb/usbmon/<bus>s", "Documentation/usb/usbmon.rst", "0s  0u  1s  1t  1u"),
    ("monitor", "uapi", "MON_IOC*", "Documentation/usb/usbmon.rst", "ioctl calls are available, with MON_IOC_MAGIC"),
    ("monitor", "path", "<tracefs-mount>/events/dwc3/enable", "Documentation/driver-api/usb/dwc3.rst", "/t/events/dwc3/enable"),
    ("monitor", "path", "<debugfs-mount>/<dwc3>/regdump", "Documentation/driver-api/usb/dwc3.rst", r"/d/\*dwc3\*/regdump"),
    ("monitor", "path", "<debugfs-mount>/<dwc3>/link_state", "Documentation/driver-api/usb/dwc3.rst", r"^``link_state``$"),
    ("monitor", "path", "<debugfs-mount>/<dwc3>/testmode", "Documentation/driver-api/usb/dwc3.rst", r"^``testmode``$"),
    ("monitor", "path", "/dev/ttyDBC<N>", "Documentation/driver-api/usb/usb3-debug-port.rst", r"/dev/ttyDBC0 created"),
    ("role", "path", "/sys/kernel/debug/<ci_hdrc>/otg", "Documentation/usb/chipidea.rst", r"/sys/kernel/debug/ci_hdrc\.0/otg"),
    ("role", "path", "/sys/kernel/debug/<ci_hdrc>/registers", "Documentation/usb/chipidea.rst", r"/sys/kernel/debug/ci_hdrc\.0/registers"),
    ("gadget", "path", "<configfs-mount>/usb_gadget/<gadget>", "Documentation/usb/gadget_configfs.rst", r"\$CONFIGFS_HOME/usb_gadget/<gadget name>"),
    ("gadget", "path", "<functionfs-mount>/ep0", "Documentation/usb/functionfs.rst", r"\bep0\b"),
    ("gadget", "path", "<functionfs-mount>/ep<N>", "Documentation/usb/functionfs.rst", r"\bep1\b"),
    ("gadget", "uapi", "FUNCTIONFS_*", "include/uapi/linux/usb/functionfs.h", r"^\s+FUNCTIONFS_DESCRIPTORS_MAGIC\s*="),
    ("gadget", "uapi", "GADGETFS_*", "include/uapi/linux/usb/gadgetfs.h", r"^#define\s+GADGETFS_FIFO_STATUS\s"),
    ("gadget", "path", "/dev/raw-gadget", "Documentation/usb/raw-gadget.rst", "/dev/raw-gadget"),
    ("gadget", "uapi", "USB_RAW_IOCTL_*", "include/uapi/linux/usb/raw_gadget.h", r"^#define\s+USB_RAW_IOCTL_RUN\s"),
    ("gadget", "path", "/dev/hidgX", "Documentation/usb/gadget_hid.rst", "/dev/hidgX"),
    ("gadget", "path", "/dev/g_printer", "Documentation/usb/gadget_printer.rst", "/dev/g_printer"),
    ("gadget", "uapi", "UVCIOC_SEND_RESPONSE", "include/uapi/linux/usb/g_uvc.h", "UVCIOC_SEND_RESPONSE"),
    ("gadget", "path", "/dev/ttyGS<N>", "Documentation/usb/gadget_serial.rst", "/dev/ttyGS0 node"),
    ("host-class", "path", "/dev/ttyACM<N>", "Documentation/usb/gadget_serial.rst", "/dev/ttyACM0"),
    ("host-class", "path", "/dev/ttyUSB<N>", "Documentation/usb/usb-serial.rst", "/dev/ttyUSB0"),
    ("host-class", "path", "/dev/usb/usbtmc<N>", "Documentation/admin-guide/devices.txt", "/dev/usb/usbtmc1\t"),
    ("host-class", "path", "/dev/usb/hiddev<N>", "Documentation/admin-guide/devices.txt", "/dev/usb/hiddev0\t"),
    ("host-class", "path", "/dev/hidraw<N>", "Documentation/hid/hidraw.rst", r"/dev/hidraw0\b"),
    ("host-class", "path", "/dev/usb/lp<N>", "Documentation/usb/gadget-testing.rst", r"/dev/usb/lp0 should appear"),
    ("host-class", "path", "/dev/cdc-wdm<N>", "drivers/usb/class/cdc-wdm.c", r'^\s*\.name\s*=\s*"cdc-wdm%d",',
     {"conditions": ["IS_ENABLED(CONFIG_USB_WDM)"]}),
    ("host-class", "path", "/dev/input/event<N>", "Documentation/admin-guide/devices.txt", "/dev/input/event0\t"),
    ("host-class", "uapi", "EVIOCGABS", "include/uapi/linux/input.h", r"^#define\s+EVIOCGABS\("),
    ("host-class", "uapi", "input_event", "include/uapi/linux/input.h", r"^struct input_event \{"),
    ("host-class", "uapi", "TCGETS", "include/uapi/asm-generic/ioctls.h", r"^#define\s+TCGETS\s"),
    ("host-class", "uapi", "TCSETS", "include/uapi/asm-generic/ioctls.h", r"^#define\s+TCSETS\s"),
    ("host-class", "uapi", "AF_PACKET", "Documentation/networking/packet_mmap.rst", r"Non PACKET_MMAP capture process \(plain AF_PACKET\)"),
    ("host-class", "uapi", "sockaddr_ll", "include/uapi/linux/if_packet.h", r"^struct sockaddr_ll \{"),
    ("host-class", "uapi", "PACKET_IGNORE_OUTGOING", "include/uapi/linux/if_packet.h", r"^#define\s+PACKET_IGNORE_OUTGOING\s"),
    ("host-class", "uapi", "HIDIOC*", "include/uapi/linux/hidraw.h", r"^#define\s+HIDIOCGRDESCSIZE\s"),
    ("host-class", "uapi", "UVCIOC_CTRL_MAP", "Documentation/userspace-api/media/drivers/uvcvideo.rst", "^UVCIOC_CTRL_MAP - "),
    ("host-class", "uapi", "UVCIOC_CTRL_QUERY", "Documentation/userspace-api/media/drivers/uvcvideo.rst", "^UVCIOC_CTRL_QUERY - "),
    ("host-class", "uapi", "UVCIOC_CTRL_MAP", "include/uapi/linux/uvcvideo.h", r"^#define\s+UVCIOC_CTRL_MAP\s"),
    ("host-class", "uapi", "UVCIOC_CTRL_QUERY", "include/uapi/linux/uvcvideo.h", r"^#define\s+UVCIOC_CTRL_QUERY\s"),
    ("host-class", "uapi", "uvc_meta_buf", "include/uapi/linux/uvcvideo.h", r"^struct uvc_meta_buf \{"),
    ("host-class", "uapi", "LPABORT", "include/uapi/linux/lp.h", r"^#define\s+LPABORT\s"),
    ("host-class", "uapi", "LPGETSTATUS", "include/uapi/linux/lp.h", r"^#define\s+LPGETSTATUS\s"),
    ("host-class", "uapi", "LPABORT", "drivers/usb/class/usblp.c", r"^\s+case LPABORT:"),
    ("host-class", "uapi", "LPGETSTATUS", "drivers/usb/class/usblp.c", r"^\s+case LPGETSTATUS:"),
    ("host-class", "uapi", "USBTMC_IOCTL_*", "include/uapi/linux/usb/tmc.h", r"^#define\s+USBTMC_IOCTL_"),
    ("host-class", "uapi", "IOCTL_WDM_MAX_COMMAND", "include/uapi/linux/usb/cdc-wdm.h", r"^#define\s+IOCTL_WDM_MAX_COMMAND\s"),
    ("usbip", "uapi", "USB/IP protocol", "Documentation/usb/usbip_protocol.rst", "USB/IP protocol"),
)

NETDEV_IOCTLS = ("SIOCGIFNAME", "SIOCGIFFLAGS", "SIOCSIFFLAGS", "SIOCGIFMTU", "SIOCSIFMTU",
                 "SIOCGIFHWADDR", "SIOCGIFINDEX")

EVENT_KEYS = {
    "usb-uevent": ("ERROR=DEAD",),
    "usb-charger-uevent": ("USB_CHARGER_STATE", "USB_CHARGER_TYPE"),
}

# Uevent producers and the keys they emit, as spelled in the implementation.
SOURCE_EVENTS = (
    ("host", "usb_uevent", "drivers/usb/core/driver.c", ("PRODUCT", "TYPE")),
    ("host", "usb_dev_uevent", "drivers/usb/core/usb.c", ("BUSNUM", "DEVNUM")),
    ("host", "usb_if_uevent", "drivers/usb/core/message.c", ("INTERFACE", "MODALIAS")),
    ("gadget", "usb_udc_uevent", "drivers/usb/gadget/udc/core.c", ("USB_UDC_NAME", "USB_UDC_DRIVER")),
    ("role", "usb_role_switch_uevent", "drivers/usb/roles/class.c", ("USB_ROLE_SWITCH",)),
    ("role", "ulpi_uevent", "drivers/usb/common/ulpi.c", ("MODALIAS",)),
    ("type-c-pd", "typec_uevent", "drivers/usb/typec/class.c", ("TYPEC_PORT",)),
    ("type-c-pd", "typec_uevent", "drivers/usb/typec/bus.c", ("SVID", "MODE", "MODALIAS")),
    ("usb4", "tb_switch_uevent", "drivers/thunderbolt/switch.c", ("USB4_VERSION", "USB4_TYPE")),
    ("usb4", "tb_service_uevent", "drivers/thunderbolt/xdomain.c", ("MODALIAS",)),
)

# Track only implementations of userspace data and ioctls, including the
# constants needed by the selected declarations.
PRINTER_COMMANDS = (
    "GET_DEVICE_ID", "GET_PROTOCOLS", "SET_PROTOCOL", "HP_SET_CHANNEL",
    "GET_BUS_ADDRESS", "GET_VID_PID", "SOFT_RESET",
)
USBMON_COMPAT = ("MON_IOCX_GET32", "MON_IOCX_MFETCH32", "MON_IOCX_GETX32", "mon_bin_get32", "mon_bin_mfetch32")
SOURCE_UAPI = (
    ("monitor", "drivers/usb/mon/mon_bin.c", (
        "SETUP_LEN", "MON_IOC_MAGIC", "MON_IOCQ_URB_LEN", "MON_IOCG_STATS", "MON_IOCT_RING_SIZE",
        "MON_IOCQ_RING_SIZE", "MON_IOCX_GET", "MON_IOCX_MFETCH", "MON_IOCH_MFLUSH", "MON_IOCX_GETX",
        "mon_bin_hdr", "mon_bin_isodesc", "mon_bin_stats", "mon_bin_get", "mon_bin_mfetch",
        "PKT_SZ_API0", "PKT_SZ_API1",
    ) + USBMON_COMPAT),
    ("host-class", "drivers/usb/class/usblp.c",
     tuple(prefix + command for command in PRINTER_COMMANDS for prefix in ("IOCNR_", "LPIOC_"))),
)
SOURCE_DECLARATION = re.compile(r"^#define\s+(\w+)\b|^struct\s+(\w+)\s*\{$")

USB_CORE_PARAMETERS = {
    "devio.c": {"usbfs_snoop", "usbfs_snoop_max", "usbfs_memory_mb"},
    "hcd.c": {"authorized_default"},
    "hub.c": {"blinkenlights", "initial_descriptor_timeout", "old_scheme_first", "use_both_schemes"},
    "quirks.c": {"quirks"},
    "usb.c": {"autosuspend", "nousb"},
}
PARAMETER_DECLARATION = re.compile(r"^(?:module_param(?:_named)?|device_param_cb)\((\w+),.*,\s*([^,]+)\);$")
PARAMETER_ACCESS = {
    "0444": "read-only", "S_IRUGO": "read-only",
    "0644": "read-write", "S_IRUGO|S_IWUSR": "read-write",
}

GADGET_FUNCTIONS = (
    ("f_acm.c", "acm.<instance>", "USB_F_ACM", "f_acm_", {"console"}),
    ("f_serial.c", "gser.<instance>", "USB_F_SERIAL", "f_serial_", {"console"}),
    ("f_hid.c", "hid.<instance>", "USB_F_HID", "f_hid_opts_", {"dev", "interval"}),
    ("f_ncm.c", "ncm.<instance>", "USB_F_NCM", "ncm_opts_", {"max_segment_size"}),
    ("f_mass_storage.c", "mass_storage.<instance>/lun.<N>", "USB_F_MASS_STORAGE", "fsg_lun_opts_", {"inquiry_string"}),
    ("f_loopback.c", "Loopback.<instance>", "USB_F_SS_LB", "f_lb_opts_", {"bulk_buflen"}),
    ("f_sourcesink.c", "SourceSink.<instance>", "USB_F_SS_LB", "f_ss_opts_", {"bulk_buflen", "bulk_maxburst"}),
)
CONFIGFS_DECLARATION = re.compile(r"^CONFIGFS_ATTR(_RO|_WO)?\((\w+),\s*(\w+)\);$")

LABEL = re.compile(r"^(What|Date|KernelVersion|Contact|Description|Users|Access):\s*(.*)$")
MODE_TEXT = r"read[- /]?only|write[- /]?only|read[- /]write|RO|WO|RW"
PROSE_MODE = re.compile(
    rf"(?:^\(({MODE_TEXT})\)|^(read[- ]only) status\b|"
    rf"\b(?:this file|the files|this node|this attribute) (?:is|are) ({MODE_TEXT})\b|"
    rf"\b(?:this is a|this attribute provides) ({MODE_TEXT}) (?:node|file|access)\b)",
    re.IGNORECASE,
)
GROUP_MODE = re.compile(
    rf"^All attributes (?:are )?({MODE_TEXT})(?:,? except ([A-Za-z0-9_, ]+?)(?:, which is ({MODE_TEXT}))?)?:$",
    re.IGNORECASE,
)
SINGLE_ATTRIBUTE = re.compile(rf"\bone ({MODE_TEXT}) attribute: ([A-Za-z0-9_]+)\.$", re.IGNORECASE)
ROW_MODE = re.compile(rf"^(?:This )?({MODE_TEXT}) (?:file|attribute)\b|\b(read-only|write-only|read/write)$", re.IGNORECASE)
TABLE_RULE = re.compile(r"^(\s*)={3,}\s+={3,}\s*$")
TABLE_ROW = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)[ \t]+(\S.*)$")
LIST_ITEM = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)(?:\s+-\s+\S.*)?$")


@dataclass
class Block:
    names: list[tuple[int, str]] = field(default_factory=list)
    metadata: dict[str, str] = field(default_factory=dict)
    description: list[tuple[int, str]] = field(default_factory=list)
    access: tuple[int, str] | None = None


def blocks(lines):
    """Group contiguous What alternatives with their shared metadata and description."""
    block = Block()
    label = ""
    for number, raw in enumerate(lines, 1):
        match = LABEL.match(raw)
        line = raw.strip()
        if match:
            tag, value = match.groups()
            if tag == "What":
                if block.names and (label != "What" or block.metadata):
                    yield block
                    block = Block()
                block.names.append((number, value.strip().rstrip(",")))
            elif tag in {"Date", "KernelVersion"}:
                block.metadata[{"Date": "date", "KernelVersion": "kernel_version"}[tag]] = value.strip()
            elif tag == "Description" and value:
                block.description.append((number, value))
            elif tag == "Access" and re.fullmatch(MODE_TEXT, value.strip(), re.IGNORECASE):
                block.access = (number, mode(value.strip()))
            label = tag
        elif label == "What" and raw[:1].isspace() and line.startswith("/"):
            block.names.append((number, line.rstrip(",")))
        elif label == "Description":
            block.description.append((number, raw))
    if block.names:
        yield block


def mode(value):
    compact = re.sub(r"[-/ ]", "", value.casefold())
    return {
        "ro": "read-only", "readonly": "read-only", "wo": "write-only", "writeonly": "write-only",
        "rw": "read-write", "readwrite": "read-write",
    }[compact]


def prose_access(block):
    if block.access:
        return block.access
    for number, line in block.description:
        match = PROSE_MODE.search(line.strip())
        if match:
            return number, mode(next(value for value in match.groups() if value))
    return None


def configfs_attributes(block, basename):
    """Read the gadget ABI's simple attribute tables and its few list formats."""
    indent = None
    group_access = None
    exceptions = {}
    in_list = False
    active = None
    rows = []
    for index, (number, raw) in enumerate(block.description):
        line = raw.strip()
        if not line:
            continue
        if line.startswith("All attributes ") and not line.endswith(":") and index + 1 < len(block.description):
            following = block.description[index + 1][1].strip()
            if following.startswith("except "):
                line = f"{line} {following}"
        if match := GROUP_MODE.fullmatch(line):
            group_access = (number, mode(match[1]))
            if match[2]:
                exception_access = (number, mode(match[3])) if match[3] else None
                exceptions = {name: exception_access for name in re.split(r",\s*|\s+and\s+", match[2])}
        elif match := SINGLE_ATTRIBUTE.search(line):
            rows.append((number, match[2], (number, mode(match[1]))))
        elif match := TABLE_RULE.fullmatch(raw):
            indent = match[1] if indent is None else None
            active = None
        elif indent is not None:
            if raw.startswith(indent) and (match := TABLE_ROW.fullmatch(raw[len(indent):].rstrip())):
                active = [number, match[1], exceptions.get(match[1], group_access)]
                rows.append(active)
                line = match[2]
            if active and (match := ROW_MODE.search(line)):
                active[2] = (number, mode(match[1] or match[2]))
        elif basename in {"configfs-usb-gadget-ecm", "configfs-usb-gadget-ncm", "configfs-usb-gadget-uac1_legacy"}:
            if line == "The attributes:":
                in_list = True
            elif in_list and (match := LIST_ITEM.fullmatch(line)):
                rows.append((number, match[1], None))
    return rows


def area_for(basename, name):
    for area, patterns in DOCUMENTS.items():
        if any(fnmatch.fnmatchcase(basename, pattern) for pattern in patterns):
            return area
    if basename in SHARED_DOCUMENTS:
        area, suffixes = SHARED_DOCUMENTS[basename]
        if any(name.endswith("/" + suffix) for suffix in suffixes):
            return area
    for area, pattern in NAMESPACES.items():
        if re.search(pattern, name):
            return "host-class" if basename.startswith("sysfs-driver-hid") else area
    return None


def add_access(entry, access):
    if access:
        entry["access_line"], entry["access"] = access


def documented_entries(root):
    for status in ABI_STATUSES:
        for source in sorted((root / "Documentation/ABI" / status).rglob("*")):
            if not source.is_file():
                continue
            for block in blocks(source.read_text(encoding="utf-8").splitlines()):
                for number, name in block.names:
                    area = area_for(source.name, name)
                    if area is None:
                        continue
                    event = source.name in EVENT_KEYS
                    if not (event or name.startswith("/")):
                        raise ValueError(f"Unrecognized USB ABI label {source}:{number}: {name}")
                    entry = {
                        "name": source.name if event else name, "kind": "event" if event else "path",
                        "area": area, "status": status, "source": source.relative_to(root).as_posix(), "line": number,
                        **block.metadata,
                    }
                    if event:
                        entry["keys"] = EVENT_KEYS[source.name]
                    add_access(entry, prose_access(block))
                    yield entry
                    if name.startswith("/config/usb-gadget"):
                        for row, attribute, access in configfs_attributes(block, source.name):
                            child = {**entry, "name": name.rstrip("/") + "/" + attribute, "kind": "attribute", "line": row,
                                     "parent_line": number}
                            child.pop("access", None)
                            child.pop("access_line", None)
                            add_access(child, access)
                            yield child


def source_events(read_lines):
    for area, name, source, keys in SOURCE_EVENTS:
        lines = read_lines(source)
        declaration = f"static int {name}("
        start = next((index for index, text in enumerate(lines) if text.startswith(declaration)), None)
        if start is None:
            raise ValueError(f"Missing USB uevent producer {name} in {source}")
        stop = lines.index("}", start + 1)
        key_lines = {}
        for key in keys:
            candidates = [index + 1 for index in range(start, stop) if f'"{key}=' in lines[index]]
            if len(candidates) != 1:
                raise ValueError(f"Expected one USB uevent key {key} in {source}:{start + 1}")
            key_lines[key] = candidates[0]
        yield {"name": name, "kind": "event", "area": area, "status": "reference", "source": source,
               "line": min(key_lines.values()), "keys": keys, "key_lines": key_lines}


def source_uapi(read_lines):
    for area, source, names in SOURCE_UAPI:
        lines = read_lines(source)
        missing = set(names)
        for index, text in enumerate(lines):
            match = SOURCE_DECLARATION.match(text)
            if not match or (name := match[1] or match[2]) not in names:
                continue
            if name not in missing:
                raise ValueError(f"Duplicate USB UAPI definition {name} in {source}:{index + 1}")
            end = lines.index("};", index + 1) if match[2] else index
            entry = {"name": name, "kind": "uapi", "area": area, "status": "reference", "source": source,
                     "line": index + 1, "definition": "\n".join(lines[index:end + 1])}
            if name in USBMON_COMPAT:
                entry["conditions"] = ["defined(CONFIG_COMPAT)"]
            missing.remove(name)
            yield entry
        if missing:
            raise ValueError(f"Missing USB UAPI definitions in {source}: {', '.join(sorted(missing))}")


def find_line(read_lines, source, anchor):
    line = next((number for number, text in enumerate(read_lines(source), 1) if re.search(anchor, text)), None)
    if line is None:
        raise ValueError(f"Missing USB ABI anchor in {source}: {anchor}")
    return line


def usb_core_parameters(read_lines):
    parameter_doc = "Documentation/admin-guide/kernel-parameters.txt"
    for filename, names in USB_CORE_PARAMETERS.items():
        source = f"drivers/usb/core/{filename}"
        missing = set(names)
        for number, text in enumerate(read_lines(source), 1):
            match = PARAMETER_DECLARATION.fullmatch(text)
            if not match or match[1] not in missing:
                continue
            name = match[1]
            missing.remove(name)
            conditions = ["IS_ENABLED(CONFIG_USB)"]
            if name == "autosuspend":
                conditions.append("defined(CONFIG_PM)")
            area = "power" if name == "autosuspend" else "host"
            option = f"usbcore.{name}"
            anchor = rf"^\s+{re.escape(option)}(?:=|\s|$)"
            yield {"name": option, "kind": "parameter", "area": area, "status": "reference",
                   "source": parameter_doc, "line": find_line(read_lines, parameter_doc, anchor),
                   "conditions": conditions}
            access = PARAMETER_ACCESS[re.sub(r"\s+", "", match[2])]
            yield {"name": f"/sys/module/usbcore/parameters/{name}", "kind": "path",
                   "area": area, "status": "reference", "source": source, "line": number,
                   "access": access, "access_line": number, "definition": text,
                   "conditions": [*conditions, "defined(CONFIG_SYSFS)"]}
        if missing:
            raise ValueError(f"Missing USB core parameters in {source}: {', '.join(sorted(missing))}")


def source_configfs_attributes(read_lines):
    for filename, path, config, prefix, names in GADGET_FUNCTIONS:
        source = f"drivers/usb/gadget/function/{filename}"
        missing = set(names)
        for number, text in enumerate(read_lines(source), 1):
            match = CONFIGFS_DECLARATION.fullmatch(text)
            if not match or match[2] != prefix or match[3] not in missing:
                continue
            name = match[3]
            missing.remove(name)
            find_line(read_lines, source, rf"^\s*&{prefix}attr_{name},\s*$")
            conditions = ["IS_ENABLED(CONFIG_USB_CONFIGFS)", f"IS_ENABLED(CONFIG_{config})"]
            if name == "console":
                conditions.append("defined(CONFIG_U_SERIAL_CONSOLE)")
            access = {"_RO": "read-only", "_WO": "write-only", None: "read-write"}[match[1]]
            yield {"name": f"<configfs-mount>/usb_gadget/<gadget>/functions/{path}/{name}", "kind": "attribute",
                   "area": "gadget", "status": "reference", "source": source, "line": number,
                   "access": access, "access_line": number, "definition": text, "conditions": conditions}
        if missing:
            raise ValueError(f"Missing USB configfs attributes in {source}: {', '.join(sorted(missing))}")


def reference_entries(root):
    sources = {}

    def read_lines(source):
        if source not in sources:
            sources[source] = (root / source).read_text(encoding="utf-8").splitlines()
        return sources[source]

    for area, kind, name, source, anchor, *metadata in REFERENCES:
        line = find_line(read_lines, source, anchor)
        entry = {"name": name, "kind": kind, "area": area, "status": "reference", "source": source, "line": line}
        if metadata:
            entry.update(metadata[0])
            if "access" in entry:
                entry["access_line"] = line
        yield entry
    source = "include/uapi/linux/sockios.h"
    for name in NETDEV_IOCTLS:
        line = find_line(read_lines, source, rf"^#define\s+{name}\s")
        yield {"name": name, "kind": "uapi", "area": "host-class", "status": "reference",
               "source": source, "line": line}
    source = "Documentation/usb/usbmon.rst"
    for number, raw in enumerate(read_lines(source), 1):
        if match := re.match(r"^\s+(MON_IOC[A-Z_]+), defined as", raw):
            yield {"name": match[1], "kind": "uapi", "area": "monitor", "status": "reference",
                   "source": source, "line": number}
    yield from source_events(read_lines)
    yield from source_uapi(read_lines)
    yield from usb_core_parameters(read_lines)
    yield from source_configfs_attributes(read_lines)


def build_inventory(root):
    makefile = (root / "Makefile").read_text(encoding="utf-8")
    fields = dict(re.findall(r"^(VERSION|PATCHLEVEL|SUBLEVEL|EXTRAVERSION)\s*=([^\n]*)$", makefile, re.MULTILINE))
    version = ".".join(fields.get(name, "").strip() for name in ("VERSION", "PATCHLEVEL", "SUBLEVEL"))
    version += fields.get("EXTRAVERSION", "").strip()
    if version != LINUX_VERSION:
        raise ValueError(f"Expected Linux {LINUX_VERSION}, found {version!r} in {root / 'Makefile'}")
    for status in ABI_STATUSES:
        if not (root / "Documentation/ABI" / status).is_dir():
            raise ValueError(f"Missing Documentation/ABI/{status} in {root}")
    entries = sorted([*documented_entries(root), *reference_entries(root)],
                     key=lambda entry: (entry["source"], entry["line"], entry["name"]))
    return {
        "schema_version": 1, "linux_version": LINUX_VERSION,
        "counts": {"entries": len(entries), "sources": len({entry["source"] for entry in entries}),
                   "by_status": dict(sorted(Counter(entry["status"] for entry in entries).items())),
                   "by_kind": dict(sorted(Counter(entry["kind"] for entry in entries).items()))},
        "entries": entries,
    }


def snapshot(inventory):
    metadata = {key: value for key, value in inventory.items() if key != "entries"}
    entries = ",\n".join("    " + json.dumps(entry, ensure_ascii=False) for entry in inventory["entries"])
    return json.dumps(metadata, indent=2)[:-2] + ',\n  "entries": [\n' + entries + '\n  ]\n}\n'


def query(args):
    inventory = json.loads(args.inventory.read_text(encoding="utf-8"))
    if inventory["schema_version"] != 1 or inventory["linux_version"] != LINUX_VERSION:
        raise ValueError("Unsupported USB ABI inventory schema or kernel version")
    results = []
    for entry in inventory["entries"]:
        terms = [entry["name"], *entry.get("keys", [])]
        if args.text is not None:
            if args.glob:
                matches = any(fnmatch.fnmatchcase(term, args.text) for term in terms)
            else:
                matches = any(args.text.casefold() in term.casefold() for term in terms)
            if not matches:
                continue
        if args.area and entry["area"] not in args.area:
            continue
        if args.kind and entry["kind"] not in args.kind:
            continue
        if args.status and entry["status"] not in args.status:
            continue
        if args.source and not fnmatch.fnmatchcase(entry["source"], args.source):
            continue
        results.append(entry)
    if args.list:
        for entry in results:
            access = f" [{entry['access']}]" if "access" in entry else ""
            print(f"{entry['source']}:{entry['line']}\t{entry['status']}\t{entry['name']}{access}")
    else:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    return 0 if results else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ("generate", "check"):
        action = commands.add_parser(command, help=f"{command.title()} the pinned source snapshot")
        action.add_argument("--kernel", type=Path, required=True, help="pristine Linux source tree")
        action.add_argument("--inventory", type=Path, default=DEFAULT_INVENTORY)
    lookup = commands.add_parser("query", help="Find paths or names in the checked-in snapshot")
    lookup.add_argument("text", nargs="?", help="case-insensitive substring of name or event key")
    lookup.add_argument("--glob", action="store_true", help="use a case-sensitive shell pattern for TEXT")
    lookup.add_argument("--area", action="append", choices=sorted(DOCUMENTS.keys() | NAMESPACES.keys()))
    lookup.add_argument("--kind", action="append", choices=KINDS)
    lookup.add_argument("--status", action="append", choices=(*ABI_STATUSES, "reference"))
    lookup.add_argument("--source", help="shell pattern for the kernel-relative source path")
    lookup.add_argument("--inventory", type=Path, default=DEFAULT_INVENTORY)
    lookup.add_argument("--list", action="store_true", help="print one result per line")
    args = parser.parse_args()
    try:
        if args.command == "query":
            return query(args)
        inventory = build_inventory(args.kernel)
        output = snapshot(inventory)
        if args.command == "generate":
            args.inventory.write_text(output, encoding="utf-8")
        else:
            previous = args.inventory.read_bytes()
            if previous != output.encode("utf-8"):
                sys.stderr.writelines(difflib.unified_diff(
                    previous.decode("utf-8").splitlines(keepends=True), output.splitlines(keepends=True),
                    fromfile=str(args.inventory), tofile="regenerated",
                ))
                return 1
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"{parser.prog}: {error}", file=sys.stderr)
        return 2
    print(f"{args.command}: Linux {LINUX_VERSION}, {inventory['counts']['entries']} USB ABI entries")
    return 0


if __name__ == "__main__":
    sys.exit(main())
