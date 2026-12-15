import Driver.Linux.Usb.Bulk
import Driver.Subsystems.Usb.Channel

namespace Driver.Linux.Usb

open Driver.Usb

/-- Transfer and packet checks shared with the host differential oracle. -/
def emitChannelPolicy {spec : Channel.Device} (program : Channel.PacketDriver spec) : String :=
  let header := program.header.map (wordLiteral ∘ UInt8.toNat)
  let copyHeader := if header.isEmpty then "" else
    lines [tab ++ "static const u8 header[] = { " ++ ", ".intercalate header ++ " };",
      tab ++ "memcpy(buffer, header, sizeof(header));"]
  lines [s!"#define LEAN_DEPTH {spec.depth.val}U",
    s!"#define LEAN_TIMEOUT {spec.timeout.val}U",
    s!"#define LEAN_RX_SKIP {program.skip.val}U",
    s!"#define LEAN_RX_LIMIT {program.rxLimit}U",
    s!"#define LEAN_TX_HEADER {program.header.length}U",
    s!"#define LEAN_TX_LIMIT {program.txLimit}U", "",
    "static void lean_prepare_tx(u8 *buffer)", "{"] ++ copyHeader ++ line "}" ++
r#"
static int lean_transfer_result(bool dead, long waited, int status, unsigned int actual,
				unsigned int requested, bool write)
{
	if (dead)
		return -ENODEV;
	/* A signal after submission must not silently replay an OUT packet. */
	if (waited < 0)
		return -EINTR;
	if (!waited)
		return -ETIMEDOUT;
	if (status)
		return status < 0 ? status : -EIO;
	if (actual > requested)
		return -EOVERFLOW;
	if (write && actual != requested)
		return -EIO;
	return actual;
}

static int lean_payload_size(int transferred)
{
	if (transferred < 0)
		return transferred;
	if ((unsigned int)transferred <= LEAN_RX_SKIP)
		return -ENODATA;
	return transferred - LEAN_RX_SKIP;
}

"#

/-- Every admitted operation borrows the interface until its own URB has
quiesced. Neither a user-memory fault nor a waiter holds the admission gate. -/
def channelTransfers : String :=
r#"struct lean_channel {
	struct list_head link;
	struct usb_interface *intf;
	struct kref refs;
	struct mutex gate;
	struct usb_anchor pending;
	wait_queue_head_t drained;
	unsigned int active;
	bool dead;
};

static void lean_complete(struct urb *urb)
{
	complete(urb->context);
}

static int lean_transfer(struct lean_channel *ch, bool write, u8 *buffer, unsigned int length)
{
	DECLARE_COMPLETION_ONSTACK(done);
	struct usb_device *udev;
	struct urb *urb;
	unsigned int pipe;
	long waited;
	int ret;

	urb = usb_alloc_urb(0, GFP_KERNEL);
	if (!urb)
		return -ENOMEM;
	mutex_lock(&ch->gate);
	if (ch->dead) {
		ret = -ENODEV;
		goto unlock;
	}
	if (ch->active >= LEAN_DEPTH) {
		ret = -EAGAIN;
		goto unlock;
	}
	ret = lean_bulk_check(ch->intf);
	if (ret)
		goto unlock;
	udev = interface_to_usbdev(ch->intf);
	pipe = write ? usb_sndbulkpipe(udev, LEAN_BULK_TX_ADDRESS) :
		       usb_rcvbulkpipe(udev, LEAN_BULK_RX_ADDRESS & USB_ENDPOINT_NUMBER_MASK);
	usb_fill_bulk_urb(urb, udev, pipe, buffer, length, lean_complete, &done);
	WRITE_ONCE(ch->active, ch->active + 1);
	usb_anchor_urb(urb, &ch->pending);
	ret = usb_submit_urb(urb, GFP_KERNEL);
	if (ret) {
		usb_unanchor_urb(urb);
		goto retire;
	}
	mutex_unlock(&ch->gate);

	waited = wait_for_completion_interruptible_timeout(&done, msecs_to_jiffies(LEAN_TIMEOUT));
	/* complete() may have woken us before the callback returned. Kill
	 * synchronously on every path, including timeout and disconnect.
	 */
	usb_kill_urb(urb);
	mutex_lock(&ch->gate);
	ret = lean_transfer_result(ch->dead, waited, urb->status, urb->actual_length,
				   length, write);
retire:
	WRITE_ONCE(ch->active, ch->active - 1);
	if (!ch->active)
		wake_up_all(&ch->drained);
unlock:
	mutex_unlock(&ch->gate);
	usb_free_urb(urb);
	return ret;
}

static ssize_t lean_read(struct file *file, char __user *dst, size_t count, loff_t *offset)
{
	struct lean_channel *ch = file->private_data;
	u8 *buffer;
	int ret;

	if (READ_ONCE(ch->dead))
		return -ENODEV;
	if (!count)
		return 0;
	if (count < LEAN_RX_LIMIT)
		return -EMSGSIZE;
	if (file->f_flags & O_NONBLOCK)
		return -EOPNOTSUPP;
	buffer = kmalloc(LEAN_BULK_RX_PACKET, GFP_KERNEL);
	if (!buffer)
		return -ENOMEM;
	ret = lean_transfer(ch, false, buffer, LEAN_BULK_RX_PACKET);
	ret = lean_payload_size(ret);
	if (ret > 0 && copy_to_user(dst, buffer + LEAN_RX_SKIP, ret))
		ret = -EFAULT;
	kfree(buffer);
	return ret;
}

