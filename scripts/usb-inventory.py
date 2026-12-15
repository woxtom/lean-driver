#!/usr/bin/env python3
"""Extract and query the declaration surface of a pinned Linux USB tree."""

import argparse
from bisect import bisect_right
from collections import Counter
from dataclasses import dataclass
import difflib
import fnmatch
import json
from pathlib import Path
import re
import sys


LINUX_VERSION = "7.1.8"
ARCHIVE_SHA256 = "ff01dcb449279d5b4cfccdb01fee639cf5ff1803f1749a77844dd33915422c49"
REPOSITORY = Path(__file__).resolve().parent.parent
DEFAULT_INVENTORY = REPOSITORY / "docs" / "usb" / "inventory" / f"linux-{LINUX_VERSION}.json"
HEADER_PATTERNS = (
    "include/linux/usb*.h",
    "include/linux/usb/**/*.h",
    "include/uapi/linux/usb*.h",
    "include/uapi/linux/usb/**/*.h",
    "include/linux/ulpi/**/*.h",
    "include/linux/phy/*usb*.h",
    "include/linux/phy/*ulpi*.h",
    "include/linux/phy/tegra/xusb.h",
    "include/linux/platform_data/*usb*.h",
    "include/linux/soc/ti/omap1-usb.h",
    "include/linux/comedi/comedi_usb.h",
    "include/linux/hid.h",
    "include/linux/hidraw.h",
    "include/linux/hiddev.h",
    "include/linux/thunderbolt.h",
    "include/linux/platform_data/max3421-hcd.h",
    "include/linux/platform_data/pxa2xx_udc.h",
    "include/linux/platform_data/s3c-hsotg.h",
    "include/linux/rndis.h",
    "include/linux/rtsx_usb.h",
    "include/media/dvb-usb-ids.h",
    "include/sound/q6usboffload.h",
    "include/sound/soc-usb.h",
    "include/uapi/linux/hid.h",
    "include/uapi/linux/hiddev.h",
    "include/uapi/linux/hidraw.h",
    "include/uapi/linux/uvcvideo.h",
    "include/uapi/sound/usb_stream.h",
    "include/xen/interface/io/usbif.h",
    "include/dt-bindings/usb/**/*.h",
    "include/dt-bindings/**/*usb*.h",
)
# Keep just the USB-facing subset of shared headers, including members of
# the listed types. Prefix matches below are local to the named header.
SELECTED_HEADERS = {
    "include/linux/mod_devicetable.h": {"usb_device_id", "typec_device_id", "ulpi_device_id", "TYPEC_ANY_MODE",
                                         "hid_device_id", "HID_ANY_ID", "HID_BUS_ANY", "HID_GROUP_ANY", "tb_service_id"},
    "include/uapi/linux/input.h": {"BUS_USB"},
    "include/linux/acpi.h": {"OSC_SB_NATIVE_USB4_SUPPORT", "osc_sb_native_usb4_support_confirmed",
                             "osc_sb_native_usb4_control"},
    "include/linux/extcon.h": {"EXTCON_TYPE_USB", "EXTCON_USB", "EXTCON_USB_HOST"},
    "include/linux/power_supply.h": {"power_supply_usb_type", "POWER_SUPPLY_PROP_USB_TYPE", "usb_types"},
    "include/linux/phy/phy.h": set(),
    "include/linux/clk/tegra.h": {"tegra210_xusb_pll_hw_control_enable", "tegra210_xusb_pll_hw_sequence_start"},
    "include/linux/kcov.h": {"kcov_remote_start_usb", "kcov_remote_start_usb_softirq"},
    "include/linux/mfd/db8500-prcmu.h": {"prcmu_release_usb_wakeup_state"},
    "include/linux/fsl_devices.h": {"fsl_usb2_platform_data", "fsl_usb2_phy_modes", "fsl_usb2_controller_ver",
                                    "fsl_usb2_operating_modes", "FSL_UTMI_PHY_DLY"},
    "include/linux/mfd/twl.h": {"twl4030_usb_mode", "twl4030_usb_data", "TWL_MODULE_USB",
                                "USB_INTR_OFFSET", "USB_PRES_INTR_OFFSET", "USBOTG_INTR_OFFSET",
                                "TWL6030_USBOTG_INT_MASK", "TWL6030_REG_VUSB", "TWL6032_REG_LDOUSB"},
    "include/linux/pci.h": {"pci_is_thunderbolt_attached"},
    "include/linux/platform_data/huawei-gaokun-ec.h": {"GAOKUN_DEV_UCSI", "gaokun_ucsi_reg"},
    "include/linux/platform_data/lenovo-yoga-c630.h": {"YOGA_C630_DEV_UCSI", "LENOVO_EC_EVENT_UCSI",
                                                     "LENOVO_EC_EVENT_USB"},
    "include/linux/sched/signal.h": {"kill_pid_usb_asyncio"},
    "include/linux/phy/omap_control_phy.h": {"omap_control_usb_mode", "omap_control_usb_set_mode"},
    "include/media/media-dev-allocator.h": {"media_device_usb_allocate", "media_device_delete"},
    "include/media/media-device.h": {"media_device_usb_init", "__media_device_usb_init"},
    "include/soc/fsl/qe/qe.h": {"qe_usb_clock_set"},
    "arch/mips/include/asm/mach-au1x00/au1000.h": {"alchemy_usb_control"},
    # Driver-local method tables that other translation units supply to USB
    # helpers. Restrict these to the shared types and their member declarations.
    "drivers/usb/typec/ucsi/ucsi.h": {"ucsi_operations"},
    "drivers/usb/atm/usbatm.h": {"usbatm_driver"},
    "drivers/usb/storage/usb.h": {"us_data", "us_unusual_dev", "trans_cmnd", "trans_reset", "proto_cmnd",
                                  "extra_data_destructor", "pm_hook"},
    "drivers/usb/gadget/function/u_ether.h": {"gether"},
    "drivers/usb/gadget/function/u_serial.h": {"gserial"},
    "drivers/usb/gadget/function/u_audio.h": {"g_audio"},
    "drivers/usb/usbip/usbip_common.h": {"usbip_device", "usbip_device.eh_ops"},
    "drivers/usb/host/ehci.h": {"ehci_driver_overrides"},
    # The generated native OHCI binding also consumes the driver-local
    # private-area accessors, register layout and platform entry points.
    "drivers/usb/host/ohci.h": {"ohci_driver_overrides", "ohci_hcd", "ohci_rh_state", "ohci_regs",
                                "ohci_regs.ohci_roothub_regs", "MAX_ROOT_PORTS", "OHCI_QUIRK_QEMU", "RH_A_NDP",
                                "hcd_to_ohci", "ohci_to_hcd", "ohci_init_driver", "ohci_restart",
                                "ohci_setup", "ohci_suspend", "ohci_resume", "ohci_hub_control",
                                "ohci_hub_status_data"},
    "drivers/usb/host/xhci.h": {"xhci_driver_overrides"},
    "drivers/usb/host/xhci-plat.h": {"xhci_plat_priv"},
}
SELECTED_PREFIXES = {
    "drivers/usb/host/ohci.h": ("RH_PS_",),
    "include/linux/mod_devicetable.h": ("USB_DEVICE_ID_", "TBSVC_MATCH_"),
    "include/linux/acpi.h": ("OSC_USB_",),
    "include/linux/extcon.h": ("EXTCON_CHG_USB_", "EXTCON_PROP_USB_"),
    "include/linux/power_supply.h": ("POWER_SUPPLY_TYPE_USB", "POWER_SUPPLY_USB_TYPE_"),
    "include/linux/phy/phy.h": ("PHY_MODE_USB_",),
    "include/linux/fsl_devices.h": ("FSL_USB",),
    "include/linux/mfd/twl.h": ("RES_VUSB", "TWL4030_REG_VUSB", "T2_USB_MODE_"),
    "include/linux/platform_data/huawei-gaokun-ec.h": ("GAOKUN_UCSI_", "gaokun_ec_ucsi_"),
    "include/linux/platform_data/lenovo-yoga-c630.h": ("YOGA_C630_UCSI_", "yoga_c630_ec_ucsi_"),
    "include/linux/phy/omap_control_phy.h": ("USB_MODE_",),
    "arch/mips/include/asm/mach-au1x00/au1000.h": ("ALCHEMY_USB_",),
}
EXPORT_ROOTS = ("drivers/usb", "drivers/net/usb", "drivers/hid/usbhid", "drivers/media/usb", "sound/usb",
                "drivers/thunderbolt")
