// SPDX-License-Identifier: GPL-2.0-only
/* Generated USB interrupt-IN input driver. */
#include <linux/input.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/usb.h>
#include <linux/usb/input.h>

#define LEAN_NAME "lean-usb-mouse"
#define LEAN_CAPACITY 0x8U
static bool lean_terminal(int status)
{
	return status == -104 || status == -2 || status == -108 || status == -32;
}

static bool lean_deliver(int status, unsigned int length)
{
	return !status && length >= 3U && length <= 8U;
}

static inline struct usb_endpoint_descriptor *lean_endpoint(struct usb_interface *intf)
{
	struct usb_host_interface *alt = intf->cur_altsetting;
	struct usb_endpoint_descriptor *ep;
	int i;

	for (i = 0; i < alt->desc.bNumEndpoints; i++) {
		ep = &alt->endpoint[i].desc;
		if (usb_endpoint_num(ep) && usb_endpoint_is_int_in(ep) && ep->bInterval &&
		    usb_endpoint_maxp(ep) >= 3)
			return ep;
	}
	return NULL;
}

/* Task context. Hold the interface and alternate setting stable through the call. */
static inline int lean_setup_0(struct usb_interface *intf)
{
	struct usb_device *udev = interface_to_usbdev(intf);
	int ret;

	might_sleep();
	ret = usb_control_msg(udev, usb_sndctrlpipe(udev, 0),
		0xbU, 0x21U,
		0x0U, intf->cur_altsetting->desc.bInterfaceNumber,
		NULL, 0, 1000);
	return ret > 0 ? -EOVERFLOW : ret;
}

static int lean_configure(struct usb_interface *intf)
{
	int err;

	err = lean_setup_0(intf);
	if (err)
		return err;
	return 0;
}


struct lean_stream {
	struct usb_interface *intf;
	struct urb *urb;
	const struct usb_endpoint_descriptor *endpoint;
	struct usb_endpoint_descriptor binding;
	enum usb_device_speed speed;
	struct mutex lifecycle;
	spinlock_t gate;
	/* The completion handler uses the gate to access running. */
	bool running;
	bool opened;
	bool suspended;
	bool resetting;
	bool disconnected;
	int reset_error;
	void *context;
	void (*report)(void *context, const u8 *data, unsigned int length);
};

static bool lean_pipe_valid(struct usb_device *dev, unsigned int pipe,
			    const struct usb_endpoint_descriptor *selected)
{
	struct usb_host_endpoint *ep = usb_pipe_endpoint(dev, pipe);

	return ep && &ep->desc == selected && READ_ONCE(ep->enabled);
}

static int lean_submit(struct lean_stream *s, gfp_t allocation)
{
	if (!lean_pipe_valid(s->urb->dev, s->urb->pipe, s->endpoint))
		return -ENODEV;
	return usb_submit_urb(s->urb, allocation);
}

static void lean_complete(struct urb *urb)
{
	struct lean_stream *s = urb->context;
	unsigned long flags;

	spin_lock_irqsave(&s->gate, flags);
	if (!s->running)
		goto out;
	if (!urb->ep || &urb->ep->desc != s->endpoint || lean_terminal(urb->status)) {
		s->running = false;
		goto out;
	}
	if (lean_deliver(urb->status, urb->actual_length))
		s->report(s->context, urb->transfer_buffer, urb->actual_length);
	if (lean_submit(s, GFP_ATOMIC))
		s->running = false;
out:
	spin_unlock_irqrestore(&s->gate, flags);
}

/* The lifecycle mutex serializes process transitions. The gate serializes
 * completion, including reporting and resubmission, against closure.
 */
static void lean_set_running(struct lean_stream *s, bool running)
{
	unsigned long flags;

	spin_lock_irqsave(&s->gate, flags);
	s->running = running;
	spin_unlock_irqrestore(&s->gate, flags);
}

static void lean_drain_locked(struct lean_stream *s)
{
	lean_set_running(s, false);
	/* usb_kill_urb also waits for callbacks that have left the gate. */
	usb_kill_urb(s->urb);
}

/* Rebuild task-owned URB fields only while the transfer and its callbacks
 * are idle. Verify identity before allowing the address-based pipe to run.
 */
