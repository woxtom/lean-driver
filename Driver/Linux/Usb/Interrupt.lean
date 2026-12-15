import Driver.Linux.Usb.Interface
import Driver.Subsystems.Usb.Interrupt

namespace Driver.Linux.Usb

open Driver.Usb

/-- Host differential tests use the same completion predicates as the URB.
The transport supplies the status, actual length and buffer ownership. -/
def emitPolicy (s : InterruptStream) : String :=
  lines ["static bool lean_terminal(int status)", "{",
    tab ++ "return " ++ " || ".intercalate
      (AsyncRequest.terminalStatuses.map (fun e => s!"status == {e}")) ++ ";", "}", "",
    "static bool lean_deliver(int status, unsigned int length)", "{",
    tab ++ s!"return !status && length >= {s.width}U && length <= {s.capacity.val}U;",
    "}", ""]

private def setupName (i : Nat) := s!"lean_setup_{i}"

private def emitSetup (s : InterruptStream) : String :=
  String.join (s.setup.zipIdx.map (fun (r, i) => emitControlOutNoData (setupName i) r)) ++
  lines ["static int lean_configure(struct usb_interface *intf)", "{"] ++
  (if s.setup.isEmpty then "" else indented "int err;" ++ line "") ++
  String.join (s.setup.zipIdx.map (fun (_, i) =>
    indented s!"err = {setupName i}(intf);" ++ indented "if (err)" ++
    cLine (tab ++ tab) "return err;")) ++
  indented "return 0;" ++ lines ["}", ""]

/-- Single interrupt-IN request. The sink runs in the atomic completion
section and must not sleep. The USB core maps the kmalloc-backed buffer. -/
def emitStream (s : InterruptStream) : String :=
  line ("#define LEAN_CAPACITY " ++ wordLiteral s.capacity.val) ++
  emitPolicy s ++ emitInterruptInSelector "lean_endpoint" s.endpoint ++ emitSetup s ++
r#"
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

"#

end Driver.Linux.Usb