RELATED_EXPORTS = {
    "audio-midi": ("sound/soc/**/*usb*.c", "sound/soc/qcom/qdsp6/q6afe.c", "sound/soc/codecs/wcd-mbhc-v2.c"),
    "bluetooth": ("drivers/bluetooth/btmtk.c",),
    "class-and-adapters": ("drivers/comedi/comedi_usb.c",),
    "input": ("drivers/hid/hid-core.c", "drivers/hid/hid-input.c", "drivers/hid/hid-generic.c",
              "drivers/hid/hid-quirks.c", "drivers/hid/hidraw.c"),
    "media": ("drivers/media/mc/mc-dev-allocator.c", "drivers/media/mc/mc-device.c"),
    "networking": ("drivers/net/wireless/**/*usb*.c", "drivers/net/wireless/mediatek/mt76/mt792[15]/mac.c"),
    "video": ("drivers/media/common/uvc.c",),
    "phy": ("drivers/phy/**/*usb*.c", "drivers/phy/**/*ulpi*.c", "drivers/phy/ti/phy-omap-control.c"),
    "platform": ("drivers/platform/chrome/cros_usbpd_notify.c", "drivers/soc/fsl/qe/usb.c",
                 "arch/mips/alchemy/common/usb.c", "arch/arm/mach-omap1/board-sx1.c",
                 "drivers/clk/mediatek/clk-apmixed.c", "drivers/clk/tegra/clk-tegra210.c",
                 "drivers/pinctrl/tegra/pinctrl-tegra-xusb.c", "drivers/mfd/omap-usb-tll.c"),
    "storage": ("drivers/misc/cardreader/rtsx_usb.c",),
    "usb4": ("drivers/acpi/bus.c",),
    "usbfs": ("kernel/signal.c",),
    "type-c-pd": ("drivers/i2c/busses/i2c-ccgx-ucsi.c", "drivers/platform/arm64/huawei-gaokun-ec.c",
                  "drivers/platform/arm64/lenovo-yoga-c630.c"),
    "virtualization": ("drivers/xen/dbgp.c",),
}
SELECTED_EXPORTS = {
    "arch/arm/mach-omap1/board-sx1.c": {"sx1_setusbpower"},
    "drivers/clk/tegra/clk-tegra210.c": {"tegra210_xusb_pll_hw_control_enable", "tegra210_xusb_pll_hw_sequence_start"},
    "kernel/signal.c": {"kill_pid_usb_asyncio"},
    "drivers/acpi/bus.c": {"osc_sb_native_usb4_support_confirmed", "osc_sb_native_usb4_control"},
    "drivers/media/mc/mc-device.c": {"__media_device_usb_init"},
    "drivers/phy/ti/phy-omap-control.c": {"omap_control_usb_set_mode"},
    "sound/soc/qcom/qdsp6/q6afe.c": {"afe_port_send_usb_dev_param", "q6afe_usb_port_prepare"},
    "sound/soc/codecs/wcd-mbhc-v2.c": {"wcd_mbhc_typec_report_plug", "wcd_mbhc_typec_report_unplug"},
}
SELECTED_EXPORT_PREFIXES = {
    "drivers/bluetooth/btmtk.c": "btmtk_usb_",
    "drivers/net/wireless/mediatek/mt76/mt7921/mac.c": "mt7921_usb_sdio_",
    "drivers/net/wireless/mediatek/mt76/mt7925/mac.c": "mt7925_usb_sdio_",
    "drivers/platform/arm64/huawei-gaokun-ec.c": "gaokun_ec_ucsi_",
    "drivers/platform/arm64/lenovo-yoga-c630.c": "yoga_c630_ec_ucsi_",
}
AREAS_BY_HEADER = {
    "core": {"usb.h", "quirks.h", "of.h", "onboard_dev.h", "mod_devicetable.h"},
    "host-controller": {
        "hcd.h", "ehci-dbgp.h", "ehci_def.h", "ehci_pdriver.h", "ohci_pdriver.h",
        "xhci-dbgp.h", "xhci-sideband.h", "c67x00.h", "isp116x.h", "r8a66597.h", "sl811.h",
    },
    "device-controller": {"m66592.h", "net2280.h", "usb338x.h"},
    "dual-role": {
        "otg.h", "otg-fsm.h", "role.h", "chipidea.h", "musb.h", "musb-ux500.h",
        "renesas_usbhs.h", "rzv2m_usb3drd.h",
    },
    "phy": {"phy.h", "phy_companion.h", "ulpi.h", "isp1301.h", "tegra_usb_phy.h", "usb_phy_generic.h"},
    "gadget": {
        "gadget.h", "composite.h", "func_utils.h", "gadget_configfs.h", "functionfs.h", "gadgetfs.h",
        "g_hid.h", "g_printer.h", "g_uvc.h", "raw_gadget.h",
    },
    "protocol": {"ch9.h", "ch11.h", "webusb.h"},
    "audio-midi": {
        "audio.h", "audio-v2.h", "audio-v3.h", "midi.h", "midi-v2.h", "usb_stream.h",
        "q6usboffload.h", "soc-usb.h",
    },
    "networking": {
        "cdc.h", "cdc-wdm.h", "cdc_ncm.h", "mctp-usb.h", "r8152.h", "rndis.h", "rndis_host.h", "usbnet.h",
    },
    "storage": {"storage.h", "uas.h", "rtsx_usb.h", "usb_usual.h"},
    "input": {"hid.h", "hidraw.h", "hiddev.h", "input.h"},
    "media": {"dvb-usb-ids.h", "media-dev-allocator.h", "media-device.h"},
    "video": {"uvc.h", "uvcvideo.h", "video.h"},
    "usb4": {"thunderbolt.h", "acpi.h", "pci.h"},
    "power": {"power_supply.h", "extcon.h"},
    "platform": {"qe.h", "au1000.h", "db8500-prcmu.h", "tegra.h", "fsl_devices.h", "twl.h"},
    "monitoring": {"kcov.h"},
    "serial": {"serial.h"},
    "usbfs": {"usbdevice_fs.h", "signal.h"},
    "usbip": {"usbip.h"},
    "virtualization": {"usbif.h"},
}
AREA_BY_DRIVER = {
    "core": "core", "common": "protocol", "gadget": "gadget", "host": "host-controller",
    "early": "host-controller", "c67x00": "host-controller", "isp1760": "dual-role",
    "cdns3": "dual-role", "chipidea": "dual-role", "dwc2": "dual-role", "dwc3": "dual-role",
    "fotg210": "dual-role", "mtu3": "dual-role", "musb": "dual-role", "renesas_usbhs": "dual-role",
    "phy": "phy", "roles": "dual-role", "serial": "serial", "storage": "storage",
    "typec": "type-c-pd", "usbip": "usbip", "atm": "networking", "mon": "monitoring",
}
KINDS = (
    "callback", "constant", "declaration", "enum", "enumerator", "export", "field",
    "function", "macro", "struct", "tracepoint-export", "typedef", "union", "variable",
)
IDENTIFIER = re.compile(r"[A-Za-z_]\w*\Z", re.ASCII)
QUOTED = r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*' '''.strip()
COMMENT = re.compile(rf"{QUOTED}|/\*.*?\*/|//[^\n]*(?<!\\)(?:\\\n[^\n]*(?<!\\))*", re.DOTALL)
TOKEN = re.compile(rf"{QUOTED}|[A-Za-z_]\w*|[0-9]\w*|[^\s]", re.ASCII | re.DOTALL)
DIRECTIVE = re.compile(r"(?m)^[ \t]*#[ \t]*([A-Za-z_]\w*)([^\n]*(?:(?<=\\)\n[^\n]*)*)")
EXPORT = re.compile(
    rf"(?m)^[ \t]*(EXPORT_SYMBOL(?:_[A-Z]+)*)\s*\(\s*([A-Za-z_]\w*)\s*"
    rf"(?:,\s*({QUOTED}|[A-Za-z_]\w*)\s*)?\)\s*;"
)
TRACEPOINT_EXPORT = re.compile(r"(?m)^[ \t]*(EXPORT_TRACEPOINT_SYMBOL(?:_GPL)?)\s*\(\s*([A-Za-z_]\w*)\s*\)\s*;")
DEFAULT_NAMESPACE = re.compile(
    r"""^[ \t]*ccflags-y\s*\+=\s*-DDEFAULT_SYMBOL_NAMESPACE='?"([a-zA-Z0-9_]+)"'?\s*(?:#.*)?$"""
)
DEFINE = re.compile(r"\s*([A-Za-z_]\w*)(.*)\Z")
AGGREGATES = {"struct", "union", "enum"}
ANNOTATIONS = {"__aligned", "__attribute__", "__counted_by", "__counted_by_le",
               "__counted_by_be", "__sized_by", "__section", "__printf", "__scanf",
               "__alloc_size", "__alloc_size2", "__assume_aligned", "__cleanup", "__deprecated"}