static int lean_refresh(struct lean_stream *s, void *data)
{
	struct usb_device *dev = interface_to_usbdev(s->intf);
	const struct usb_endpoint_descriptor *ep = lean_endpoint(s->intf);
	unsigned int pipe;

	if (READ_ONCE(dev->state) != USB_STATE_CONFIGURED || dev->speed != s->speed ||
	    !ep || ep != s->endpoint || ep->bEndpointAddress != s->binding.bEndpointAddress ||
	    ep->wMaxPacketSize != s->binding.wMaxPacketSize || ep->bInterval != s->binding.bInterval)
		return -ENODEV;
	pipe = usb_rcvintpipe(dev, usb_endpoint_num(ep));
	if (!lean_pipe_valid(dev, pipe, ep))
		return -ENODEV;
	usb_fill_int_urb(s->urb, dev, pipe, data,
			 min_t(unsigned int, LEAN_CAPACITY, usb_endpoint_maxp(ep)),
			 lean_complete, s, ep->bInterval);
	return 0;
}

static int lean_run_locked(struct lean_stream *s, gfp_t allocation)
{
	int err;

	lean_set_running(s, true);
	err = lean_submit(s, allocation);
	if (err)
		lean_set_running(s, false);
	return err;
}

static int lean_start(struct lean_stream *s)
{
	int err = 0;

	mutex_lock(&s->lifecycle);
	if (s->disconnected) {
		err = -ENODEV;
		goto out;
	}
	if (s->opened)
		goto out;
	if (!s->suspended && !s->resetting) {
		err = s->reset_error ?: lean_refresh(s, s->urb->transfer_buffer);
		if (!err)
			err = lean_run_locked(s, GFP_KERNEL);
		if (err)
			goto out;
	}
	s->opened = true;
out:
	mutex_unlock(&s->lifecycle);
	return err;
}

static void lean_stop(struct lean_stream *s, bool disconnect)
{
	mutex_lock(&s->lifecycle);
	if (disconnect)
		s->disconnected = true;
	s->opened = false;
	lean_drain_locked(s);
	mutex_unlock(&s->lifecycle);
}

static int lean_pause(struct lean_stream *s, bool reset)
{
	int err = 0;

	mutex_lock(&s->lifecycle);
	if (s->disconnected) {
		err = -ENODEV;
	} else {
		if (reset)
			s->resetting = true;
		else
			s->suspended = true;
		lean_drain_locked(s);
	}
	mutex_unlock(&s->lifecycle);
	return err;
}

static int lean_wake(struct lean_stream *s)
{
	int err = 0;

	mutex_lock(&s->lifecycle);
	if (s->disconnected) {
		err = -ENODEV;
		goto out;
	}
	if (!s->suspended)
		goto out;
	s->suspended = false;
	if (s->resetting)
		goto out;
	err = s->reset_error ?: lean_refresh(s, s->urb->transfer_buffer);
	if (!err && s->opened)
		err = lean_run_locked(s, GFP_NOIO);
out:
	mutex_unlock(&s->lifecycle);
	return err;
}

static int lean_recover(struct lean_stream *s, bool reset_resume)
{
	int err = -ENODEV;

	mutex_lock(&s->lifecycle);
	if (s->disconnected)
		goto out;
	if (reset_resume ? !s->suspended || s->resetting : !s->resetting) {
		err = -EINVAL;
		goto out;
	}
	/* A paired pause has already drained the stream. post_reset can run
	 * after a failed reset, so validate before issuing protocol requests.
	 */
	err = lean_refresh(s, s->urb->transfer_buffer);
	if (!err)
		err = lean_configure(s->intf);
	s->reset_error = err;
	if (reset_resume)
		s->suspended = false;
	else
		s->resetting = false;
	if (!err && !s->suspended && s->opened)
		err = lean_run_locked(s, GFP_NOIO);
out:
	mutex_unlock(&s->lifecycle);
	return err;
}

static int lean_stream_init(struct usb_interface *intf, struct lean_stream *s,
			    void *context, void (*report)(void *, const u8 *, unsigned int))
{
	const struct usb_endpoint_descriptor *ep = lean_endpoint(intf);
	u8 *data;
	int err;

	if (!ep)
		return -ENODEV;
	data = devm_kmalloc(&intf->dev, LEAN_CAPACITY, GFP_KERNEL);
	if (!data)
		return -ENOMEM;
	s->urb = usb_alloc_urb(0, GFP_KERNEL);
	if (!s->urb)
		return -ENOMEM;
	mutex_init(&s->lifecycle);
	spin_lock_init(&s->gate);
	s->intf = intf;
	s->endpoint = ep;
	s->binding = *ep;
	s->speed = interface_to_usbdev(intf)->speed;
	s->context = context;
	s->report = report;
	err = lean_refresh(s, data);
	if (!err)
		err = lean_configure(intf);
	if (err)
		usb_free_urb(s->urb);
	return err;
}