static ssize_t lean_write(struct file *file, const char __user *src, size_t count, loff_t *offset)
{
	struct lean_channel *ch = file->private_data;
	u8 *buffer;
	int ret;

	if (READ_ONCE(ch->dead))
		return -ENODEV;
	if (!count)
		return 0;
	if (count > LEAN_TX_LIMIT)
		return -EMSGSIZE;
	if (file->f_flags & O_NONBLOCK)
		return -EOPNOTSUPP;
	buffer = kmalloc(LEAN_TX_HEADER + count, GFP_KERNEL);
	if (!buffer)
		return -ENOMEM;
	lean_prepare_tx(buffer);
	if (copy_from_user(buffer + LEAN_TX_HEADER, src, count)) {
		ret = -EFAULT;
		goto free;
	}
	ret = lean_transfer(ch, true, buffer, LEAN_TX_HEADER + count);
	if (ret >= 0)
		ret = count;
free:
	kfree(buffer);
	return ret;
}

"#

def channelBinding : String :=
r#"/* usb_open holds usbcore's minor_rwsem for reading through .open.
 * Publish our list entry before usb_register_dev assigns a minor. Unlink
 * before deregistering, and never call either with a driver lock held.
 */
static LIST_HEAD(lean_channels);
static DEFINE_MUTEX(lean_registry);

static void lean_free(struct kref *ref)
{
	struct lean_channel *ch = container_of(ref, struct lean_channel, refs);

	kfree(ch);
}

static int lean_open(struct inode *inode, struct file *file)
{
	struct lean_channel *ch;
	int ret = -ENODEV;

	mutex_lock(&lean_registry);
	list_for_each_entry(ch, &lean_channels, link) {
		if (ch->intf->minor != iminor(inode))
			continue;
		ret = stream_open(inode, file);
		if (!ret) {
			kref_get(&ch->refs);
			file->private_data = ch;
		}
		break;
	}
	mutex_unlock(&lean_registry);
	return ret;
}

static int lean_release(struct inode *inode, struct file *file)
{
	struct lean_channel *ch = file->private_data;

	kref_put(&ch->refs, lean_free);
	return 0;
}

static const struct file_operations lean_fops = {
	.owner = THIS_MODULE,
	.open = lean_open,
	.release = lean_release,
	.read = lean_read,
	.write = lean_write,
};

/* No allocation from the legacy static USB minor ranges. */
static_assert(IS_ENABLED(CONFIG_USB_DYNAMIC_MINORS),
	      "USB packet channels require CONFIG_USB_DYNAMIC_MINORS");

static struct usb_class_driver lean_class = {
	.name = LEAN_NODE "%d",
	.fops = &lean_fops,
};

static int lean_probe(struct usb_interface *intf, const struct usb_device_id *id)
{
	struct lean_channel *ch;
	int ret;

	ret = lean_bulk_check(intf);
	if (ret)
		return ret;
	ch = kzalloc(sizeof(*ch), GFP_KERNEL);
	if (!ch)
		return -ENOMEM;
	ch->intf = intf;
	kref_init(&ch->refs);
	mutex_init(&ch->gate);
	init_usb_anchor(&ch->pending);
	init_waitqueue_head(&ch->drained);
	usb_set_intfdata(intf, ch);
	mutex_lock(&lean_registry);
	list_add(&ch->link, &lean_channels);
	mutex_unlock(&lean_registry);

	ret = usb_register_dev(intf, &lean_class);
	if (ret) {
		mutex_lock(&lean_registry);
		list_del(&ch->link);
		mutex_unlock(&lean_registry);
		usb_set_intfdata(intf, NULL);
		kref_put(&ch->refs, lean_free);
	}
	return ret;
}

static void lean_disconnect(struct usb_interface *intf)
{
	struct lean_channel *ch = usb_get_intfdata(intf);

	mutex_lock(&lean_registry);
	list_del(&ch->link);
	mutex_unlock(&lean_registry);
	mutex_lock(&ch->gate);
	WRITE_ONCE(ch->dead, true);
	mutex_unlock(&ch->gate);
	usb_deregister_dev(intf, &lean_class);
	usb_set_intfdata(intf, NULL);
	usb_kill_anchored_urbs(&ch->pending);
	/* The core removes an URB from its anchor before calling complete.
	 * Wait for syscall-side cancellation as well as anchored requests.
	 */
	wait_event(ch->drained, READ_ONCE(ch->active) == 0);
	ch->intf = NULL;
	kref_put(&ch->refs, lean_free);
}

MODULE_DEVICE_TABLE(usb, lean_bulk_ids);
static struct usb_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_bulk_ids,
	.no_dynamic_id = 1,
	.soft_unbind = 1,
	.probe = lean_probe,
	.disconnect = lean_disconnect,
};
module_usb_driver(lean_driver);
MODULE_DESCRIPTION("Lean USB packet character driver");
MODULE_LICENSE("GPL");
"#

def emitChannel {spec : Channel.Device} (name : DriverName) (program : Channel.PacketDriver spec) : String :=
  lines ["// SPDX-License-Identifier: GPL-2.0-only", "/* Generated USB bulk packet channel. */",
    "#include <linux/completion.h>", "#include <linux/fs.h>", "#include <linux/kref.h>",
    "#include <linux/module.h>", "#include <linux/mutex.h>", "#include <linux/slab.h>",
    "#include <linux/uaccess.h>", "#include <linux/usb.h>", "",
    "#define LEAN_NAME " ++ quoted name.val, "#define LEAN_NODE " ++ quoted spec.node.val, ""] ++
  emitBulkPair spec.transport ++ emitChannelPolicy program ++ channelTransfers ++ channelBinding

end Driver.Linux.Usb