TYPE_WORDS = {
    "auto", "bool", "char", "const", "double", "enum", "extern", "float", "inline", "int",
    "long", "register", "restrict", "short", "signed", "static", "struct", "typedef", "union",
    "unsigned", "void", "volatile", "__const", "__force", "__inline", "__iomem", "__packed",
    "__rcu", "__user", "__bitwise", "__percpu", "__randomize_layout", "__packed2__",
}
MEMBER_MACROS = {"DECLARE_BITMAP": 0, "DECLARE_FLEX_ARRAY": 1, "__DECLARE_FLEX_ARRAY": 1}
DECLARATION_MACROS = {
    "DEFINE_FREE", "DECLARE_NOTIFIER_HEAD", "DEFINE_MUTEX", "DEFINE_RING_TYPES", "DEFINE_SPINLOCK",
    "DEFINE_IDR", "DECLARE_RWSEM",
}


def filename_area(path):
    if path.startswith("drivers/thunderbolt/"):
        return "usb4"
    if path.startswith("drivers/usb/"):
        return AREA_BY_DRIVER.get(path.split("/")[2], "class-and-adapters")
    if path.startswith("drivers/net/usb/"):
        return "networking"
    if path.startswith("drivers/hid/usbhid/"):
        return "input"
    if path.startswith("drivers/media/usb/"):
        return "video" if path.startswith("drivers/media/usb/uvc/") else "media"
    if path.startswith("sound/usb/"):
        return "audio-midi"
    if path.startswith("include/dt-bindings/"):
        return "device-tree"
    if path.startswith(("include/linux/ulpi/", "include/linux/phy/")):
        return "phy"
    if path in ("include/linux/platform_data/huawei-gaokun-ec.h", "include/linux/platform_data/lenovo-yoga-c630.h"):
        return "type-c-pd"
    if path.startswith(("include/linux/platform_data/", "include/linux/soc/")):
        return "platform"
    name = path.rsplit("/", 1)[-1]
    if name.startswith(("typec", "pd_", "tcpm", "tcpci")) or name in {"pd.h", "charger.h"}:
        return "type-c-pd"
    return next((area for area, names in AREAS_BY_HEADER.items() if name in names), "class-and-adapters")


