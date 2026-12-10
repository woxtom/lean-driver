// SPDX-License-Identifier: GPL-2.0-only
#include <linux/module.h>
#include <linux/notifier.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/slab.h>

#include "../host/xhci.h"
#include "../host/xhci-plat.h"
#include "glue.h"

struct versal_xhci_notifier {
	struct notifier_block notifier;
	struct device *parent;
};

static int versal_xhci_init_quirk(struct usb_hcd *hcd)
{
	/* QEMU fetches the event-ring segment table on the high ERSTBA write. */
	hcd_to_xhci(hcd)->quirks &= ~XHCI_WRITE_64_HI_LO;
	return 0;
}

static int versal_xhci_added(struct notifier_block *nb, unsigned long action, void *data)
{
	struct versal_xhci_notifier *hook = container_of(nb, struct versal_xhci_notifier, notifier);
	struct device *dev = data;
	struct xhci_plat_priv *priv;

	if (action != BUS_NOTIFY_ADD_DEVICE || dev->parent != hook->parent ||
	    strcmp(to_platform_device(dev)->name, "xhci-hcd"))
		return NOTIFY_DONE;

	/* DWC3 gives this child its own copy of the xHCI platform data. */
	priv = dev_get_platdata(dev);
	if (priv && !priv->init_quirk)
		priv->init_quirk = versal_xhci_init_quirk;
	return NOTIFY_OK;
}

static int versal_dwc3_probe(struct platform_device *pdev)
{
	struct dwc3_probe_data data = { .properties = DWC3_DEFAULT_PROPERTIES };
	struct device *dev = &pdev->dev;
	struct versal_xhci_notifier hook = {
		.notifier.notifier_call = versal_xhci_added,
		.parent = dev,
	};
	int ret;

	if (usb_get_dr_mode(dev) != USB_DR_MODE_HOST)
		return -EINVAL;
	data.res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!data.res)
		return -EINVAL;
	data.dwc = devm_kzalloc(dev, sizeof(*data.dwc), GFP_KERNEL);
	if (!data.dwc)
		return -ENOMEM;
	data.dwc->dev = dev;
	/* The emulated controller starts as a host with no device register bank. */
	data.dwc->current_dr_role = DWC3_GCTL_PRTCAP_HOST;
	ret = bus_register_notifier(&platform_bus_type, &hook.notifier);
	if (ret)
		return ret;
	ret = dwc3_core_probe(&data);
	bus_unregister_notifier(&platform_bus_type, &hook.notifier);
	return ret;
}

static void versal_dwc3_remove(struct platform_device *pdev)
{
	dwc3_core_remove(platform_get_drvdata(pdev));
}

static const struct of_device_id versal_dwc3_match[] = {
	{ .compatible = "lean-demo,versal-dwc3-host" },
	{ }
};
MODULE_DEVICE_TABLE(of, versal_dwc3_match);

static struct platform_driver versal_dwc3_driver = {
	.probe = versal_dwc3_probe,
	.remove = versal_dwc3_remove,
	.driver = {
		.name = "lean-dwc3-versal",
		.of_match_table = versal_dwc3_match,
	},
};
module_platform_driver(versal_dwc3_driver);

MODULE_DESCRIPTION("DWC3 host glue for the QEMU Versal test");
MODULE_LICENSE("GPL");
