// SPDX-License-Identifier: GPL-2.0-only
/* The QEMU ivshmem BAR supplies a writable data latch and a ready bit. */
#include <linux/io.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/spi/spi.h>

#define REGISTER_BAR 2
#define DATA_BYTES 8
#define STATUS_OFFSET 4

static void remove_platform(void *data)
{
	platform_device_unregister(data);
}

static int test_transfers(struct device *dev, struct spi_controller *ctlr,
			  u8 __iomem *io)
{
	const u8 pattern[] = { 0x00, 0x13, 0x80, 0xff };
	struct spi_board_info info = {
		.modalias = "spi-loopback",
		.max_speed_hz = 1000000,
	};
	struct spi_transfer transfer = {
		.len = sizeof(pattern),
	};
	struct spi_device *spi;
	u8 *tx, *rx;
	int ret;

	tx = devm_kmemdup(dev, pattern, sizeof(pattern), GFP_KERNEL);
	rx = devm_kzalloc(dev, sizeof(pattern), GFP_KERNEL);
	if (!tx || !rx)
		return -ENOMEM;
	transfer.tx_buf = tx;
	transfer.rx_buf = rx;

	spi = spi_new_device(ctlr, &info);
	if (!spi)
		return -ENODEV;

	writel(1, io + STATUS_OFFSET);
	ret = spi_sync_transfer(spi, &transfer, 1);
	if (!ret && memcmp(tx, rx, sizeof(pattern)))
		ret = -EIO;
	if (!ret) {
		writel(0, io + STATUS_OFFSET);
		ret = spi_sync_transfer(spi, &transfer, 1);
		writel(1, io + STATUS_OFFSET);
		ret = ret == -ETIMEDOUT ? 0 : -EIO;
	}
	spi_unregister_device(spi);
	return ret;
}

static int spi_fixture_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct device *dev = &pdev->dev;
	struct resource *bar = &pdev->resource[REGISTER_BAR];
	struct resource window = {
		.start = bar->start,
		.end = bar->start + DATA_BYTES - 1,
		.flags = IORESOURCE_MEM,
		.parent = bar,
	};
	struct platform_device *platform;
	struct spi_controller *ctlr;
	u8 __iomem *io;
	int ret;

	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;
	if (!(bar->flags & IORESOURCE_MEM) || resource_size(bar) < DATA_BYTES)
		return -ENODEV;
	io = devm_ioremap(dev, bar->start, DATA_BYTES);
	if (!io)
		return -ENOMEM;

	platform = platform_device_register_resndata(dev, "poll-spi", PLATFORM_DEVID_NONE,
						     &window, 1, NULL, 0);
	if (IS_ERR(platform))
		return PTR_ERR(platform);
	ret = devm_add_action_or_reset(dev, remove_platform, platform);
	if (ret)
		return ret;
	ctlr = platform_get_drvdata(platform);
	if (!ctlr)
		return -ENODEV;

	ret = test_transfers(dev, ctlr, io);
	if (ret)
		return dev_err_probe(dev, ret, "SPI transfer test failed\n");
	pr_info("lean-spi: Linux spi_sync loopback and timeout passed on ivshmem MMIO\n");
	return 0;
}

static const struct pci_device_id spi_fixture_ids[] = {
	{ PCI_DEVICE(0x1af4, 0x1110) },
	{ }
};
MODULE_DEVICE_TABLE(pci, spi_fixture_ids);

static struct pci_driver spi_fixture = {
	.name = "spi-fixture",
	.id_table = spi_fixture_ids,
	.probe = spi_fixture_probe,
};
module_pci_driver(spi_fixture);

MODULE_LICENSE("GPL");