def blank(text):
    return re.sub(r"[^\n]", " ", text)


def collapse(text):
    """Fold whitespace between tokens without changing a quoted literal."""
    previous_end = 0
    parts = []
    for token in TOKEN.finditer(text):
        if parts and token.start() > previous_end:
            parts.append(" ")
        parts.append(token[0])
        previous_end = token.end()
    return "".join(parts)


@dataclass
class Branch:
    previous: list[str]
    current: str
    is_guard: bool = False

    def expression(self):
        terms = [f"!({condition})" for condition in self.previous]
        if self.current:
            terms.append(f"({self.current})" if terms else self.current)
        return " && ".join(terms)


class Source:
    def __init__(self, path, text, include_macros=False, area=None):
        self.path = path
        self.area = area or filename_area(path)
        self.sanitized = COMMENT.sub(lambda match: blank(match[0]) if match[0][0] == "/" else match[0], text)
        self.line_ends = [match.start() for match in re.finditer("\n", self.sanitized)]
        self.condition_positions = [0]
        self.conditions = [()]
        self.entries = []
        self.branch_stack = []
        self.guard = None
        self.code = self.read_directives(include_macros)
        self.tokens = []
        self.values = []

    def tokenize(self):
        self.tokens = list(TOKEN.finditer(self.code))
        self.values = [token[0] for token in self.tokens]

    def read_directives(self, include_macros):
        directives = list(DIRECTIVE.finditer(self.sanitized))
        if include_macros and len(directives) >= 2:
            first, second = directives[:2]
            guard = first[2].strip()
            if (first[1] == "ifndef" and IDENTIFIER.fullmatch(guard)
                    and second[1] == "define" and second[2].strip() == guard
                    and not self.sanitized[:first.start()].strip()
                    and not self.sanitized[first.end():second.start()].strip()):
                self.guard = guard
        parts = []
        previous_end = 0
        for directive in directives:
            parts.extend((self.sanitized[previous_end:directive.start()], blank(directive[0])))
            previous_end = directive.end()
            name = directive[1]
            argument = re.sub(r"\\\n", " ", directive[2]).strip()
            if name == "define" and include_macros:
                self.define(argument, directive.start())
            elif name in {"if", "ifdef", "ifndef"}:
                if name == "if":
                    condition = collapse(argument)
                else:
                    condition = f"defined({argument})"
                    if name == "ifndef":
                        condition = "!" + condition
                self.branch_stack.append(Branch([], condition, argument == self.guard and not self.branch_stack))
            elif name in {"elif", "elifdef", "elifndef", "else"} and self.branch_stack:
                branch = self.branch_stack[-1]
                branch.previous.append(branch.current)
                branch.current = collapse(argument)
                if name in {"elifdef", "elifndef"}:
                    branch.current = f"defined({argument})"
                    if name == "elifndef":
                        branch.current = "!" + branch.current
            elif name == "endif" and self.branch_stack:
                self.branch_stack.pop()
            else:
                continue
            state = tuple(branch.expression() for branch in self.branch_stack if not branch.is_guard)
            if state != self.conditions[-1]:
                self.condition_positions.append(directive.end())
                self.conditions.append(state)
        parts.append(self.sanitized[previous_end:])
        return "".join(parts)

    def define(self, argument, position):
        definition = DEFINE.fullmatch(argument)
        if not definition or definition[1] == self.guard:
            return
        name, rest = definition.groups()
        if rest.startswith("("):
            close = rest.find(")")
            if close != -1:
                self.add("macro", name, position, collapse(name + rest[:close + 1]))
        elif rest.strip():
            # Keep compile-time expressions and aliases. Omit object-like expansions
            # that generate declarations, initializers or executable statements.
            expression = collapse(rest)
            if self.path == "include/linux/usb_usual.h" and name == "US_DO_ALL_FLAGS":
                self.add("macro", name, position, name)
                # The sole use of this X macro expands the flags into an enum.
                for flag, value in re.findall(r"\bUS_FLAG\(\s*(\w+)\s*,\s*(0x[0-9a-fA-F]+)\s*\)", expression):
                    self.add("enumerator", f"US_FL_{flag}", position, f"US_FL_{flag} = {value}",
                             generated_by=name)
            elif any(token[0] in {"{", "}", ";"} for token in TOKEN.finditer(expression)):
                self.add("macro", name, position, name)
            else:
                self.add("constant", name, position, f"{name} = {expression}")
        else:
            self.add("macro", name, position, name)

    def add(self, kind, name, position, signature=None, **properties):
        line = bisect_right(self.line_ends, position) + 1
        conditions = self.conditions[bisect_right(self.condition_positions, position) - 1]
        entry = {"kind": kind, "name": name, "area": self.area, "path": self.path, "line": line}
        if signature:
            entry["signature"] = signature
        if conditions:
            entry["conditions"] = list(conditions)
        entry.update(properties)
        self.entries.append(entry)

    def emit(self, kind, name, start, stop, **properties):
        self.add(kind, name, self.tokens[start].start(), self.render(start, stop), **properties)

    def render(self, start, stop):
        if start == stop:
            return ""
        return collapse(self.code[self.tokens[start].start():self.tokens[stop - 1].end()])

    def balanced_end(self, start, stop):
        opening = self.values[start]
        closing = {"(": ")", "[": "]", "{": "}"}[opening]
        depth = 1
        for index in range(start + 1, stop):
            value = self.values[index]
            if value == opening:
                depth += 1
            elif value == closing:
                depth -= 1
                if not depth:
                    return index + 1
        return stop

    def parts(self, start, stop, separator):
        """Split a token range at top-level separators."""
        index = start
        while index < stop:
            value = self.values[index]
            if value in {"(", "[", "{"}:
                index = self.balanced_end(index, stop)
                continue
            if value == separator:
                yield start, index
                start = index + 1
            index += 1
        if start < stop:
            yield start, stop

    def callback_name(self, start, stop):
        # A callback occupies the outer declarator, not a function parameter.
        index = start
        while index < stop:
            if self.values[index] == "(":
                end = self.balanced_end(index, stop)
                if self.values[index + 1:index + 2] == ["*"] and self.values[end:end + 1] == ["("]:
                    candidates = [token for token in self.values[index + 2:end - 1]
                                  if IDENTIFIER.fullmatch(token) and token not in TYPE_WORDS]
                    if candidates:
                        return candidates[0]
                index = end
            else:
                index += 1
        return None

    def function_name(self, start, stop):
        index = start
        while index < stop:
            value = self.values[index]
            if value != "(":
                index += 1
                continue
            end = self.balanced_end(index, stop)
            if index > start + 1:
                name = self.values[index - 1]
                if IDENTIFIER.fullmatch(name) and name not in ANNOTATIONS and name not in TYPE_WORDS:
                    return name
            index = end
        return None

    def declarator_name(self, start, stop, first=True):
        identifiers = []
        index = start
        while index < stop:
            value = self.values[index]
            if value in {":", "="}:
                break
            if value in {"(", "["}:
                index = self.balanced_end(index, stop)
                continue
            if IDENTIFIER.fullmatch(value) and value not in ANNOTATIONS:
                identifiers.append(value)
            index += 1
        if not identifiers or (first and len(identifiers) < 2) or identifiers[-1] in TYPE_WORDS:
            return None
        return identifiers[-1]

    def aggregate_head(self, start, stop):
        """Recognize an aggregate definition or a standalone tag declaration."""
        index = start
        while index < stop and self.values[index] in {"typedef", "static", "const", "extern"}:
            index += 1
        if index >= stop or self.values[index] not in AGGREGATES:
            return None
        kind = self.values[index]
        name = None
        index += 1
        while index < stop:
            value = self.values[index]
            if value in ANNOTATIONS or (value in TYPE_WORDS and value.startswith("__")):
                index += 1
                if index < stop and self.values[index] == "(":
                    index = self.balanced_end(index, stop)
            elif name is None and IDENTIFIER.fullmatch(value):
                name = value
                index += 1
            else:
                return None
        return kind, name

    def aggregate(self, start, brace, end, stop, owner=None):
        kind, tag = self.aggregate_head(start, brace)
        extra = {"owner": owner} if owner else {}
        suffix_start = end
        while suffix_start < stop and self.values[suffix_start].startswith("__"):
            suffix_start += 1
            if suffix_start < stop and self.values[suffix_start] == "(":
                suffix_start = self.balanced_end(suffix_start, stop)
        suffix = self.render(end, suffix_start)
        declaration = " ".join(part for part in (self.render(start, brace), suffix) if part)
        line = bisect_right(self.line_ends, self.tokens[start].start()) + 1
        member = self.declarator_name(suffix_start, stop, first=False)
        name = tag or (member if owner else None) or f"<anonymous {kind}@{line}>"
        shape = {"form": "anonymous-definition"} if tag is None else {}
        self.add(kind, name, self.tokens[start].start(), declaration, **extra, **shape)
        qualified_name = f"{owner}.{name}" if owner else name
        if kind == "enum":
            for first, last in self.parts(brace + 1, end - 1, ","):
                enumerator = self.values[first]
                if IDENTIFIER.fullmatch(enumerator) and not (
                    self.path == "include/linux/usb_usual.h" and enumerator == "US_DO_ALL_FLAGS"
                ):
                    self.emit("enumerator", enumerator, first, last, owner=qualified_name)
        else:
            # C promotes members of an unnamed struct/union into its enclosing aggregate.
            fields_owner = owner if owner and not tag and not member else qualified_name
            for first, last in self.parts(brace + 1, end - 1, ";"):
                self.member(first, last, fields_owner)
        if member:
            declarator = f"{declaration} {{ ... }} {self.render(suffix_start, stop)}"
            if self.values[start] == "typedef":
                self.add("typedef", member, self.tokens[start].start(), declarator, **extra)
            elif owner:
                self.add("field", member, self.tokens[start].start(), declarator, **extra)
            else:
                self.add("variable", member, self.tokens[start].start(), declarator, **extra)

    def member(self, start, stop, owner):
        if start == stop:
            return
        index = start
        while index < stop:
            token = self.values[index]
            if token == "{" and self.aggregate_head(start, index):
                self.aggregate(start, index, self.balanced_end(index, stop), stop, owner)
                return
            if token in {"(", "[", "{"}:
                index = self.balanced_end(index, stop)
            else:
                index += 1
        first_word = self.values[start]
        if first_word == "__struct_group" and self.values[start + 1:start + 2] == ["("]:
            # The UAPI macro creates both promoted members and a named group.
            arguments = list(self.parts(start + 2, stop - 1, ","))
            if len(arguments) >= 4:
                group = self.render(*arguments[1])
                self.add("field", group, self.tokens[start].start(), f"struct {{ ... }} {group}", owner=owner,
                         generated_by=first_word)
                for first, last in self.parts(arguments[3][0], stop - 1, ";"):
                    self.member(first, last, owner)
                    self.member(first, last, f"{owner}.{group}")
                return
        if first_word in MEMBER_MACROS and self.values[start + 1:start + 2] == ["("]:
            arguments = list(self.parts(start + 2, stop - 1, ","))
            if len(arguments) > MEMBER_MACROS[first_word]:
                first, last = arguments[MEMBER_MACROS[first_word]]
                self.emit("field", self.render(first, last), start, stop, owner=owner)
                return
        for first, last in self.parts(start, stop, ","):
            callback = self.callback_name(first, last)
            name = callback or self.declarator_name(first, last, first=first == start)
            if name:
                self.emit("callback" if callback else "field", name, start, stop, owner=owner)
            else:
                self.emit("declaration", f"<unnamed field@{bisect_right(self.line_ends, self.tokens[first].start()) + 1}>",
                          first, last, owner=owner)

    def declaration(self, start, stop, definition=False):
        if start == stop:
            return
        first_part = next(self.parts(start, stop, "="), (start, stop))
        stop = first_part[1]
        if start == stop:
            return
        if self.values[start] in DECLARATION_MACROS and self.values[start + 1:start + 2] == ["("]:
            name = self.values[start + 2]
            if IDENTIFIER.fullmatch(name):
                self.emit("declaration", name, start, stop, form="macro-invocation")
            return
        if self.values[start].startswith("EXPORT_SYMBOL") and self.values[start + 1:start + 2] == ["("]:
            return
        tag = self.aggregate_head(start, stop)
        if tag and tag[1]:
            self.emit(tag[0], tag[1], start, stop, form="forward-declaration")
            return
        callback = self.callback_name(start, stop)
        function = self.function_name(start, stop) if callback is None else None
        if self.values[start] == "typedef":
            name = callback or self.declarator_name(start, stop)
            if name:
                extra = {"form": "function-pointer"} if callback else {}
                self.emit("typedef", name, start, stop, **extra)
        elif function:
            if definition and "inline" in self.values[start:stop]:
                form = "inline-definition"
            else:
                form = "definition" if definition else "prototype"
            self.emit("function", function, start, stop, form=form)
        elif not definition:
            name = callback or self.declarator_name(start, stop)
            if name:
                self.emit("variable", name, start, stop, **({"form": "function-pointer"} if callback else {}))
            else:
                line = bisect_right(self.line_ends, self.tokens[start].start()) + 1
                self.emit("declaration", f"<unparsed@{line}>", start, stop)

    def parse_declarations(self):
        self.tokenize()
        stop = len(self.values)
        start = index = 0
        has_initializer = False
        while index < stop:
            token = self.values[index]
            if index == start and token in DECLARATION_MACROS and self.values[index + 1:index + 2] == ["("]:
                end = self.balanced_end(index + 1, stop)
                self.declaration(start, end)
                start = index = end
                continue
            if token in {"(", "["}:
                index = self.balanced_end(index, stop)
                continue
            if token == "=":
                has_initializer = True
            elif token == ";":
                self.declaration(start, index)
                start = index + 1
                has_initializer = False
            elif token == "{":
                end = self.balanced_end(index, stop)
                if has_initializer:
                    index = end
                    continue
                if self.aggregate_head(start, index):
                    finish = end
                    while finish < stop and self.values[finish] != ";":
                        finish += 1
                    self.aggregate(start, index, end, finish)
                    start = index = min(finish + 1, stop)
                else:
                    self.declaration(start, index, definition=True)
                    start = index = end
                continue
            index += 1