static void lean_report(void *context, const u8 *data, unsigned int length)
{
	struct input_dev *input = context;
	if (length < 0x3U)
		return;
	const u32 v0 = data[0];
	const u32 v1 = data[1];
	const u32 v2 = data[2];
	input_report_key(input, BTN_LEFT, ((((u32)(0x0U < 0x20U)) ? (v0 >> 0x0U) : 0x0U) & 0x1U));
	input_report_key(input, BTN_RIGHT, ((((u32)(0x1U < 0x20U)) ? (v0 >> 0x1U) : 0x0U) & 0x1U));
	input_report_key(input, BTN_MIDDLE, ((((u32)(0x2U < 0x20U)) ? (v0 >> 0x2U) : 0x0U) & 0x1U));
	input_report_rel(input, REL_X, v1 < 128 ? (int)v1 : (int)v1 - 256);
	input_report_rel(input, REL_Y, v2 < 128 ? (int)v2 : (int)v2 - 256);
	input_sync(input);
}

static int lean_open(struct input_dev *input)
{
	return lean_start(input_get_drvdata(input));
}

static void lean_close(struct input_dev *input)
{
	lean_stop(input_get_drvdata(input), false);
}

static int lean_probe(struct usb_interface *intf, const struct usb_device_id *id)
{
	struct lean_stream *s;
	struct input_dev *input;
	int err;

	s = devm_kzalloc(&intf->dev, sizeof(*s), GFP_KERNEL);
	if (!s)
		return -ENOMEM;
	input = input_allocate_device();
	if (!input)
		return -ENOMEM;
	err = lean_stream_init(intf, s, input, lean_report);
	if (err)
		goto free_input;
	input->name = LEAN_NAME;
	usb_to_input_id(interface_to_usbdev(intf), &input->id);
	input->dev.parent = &intf->dev;
	input->open = lean_open;
	input->close = lean_close;
	input_set_drvdata(input, s);
	input_set_capability(input, EV_KEY, BTN_LEFT);
	input_set_capability(input, EV_KEY, BTN_RIGHT);
	input_set_capability(input, EV_KEY, BTN_MIDDLE);
	input_set_capability(input, EV_REL, REL_X);
	input_set_capability(input, EV_REL, REL_Y);
	err = input_register_device(input);
	if (err) {
		usb_free_urb(s->urb);
		goto free_input;
	}
	usb_set_intfdata(intf, s);
	return 0;
free_input:
	input_free_device(input);
	return err;
}

static void lean_disconnect(struct usb_interface *intf)
{
	struct lean_stream *s = usb_get_intfdata(intf);

	usb_set_intfdata(intf, NULL);
	lean_stop(s, true);
	input_unregister_device(s->context);
	usb_free_urb(s->urb);
}

static int lean_suspend(struct usb_interface *intf, pm_message_t message)
{
	return lean_pause(usb_get_intfdata(intf), false);
}

static int lean_resume(struct usb_interface *intf)
{
	return lean_wake(usb_get_intfdata(intf));
}

static int lean_pre_reset(struct usb_interface *intf)
{
	return lean_pause(usb_get_intfdata(intf), true);
}

static int lean_post_reset(struct usb_interface *intf)
{
	return lean_recover(usb_get_intfdata(intf), false);
}

static int lean_reset_resume(struct usb_interface *intf)
{
	return lean_recover(usb_get_intfdata(intf), true);
}

static const struct usb_device_id lean_ids[] = {
	{
		.match_flags = USB_DEVICE_ID_MATCH_INT_INFO,
		.bInterfaceClass = 0x3U,
		.bInterfaceSubClass = 0x1U,
		.bInterfaceProtocol = 0x2U,
		.driver_info = 1,
	},
	{}
};
MODULE_DEVICE_TABLE(usb, lean_ids);

static struct usb_driver lean_driver = {
	.name = LEAN_NAME,
	.id_table = lean_ids,
	.no_dynamic_id = 1,
	.probe = lean_probe,
	.disconnect = lean_disconnect,
	.suspend = lean_suspend,
	.resume = lean_resume,
	.pre_reset = lean_pre_reset,
	.post_reset = lean_post_reset,
	.reset_resume = lean_reset_resume,
};
module_usb_driver(lean_driver);
MODULE_DESCRIPTION("Lean USB interrupt input driver");
MODULE_LICENSE("GPL");
