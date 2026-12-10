import Driver.Hardware.OHCI
import Driver.Linux.Usb

namespace Driver.Linux.Ohci

open Driver.Hardware

private def nativeHook : Usb.HcdCallback → Usb.NativeHook
  | .irq | .reset | .start | .stop | .shutdown | .getFrameNumber
  | .urbEnqueue | .urbDequeue | .endpointDisable | .hubStatusData | .hubControl => .provided
  | .busSuspend | .busResume => .whenEnabled "CONFIG_PM"
  | .startPortReset => .whenEnabled "CONFIG_USB_OTG"
  | .mapUrbForDma | .unmapUrbForDma => .usbcoreDefault
  | _ => .absent

private def layoutAssertions : String :=
  lines [s!"static_assert(offsetof(struct ohci_regs, roothub.portstatus) == {wordLiteral OHCI.firstPortStatus});",
    s!"static_assert(MAX_ROOT_PORTS == {OHCI.maxPorts});",
    "static_assert(sizeof_field(struct ohci_regs, roothub.portstatus[0]) == sizeof(u32));",
    "static_assert(RH_PS_CSC == BIT(USB_PORT_FEAT_C_CONNECTION));",
    "static_assert(RH_PS_PESC == BIT(USB_PORT_FEAT_C_ENABLE));",
    "static_assert(RH_PS_PSSC == BIT(USB_PORT_FEAT_C_SUSPEND));",
    "static_assert(RH_PS_OCIC == BIT(USB_PORT_FEAT_C_OVER_CURRENT));",
    "static_assert(RH_PS_PRSC == BIT(USB_PORT_FEAT_C_RESET));", ""]

private def nativeDefinitions (device : OHCI.PciDevice) (product : String) : String :=
  layoutAssertions ++
r#"static int lean_ohci_reset(struct usb_hcd *hcd)
{
	struct ohci_regs __iomem *regs = hcd->regs;
	u32 ports = readl(&regs->roothub.a) & RH_A_NDP;

	if (!ports || ports > MAX_ROOT_PORTS)
		return -ENODEV;
"# ++
  (if device.relaxedTiming then indented "hcd_to_ohci(hcd)->flags |= OHCI_QUIRK_QEMU;" else "") ++
r#"	return ohci_setup(hcd);
}

static const struct ohci_driver_overrides lean_ohci_overrides __initconst = {
	.product_desc = "# ++ quoted product ++ r#",
	.reset = lean_ohci_reset,
};

static void __init lean_native_init(struct hc_driver *driver)
{
	ohci_init_driver(driver, &lean_ohci_overrides);
}

static int lean_native_port_count(struct usb_hcd *hcd)
{
	return hcd_to_ohci(hcd)->num_ports;
}

static spinlock_t *lean_native_port_lock(struct usb_hcd *hcd)
{
	return &hcd_to_ohci(hcd)->lock;
}

"#

/-- One native backend for the standard little-endian OHCI port bank. -/
def nativeBackend (device : OHCI.PciDevice) (product : String) : Usb.NativePciHcd OHCI.rootHub where
  header := "ohci.h"
  definitions := nativeDefinitions device product
  hook := nativeHook
  requiredHooks := by decide

def emit (device : OHCI.PciDevice) (name description : String)
    (driver : Usb.RootHubDriver OHCI.rootHub) : String :=
  Usb.emitPci ⟨device.id, name, description⟩ (nativeBackend device description) driver

end Driver.Linux.Ohci