def selected_header_entry(path, entry):
    selected = SELECTED_HEADERS[path]
    return (entry["name"] in selected or entry.get("owner") in selected
            or entry["name"].startswith(SELECTED_PREFIXES.get(path, ())))


def read_source(root, relative_path, include_macros=False):
    return Source(relative_path, (root / relative_path).read_text(encoding="utf-8"), include_macros)


def source_paths(root, patterns):
    return sorted({path.relative_to(root).as_posix() for pattern in patterns for path in root.glob(pattern)
                   if path.is_file()})


def kernel_version(root):
    makefile = (root / "Makefile").read_text(encoding="utf-8")
    components = []
    for component in ("VERSION", "PATCHLEVEL", "SUBLEVEL"):
        value = re.search(rf"(?m)^{component}\s*=\s*(\d+)\s*$", makefile)
        if not value:
            raise ValueError(f"cannot identify {component} in {root / 'Makefile'}")
        components.append(value[1])
    return ".".join(components)


def default_namespace(root, path):
    """Recognize the literal directory-wide ccflags-y form used by USB storage."""
    makefile = Path(path).parent / "Makefile"
    if (root / makefile).is_file():
        for line, text in enumerate((root / makefile).read_text(encoding="utf-8").splitlines(), 1):
            match = DEFAULT_NAMESPACE.fullmatch(text)
            if match:
                return match[1], {"path": makefile.as_posix(), "line": line}
    return None


