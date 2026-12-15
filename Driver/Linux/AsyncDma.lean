import Driver.Subsystems.AsyncDma
import Driver.Backend.EmitC

namespace Driver.Linux.AsyncDma

open Driver.AsyncDma

/-- PCI BAR0, 32-bit coherent DMA and a shared level IRQ. All device
register accesses (including probe and teardown) go through the program. -/
structure PciBinding (d : Device R) where
  name : String
  vendor : UInt16
  product : UInt16
  driver : LoopbackDriver d

def emit {d : Device R} (b : PciBinding d) : String :=
  let cb := b.driver.program.callback
  line "// SPDX-License-Identifier: GPL-2.0-only" ++
  line "/* Generated PCI word loopback driver. */" ++
  line ("#define LEAN_NAME " ++ quoted b.name) ++
  line ("#define LEAN_BYTES " ++ wordLiteral d.bytes.toNat) ++
r#"#include <linux/completion.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/workqueue.h>

#define LEAN_DEPTH 4

struct lean_request {
	struct lean_device *dev;
	struct work_struct work;
	struct completion finished;
	u32 *word;
	dma_addr_t address;
	u32 value;
	int result;
};

struct lean_device {
	void __iomem *base;
	spinlock_t lock;
	enum { SLOT_CPU, SLOT_DEVICE, SLOT_DONE } owner;
	u32 *word;
	int irq;
	struct completion done;
	struct workqueue_struct *queue;
	unsigned long reserved;
	struct lean_request requests[LEAN_DEPTH];
	bool failed;
};

"# ++
  emitCore "lean_send" (cb (.submit false)) ++
  emitCore "lean_receive" (cb (.submit true)) ++
  emitCore "lean_irq" (cb .irq) ++
  emitCore "lean_collect" (cb .collect) ++
  emitCore "lean_busy" (cb .busy) ++
r#"static irqreturn_t lean_interrupt(int irq, void *data)
{
	struct lean_device *d = data;
	s64 ret = lean_irq(d);

	if (ret == 1)
		complete(&d->done);
	return ret ? IRQ_HANDLED : IRQ_NONE;
}

/* The ordered queue has one active request. Only that worker changes
 * the selected buffer. No sleeping operation holds the callback lock.
 */
static int lean_transfer(struct lean_request *req, bool receive)
{
	struct lean_device *d = req->dev;
	s64 ret;

	reinit_completion(&d->done);
	ret = receive ? lean_receive(d, req->address, ~req->value)
		      : lean_send(d, req->address, req->value);
	if (ret < 0)
		return ret;
	if (!wait_for_completion_timeout(&d->done, msecs_to_jiffies(2000))) {
		/* Recover a lost IRQ only if the certified handler sees retirement.
		 * Drain a concurrent handler before reusing the completion.
		 */
		lean_irq(d);
		synchronize_irq(d->irq);
		ret = lean_collect(d);
		if (ret < 0) {
			d->failed = true;
			return -ETIMEDOUT;
		}
	} else {
		ret = lean_collect(d);
	}
	if (ret < 0)
		return ret;
	return ret == req->value ? 0 : -EIO;
}

static void lean_run(struct work_struct *work)
{
	struct lean_request *req = container_of(work, struct lean_request, work);
	struct lean_device *d = req->dev;
	unsigned long flags;

	req->result = -EIO;
	if (!d->failed) {
		spin_lock_irqsave(&d->lock, flags);
		d->word = req->word;
		spin_unlock_irqrestore(&d->lock, flags);
		req->result = lean_transfer(req, false);
		if (!req->result)
			req->result = lean_transfer(req, true);
	}
	complete(&req->finished);
}

static ssize_t roundtrip_store(struct device *dev, struct device_attribute *attr,
			       const char *buf, size_t count)
{
	struct lean_device *d = dev_get_drvdata(dev);
	struct lean_request *req;
	unsigned int i;
	u32 value;
	int err = kstrtou32(buf, 0, &value);

	if (err)
		return err;
	for (i = 0; i < LEAN_DEPTH; i++)
		if (!test_and_set_bit_lock(i, &d->reserved))
			break;
	if (i == LEAN_DEPTH)
		return -EAGAIN;
	req = &d->requests[i];
	req->value = value;
	reinit_completion(&req->finished);
	queue_work(d->queue, &req->work);
	err = wait_for_completion_killable(&req->finished);
	/* Cancel queued work on interruption. A running transfer must drain
	 * before its request can be reused, even if its caller was killed.
	 */
	if (err)
		cancel_work_sync(&req->work);
	else {
		flush_work(&req->work);
		err = req->result;
	}
	clear_bit_unlock(i, &d->reserved);
	if (err)
		return err;
	return count;
}
static DEVICE_ATTR_WO(roundtrip);

static struct attribute *lean_attrs[] = {
	&dev_attr_roundtrip.attr,
	NULL,
};
ATTRIBUTE_GROUPS(lean);

static int lean_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct device *dev = &pdev->dev;
	struct lean_device *d;
	unsigned int i;
	int err;

	err = pcim_enable_device(pdev);
	if (err)
		return err;
	err = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (err)
		return err;
	if (!(pci_resource_flags(pdev, 0) & IORESOURCE_MEM) ||
	    pci_resource_len(pdev, 0) < LEAN_BYTES)
		return -EINVAL;
	d = devm_kzalloc(dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->base = pcim_iomap_region(pdev, 0, LEAN_NAME);
	if (IS_ERR(d->base))
		return PTR_ERR(d->base);
	spin_lock_init(&d->lock);
	init_completion(&d->done);
	for (i = 0; i < LEAN_DEPTH; i++) {
		struct lean_request *req = &d->requests[i];

		req->dev = d;
		req->word = dmam_alloc_coherent(dev, sizeof(*req->word),
						&req->address, GFP_KERNEL);
		if (!req->word)
			return -ENOMEM;
		INIT_WORK(&req->work, lean_run);
		init_completion(&req->finished);
	}
	d->word = d->requests[0].word;
	d->queue = devm_alloc_ordered_workqueue(dev, LEAN_NAME, 0);
	if (!d->queue)
		return -ENOMEM;
	if (lean_busy(d))
		return -EBUSY;
	lean_irq(d);
	pci_set_drvdata(pdev, d);
	d->irq = pdev->irq;
	err = devm_request_irq(dev, d->irq, lean_interrupt, IRQF_SHARED, LEAN_NAME, d);
	if (err)
		return err;
	pci_set_master(pdev);
	return 0;
}

static void lean_remove(struct pci_dev *pdev)
{
	struct lean_device *d = pci_get_drvdata(pdev);
	s64 busy;

	/* The driver core has removed sysfs and drained the submitters. */
	drain_workqueue(d->queue);
	if (read_poll_timeout(lean_busy, busy, !busy, 1000, 2000000, false, d))
		dev_warn(&pdev->dev, "DMA still busy, disabling bus mastering\n");
	pci_clear_master(pdev);
	lean_irq(d);
	devm_free_irq(&pdev->dev, d->irq, d);
}

static const struct pci_device_id lean_ids[] = {
"# ++
  indented ("{ PCI_DEVICE(" ++ wordLiteral b.vendor.toNat ++ ", " ++
    wordLiteral b.product.toNat ++ ") },") ++
r#"	{}
};
MODULE_DEVICE_TABLE(pci, lean_ids);

static struct pci_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_ids,
	.probe = lean_probe,
	.remove = lean_remove,
	.dev_groups = lean_groups,
};
module_pci_driver(lean_driver);
MODULE_LICENSE("GPL");
"#

end Driver.Linux.AsyncDma