def exported_entries(source, uses, header_index, default_ns=None):
    source.parse_declarations()
    definitions = {}
    for entry in source.entries:
        if entry.get("form") in {"definition", "macro-invocation"} or entry["kind"] == "variable":
            definitions.setdefault(entry["name"], []).append(entry)
    source.entries = []
    for use in uses:
        macro, name, namespace = use.groups()
        properties = {"export_macro": macro, "gpl_only": macro.endswith("_GPL")}
        if namespace:
            properties["namespace"] = namespace.strip('"')
        elif default_ns:
            properties["namespace"], properties["namespace_source"] = default_ns
        preceding = [entry for entry in definitions.get(name, ())
                     if entry["line"] <= bisect_right(source.line_ends, use.start()) + 1]
        declarations = header_index.get(name, [])
        signature = None
        if preceding:
            definition = preceding[-1]
            signature = definition["signature"]
            properties["definition_line"] = definition["line"]
        if declarations:
            properties["headers"] = [{"path": entry["path"], "line": entry["line"]} for entry in declarations]
            if not signature:
                signature = declarations[0]["signature"]
        source.add("export", name, use.start(), signature, **properties)
    return source.entries


def callback_typedefs(entries):
    return {e["name"] for e in entries if e["kind"] == "typedef" and e.get("form") == "function-pointer"}


def callback_parameters(entries):
    """Resolve function-pointer arguments, including those hidden behind typedefs.

    A prototype may omit names. Use the position to match the exported
    definition, preferring an explicitly named header argument when available.
    """
    types = callback_typedefs(entries)
    found = {}
    for entry in entries:
        signature = entry.get("signature", "")
        if entry["kind"] not in {"function", "export"} or "(" not in signature:
            continue
        source = Source(entry["path"], signature, area=entry["area"])
        source.tokenize()
        words = source.values
        owner = entry["name"]
        # Exclude exported function pointer variables such as (*musb_readb).
        start = next((i + 2 for i, word in enumerate(words[:-1])
                      if word == owner and words[i + 1] == "("), None)
        if start is None:
            continue
        stop = source.balanced_end(start - 1, len(words)) - 1
        for position, (a, b) in enumerate(source.parts(start, stop, ","), 1):
            name = source.callback_name(a, b)
            aliases = types.intersection(words[a:b])
            properties = {}
            if not name and len(aliases) == 1 and "*" not in words[a:b]:
                name = source.declarator_name(a, b)
                properties["callback_type"] = aliases.pop()
            elif not name and not any(words[i:i + 4] == ["(", "*", ")", "("] for i in range(a, b - 3)):
                continue
            rank = (bool(name), entry["kind"] == "function")
            key = (owner, position)
            if key in found and found[key][0] >= rank:
                continue
            if "conditions" in entry:
                properties["conditions"] = entry["conditions"]
            found[key] = rank, {
                "kind": "callback", "name": name or f"arg{position}", "owner": owner,
                "area": entry["area"], "path": entry["path"],
                "line": entry.get("definition_line", entry["line"]),
                "form": "parameter", "parameter": position,
                "signature": source.render(a, b), **properties,
            }
    return [row for _, row in found.values()]


def header_entries(root, paths):
    entries = []
    for path in paths:
        source = read_source(root, path, include_macros=True)
        source.parse_declarations()
        if path in SELECTED_HEADERS:
            for entry in source.entries:
                if selected_header_entry(path, entry):
                    if "typec_device_id" in {entry["name"], entry.get("owner")} or entry["name"] == "TYPEC_ANY_MODE":
                        entry["area"] = "type-c-pd"
                    elif "ulpi_device_id" in {entry["name"], entry.get("owner")}:
                        entry["area"] = "phy"
                    elif path == "include/linux/mod_devicetable.h":
                        if entry.get("owner", entry["name"]) == "hid_device_id" or entry["name"].startswith("HID_"):
                            entry["area"] = "input"
                        if entry.get("owner", entry["name"]) == "tb_service_id" or entry["name"].startswith("TBSVC_MATCH_"):
                            entry["area"] = "usb4"
                    entries.append(entry)
        else:
            entries.extend(source.entries)
    callback_types = callback_typedefs(entries)
    for entry in entries:
        if entry["kind"] != "field":
            continue
        used_types = callback_types.intersection(token[0] for token in TOKEN.finditer(entry["signature"]))
        if len(used_types) == 1:
            entry["kind"] = "callback"
            entry["callback_type"] = used_types.pop()
    return entries


def generate(root):
    version = kernel_version(root)
    if version != LINUX_VERSION:
        raise ValueError(f"expected Linux {LINUX_VERSION}, got {version} at {root}")
    if not all((root / path).is_dir() for path in ("include/linux/usb", "include/uapi/linux/usb", *EXPORT_ROOTS)):
        raise ValueError(f"missing a required Linux USB header or driver directory at {root}")
    paths = sorted(set(source_paths(root, HEADER_PATTERNS)).union(SELECTED_HEADERS))
    entries = header_entries(root, paths)
    header_index = {}
    for entry in entries:
        if entry["kind"] in {"function", "variable"}:
            header_index.setdefault(entry["name"], []).append(entry)
    export_patterns = tuple(f"{directory}/**/*.c" for directory in EXPORT_ROOTS)
    export_paths = dict.fromkeys(source_paths(root, export_patterns))
    for area, patterns in RELATED_EXPORTS.items():
        export_paths.update(dict.fromkeys(source_paths(root, patterns), area))
    for path, area in sorted(export_paths.items()):
        contents = (root / path).read_text(encoding="utf-8")
        if "EXPORT_SYMBOL" not in contents and "EXPORT_TRACEPOINT_SYMBOL" not in contents:
            continue
        source = Source(path, contents, area=area)
        uses = [use for use in EXPORT.finditer(source.code)
                if (path not in SELECTED_EXPORTS or use[2] in SELECTED_EXPORTS[path])
                and use[2].startswith(SELECTED_EXPORT_PREFIXES.get(path, ""))]
        if uses:
            entries.extend(exported_entries(source, uses, header_index, default_namespace(root, path)))
        # A tracepoint export can expand to several symbols or nothing.
        # Keep the source event distinct from a directly importable symbol.
        if path not in SELECTED_EXPORTS and path not in SELECTED_EXPORT_PREFIXES:
            source.entries = []
            for use in TRACEPOINT_EXPORT.finditer(source.code):
                macro, name = use.groups()
                source.add("tracepoint-export", name, use.start(), None, export_macro=macro,
                           gpl_only=macro.endswith("_GPL"))
            entries.extend(source.entries)
    entries.extend(callback_parameters(entries))
    entries.sort(key=lambda entry: (entry["path"], entry["line"], entry["kind"], entry["name"]))
    return {
        "schema_version": 1,
        "linux_version": version,
        "source_archive": {"name": f"linux-{version}.tar.xz", "sha256": ARCHIVE_SHA256},
        "headers": paths,
        "export_roots": list(EXPORT_ROOTS),
        "related_export_patterns": sorted(pattern for patterns in RELATED_EXPORTS.values() for pattern in patterns),
        "counts": dict(sorted(Counter(entry["kind"] for entry in entries).items())),
        "entries": entries,
    }


def serialize(data):
    metadata = {key: value for key, value in data.items() if key != "entries"}
    rows = [json.dumps(metadata, indent=2, ensure_ascii=False)[:-2] + ',\n  "entries": [\n']
    rows.append(",\n".join("    " + json.dumps(entry, ensure_ascii=False) for entry in data["entries"]))
    rows.append("\n  ]\n}\n")
    return "".join(rows)


def qualified(entry):
    return ".".join(part for part in (entry.get("owner"), entry["name"]) if part)


OPERATION_KINDS = {"function", "macro", "export", "variable", "tracepoint-export"}


def operation_contracts(directory, entries):
    """Require one reviewed contract per distinct operation, across all config variants."""
    expected = {qualified(e) for e in entries if e["kind"] in OPERATION_KINDS}
    by_name, ids = {}, set()
    for path in sorted(directory.glob("*.json")):
        doc = json.loads(path.read_text(encoding="utf-8"))
        if doc["schema_version"] != 1 or doc["linux_version"] != LINUX_VERSION:
            raise ValueError(f"wrong operation contract version in {path}")
        for group in doc["groups"]:
            identifier = group["id"]
            if identifier in ids or not re.fullmatch(path.stem + "-[a-z0-9]+(?:-[a-z0-9]+)*", identifier):
                raise ValueError(f"duplicate or invalid operation group {identifier}")
            ids.add(identifier)
            if not group["names"] or not all(group[key].strip() for key in ("role", "context", "lifetime", "returns")):
                raise ValueError(f"incomplete operation contract {identifier}")
            for name in group["names"]:
                if name in by_name:
                    raise ValueError(f"duplicate operation contract for {name}")
                by_name[name] = group
    if expected != by_name.keys():
        raise ValueError(f"operation inventory and contracts disagree on {sorted(expected ^ by_name.keys())}")
    return by_name


def with_contracts(data, matches, profile=None):
    """Join the offline evidence by exact symbol, including a callback's owner."""
    directory = REPOSITORY / "docs" / "usb"
    catalog = json.loads((directory / "capabilities.json").read_text(encoding="utf-8"))
    matrix = json.loads((directory / "callbacks.json").read_text(encoding="utf-8"))
    if (data["linux_version"] != LINUX_VERSION or matrix["linux_version"] != LINUX_VERSION
            or catalog["linux"] != LINUX_VERSION
            or data["schema_version"] != 1 or matrix["schema_version"] != 1 or catalog["schema"] != 1):
        raise ValueError("contracts and inventory require the same pinned Linux version and schema")
    if profile is not None and profile not in {p["id"] for p in catalog["profiles"]}:
        raise ValueError(f"unknown USB profile {profile!r}. See scripts/usb-driver list")
    callbacks = {}
    for group in matrix["groups"]:
        for slot in group["slots"]:
            name = f"{group['owner']}.{slot}"
            if name in callbacks:
                raise ValueError(f"duplicate callback contract for {name}")
            callbacks[name] = {k: v for k, v in group.items() if k not in {"owner", "slots"}}
    slots = {qualified(e) for e in data["entries"] if e["kind"] == "callback"}
    if slots != callbacks.keys():
        raise ValueError("callback inventory and contracts disagree")
    operations = operation_contracts(directory / "operations", data["entries"])
    capabilities = {}
    for capability in catalog["capabilities"]:
        if profile is not None and profile not in capability["profiles"]:
            continue
        details = {k: v for k, v in capability.items() if k != "symbols"}
        for symbol in capability["symbols"]:
            capabilities.setdefault(symbol, []).append(details)
    typedefs = {e["name"]: e["signature"] for e in data["entries"]
                if e["kind"] == "typedef" and e.get("form") == "function-pointer"}
    parameters = {}
    for row in data["entries"]:
        if row.get("form") == "parameter":
            name = qualified(row)
            param = {"name": name, "parameter": row["parameter"], "signature": row["signature"],
                     "callback_contract": callbacks[name], "capabilities": capabilities.get(name, [])}
            if "callback_type" in row:
                param["callback_type_signature"] = typedefs[row["callback_type"]]
            parameters.setdefault(row["owner"], []).append(param)
    for entry in matches:
        name = qualified(entry)
        if entry["kind"] == "callback":
            entry["callback_contract"] = callbacks[name]
            if "callback_type" in entry:
                entry["callback_type_signature"] = typedefs[entry["callback_type"]]
        elif entry["kind"] in OPERATION_KINDS:
            entry["operation_contract"] = operations[name]
        elif entry["kind"] == "constant":
            # Some public function aliases are object-like macros. Resolve
            # exact replacements only. Expressions have their own semantics.
            left, _, alias = entry.get("signature", "").partition(" = ")
            if left == name and alias in operations:
                name = entry["operation_alias"] = alias
                entry["operation_contract"] = operations[name]
        if "operation_contract" in entry and name in parameters:
            entry["parameter_contracts"] = sorted(parameters[name], key=lambda p: p["parameter"])
        # A C tag and a function can share a spelling. E.g. gadget struct
        # usb_string has no connection to the host usb_string() helper.
        entry["capabilities"] = (capabilities.get(name, []) if name not in operations
                                 or "operation_contract" in entry else [])
        path = entry["path"]
        if path.endswith(".h"):
            if "/uapi/" in path:
                entry["header_scope"] = "uapi"
            elif path.startswith("include/dt-bindings/"):
                entry["header_scope"] = "device-tree"
            elif path.startswith("drivers/"):
                entry["header_scope"] = "driver-local"
            else:
                entry["header_scope"] = "kernel"
        # An internal Linux function or slot may participate in a managed
        # profile and also be referenced by a more general missing feature.
        entry["access"] = sorted({c["status"] for c in entry["capabilities"]}) or ["unmapped"]


def filter_entries(entries, args):
    for entry in entries:
        qualified_name = qualified(entry)
        if args.name:
            if args.glob:
                if not any(fnmatch.fnmatchcase(name, args.name) for name in (entry["name"], qualified_name)):
                    continue
            elif args.name not in {entry["name"], qualified_name}:
                continue
        if args.kind and entry["kind"] not in args.kind:
            continue
        if args.area and entry["area"] not in args.area:
            continue
        if args.owner and args.owner != entry.get("owner"):
            continue
        if args.header and (not entry["path"].endswith(".h")
                            or not fnmatch.fnmatchcase(entry["path"], args.header)):
            continue
        if args.path and not fnmatch.fnmatchcase(entry["path"], args.path):
            continue
        yield entry


def cli():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("generate", help="generate the inventory from the pinned Linux source")
    check = commands.add_parser("check", help="compare the pinned Linux source to the inventory")
    query = commands.add_parser("query", help="query an inventory without a kernel tree")
    for command in (build, check, query):
        command.add_argument("--inventory", type=Path, default=DEFAULT_INVENTORY,
                             help="use a different JSON inventory path")
    for command in (build, check):
        command.add_argument("--kernel", type=Path, required=True, help="root of extracted Linux 7.1.8 source")
    query.add_argument("name", nargs="?", help="exact symbol or owner.symbol")
    query.add_argument("--glob", action="store_true", help="match name with shell wildcard syntax")
    query.add_argument("--kind", action="append", choices=KINDS, help="include this kind (repeatable)")
    query.add_argument("--area", action="append", help="include this subsystem area (repeatable)")
    query.add_argument("--owner", help="match entries with this owner")
    query.add_argument("--header", help="match a header path using shell wildcard syntax")
    query.add_argument("--path", help="match any source path using shell wildcard syntax")
    query.add_argument("--list", action="store_true", help="show one concise text record per match")
    query.add_argument("--contracts", action="store_true",
                       help="include Linux operation and callback contracts and Lean capability mappings")
    query.add_argument("--profile", help="show only the symbols and contracts for one Lean profile "
                       "(implies --contracts, see scripts/usb-driver list)")
    args = parser.parse_args()
    try:
        if args.command == "query":
            data = json.loads(args.inventory.read_text(encoding="utf-8"))
            matches = list(filter_entries(data["entries"], args))
            if args.contracts or args.profile is not None:
                with_contracts(data, matches, args.profile)
            if args.profile is not None:
                matches = [row for row in matches if row["capabilities"]]
            if args.list:
                for entry in matches:
                    row = f"{entry['path']}:{entry['line']}\t{entry['kind']}\t{qualified(entry)}"
                    if args.contracts or args.profile is not None:
                        mapping = ", ".join(f"{c['id']}={c['status']}" for c in entry["capabilities"])
                        context = entry.get("callback_contract", {}).get("context")
                        if "operation_contract" in entry:
                            context = entry["operation_contract"]["id"]
                        row += "\t" + (mapping or "unmapped") + (f"\t{context}" if context else "")
                    print(row)
            else:
                print(json.dumps(matches, indent=2, ensure_ascii=False))
            return 0 if matches else 1
        data = generate(args.kernel)
        expected = serialize(data)
        if args.command == "generate":
            args.inventory.write_text(expected, encoding="utf-8")
        else:
            actual = args.inventory.read_text(encoding="utf-8")
            if actual != expected:
                changes = difflib.unified_diff(actual.splitlines(keepends=True), expected.splitlines(keepends=True),
                                               fromfile=str(args.inventory), tofile="regenerated")
                for index, change in enumerate(changes):
                    if index == 100:
                        print("... diff truncated ...", file=sys.stderr)
                        break
                    print(change, end="", file=sys.stderr)
                return 1
        print(f"Linux {data['linux_version']}: {len(data['entries'])} entries across {len(data['headers'])} headers")
        return 0
    except (OSError, UnicodeError, ValueError, KeyError) as error:
        print(f"usb-inventory: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(cli())
