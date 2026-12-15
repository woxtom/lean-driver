// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8;
typedef unsigned int gfp_t;
typedef pthread_mutex_t spinlock_t;

enum { GFP_KERNEL, GFP_NOIO, GFP_ATOMIC };
enum usb_device_speed { USB_SPEED_FULL, USB_SPEED_HIGH };
enum { USB_STATE_NOTATTACHED, USB_STATE_CONFIGURED };

struct mutex { pthread_mutex_t lock; };
#define mutex_init(m) assert(!pthread_mutex_init(&(m)->lock, NULL))
#define mutex_lock(m) assert(!pthread_mutex_lock(&(m)->lock))
#define mutex_unlock(m) assert(!pthread_mutex_unlock(&(m)->lock))
#define spin_lock_init(s) assert(!pthread_mutex_init(s, NULL))
#define spin_lock_irqsave(s, flags) do { (flags) = 0; assert(!pthread_mutex_lock(s)); } while (0)
#define spin_unlock_irqrestore(s, flags) do { (void)(flags); assert(!pthread_mutex_unlock(s)); } while (0)
#define min_t(type, a, b) ((type)(a) < (type)(b) ? (type)(a) : (type)(b))
#define READ_ONCE(value) (value)
#define might_sleep() ((void)0)

struct usb_endpoint_descriptor {
	u8 bEndpointAddress, bmAttributes, bInterval;
	uint16_t wMaxPacketSize;
};

struct usb_host_endpoint {
	struct usb_endpoint_descriptor desc;
	bool enabled;
};

struct usb_host_interface {
	struct { u8 bNumEndpoints, bInterfaceNumber; } desc;
	struct usb_host_endpoint *endpoint;
};

struct usb_device {
	int state;
	enum usb_device_speed speed;
	unsigned int devnum;
	struct usb_host_endpoint *ep_in[16];
};

struct usb_interface {
	struct { void *allocation; } dev;
	struct usb_device *parent;
	struct usb_host_interface *cur_altsetting;
};

struct urb {
	struct usb_device *dev;
	struct usb_host_endpoint *ep;
	unsigned int pipe;
	void *transfer_buffer, *context;
	unsigned int transfer_buffer_length, actual_length, interval;
	int status;
	void (*complete)(struct urb *);
	bool active;
	unsigned int callbacks;
};

static struct {
	pthread_mutex_t lock;
	pthread_cond_t changed;
	unsigned int setups, submits, reports;
	int setup_error, submit_error;
	bool at_tail, return_tail, waiting_for_tail, paused;
} hcd = { .lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER };

#define interface_to_usbdev(intf) ((intf)->parent)
#define usb_endpoint_num(ep) ((ep)->bEndpointAddress & 15U)
#define usb_endpoint_maxp(ep) ((ep)->wMaxPacketSize & 2047U)
#define usb_endpoint_is_int_in(ep) (((ep)->bEndpointAddress & 128U) && ((ep)->bmAttributes & 3U) == 3U)
#define usb_rcvintpipe(dev, endpoint) (((dev)->devnum << 4) | (endpoint))
#define usb_sndctrlpipe(dev, endpoint) (endpoint)
#define devm_kmalloc(dev, length, flags) ((dev)->allocation = malloc(length))
#define usb_alloc_urb(iso_packets, flags) calloc(1, sizeof(struct urb))
#define usb_free_urb(urb) free(urb)

static struct usb_host_endpoint *usb_pipe_endpoint(struct usb_device *dev, unsigned int pipe)
{
	return dev->ep_in[pipe & 15];
}

static int usb_control_msg(struct usb_device *dev, unsigned int pipe, u8 request,
			   u8 type, unsigned int value, unsigned int index, void *data,
			   unsigned int length, unsigned int timeout)
{
	assert(dev->state == USB_STATE_CONFIGURED);
	assert(pipe == 0 && request == 0x0b && type == 0x21 && value == 0 && index == 2);
	assert(!data && length == 0 && timeout == 1000);
	hcd.setups++;
	return hcd.setup_error;
}

static void usb_fill_int_urb(struct urb *urb, struct usb_device *dev, unsigned int pipe,
			     void *data, unsigned int length, void (*complete)(struct urb *),
			     void *context, unsigned int interval)
{
	assert(!urb->active && !urb->callbacks);
	urb->dev = dev;
	urb->pipe = pipe;
	urb->transfer_buffer = data;
	urb->transfer_buffer_length = length;
	urb->complete = complete;
	urb->context = context;
	urb->interval = dev->speed == USB_SPEED_HIGH ? 1U << (interval - 1) : interval;
}

static int usb_submit_urb(struct urb *urb, gfp_t flags)
{
	assert(flags == GFP_KERNEL || flags == GFP_NOIO || flags == GFP_ATOMIC);
	assert(!pthread_mutex_lock(&hcd.lock));
	assert(urb->dev->state == USB_STATE_CONFIGURED && !urb->active);
	urb->ep = usb_pipe_endpoint(urb->dev, urb->pipe);
	assert(urb->ep && urb->ep->enabled);
	hcd.submits++;
	urb->active = !hcd.submit_error;
	assert(!pthread_mutex_unlock(&hcd.lock));
	return hcd.submit_error;
}

/* Giveback drops hardware ownership before calling the atomic handler.
 * usb_kill_urb can race with the return of a handler that resubmitted. */
static void giveback_locked(struct urb *urb, int status, bool hold_tail)
{
	assert(urb->active);
	urb->active = false;
	urb->callbacks++;
	urb->status = status;
	urb->actual_length = status ? 0 : 3;
	assert(!pthread_mutex_unlock(&hcd.lock));
	urb->complete(urb);
	assert(!pthread_mutex_lock(&hcd.lock));
	if (hold_tail) {
		hcd.at_tail = true;
		assert(!pthread_cond_broadcast(&hcd.changed));
		while (!hcd.return_tail)
			assert(!pthread_cond_wait(&hcd.changed, &hcd.lock));
	}
	urb->callbacks--;
	assert(!pthread_cond_broadcast(&hcd.changed));
}

static void usb_kill_urb(struct urb *urb)
{
	assert(!pthread_mutex_lock(&hcd.lock));
	if (urb->active)
		giveback_locked(urb, -ENOENT, false);
	if (urb->callbacks) {
		hcd.waiting_for_tail = true;
		assert(!pthread_cond_broadcast(&hcd.changed));
	}
	while (urb->callbacks)
		assert(!pthread_cond_wait(&hcd.changed, &hcd.lock));
	assert(!pthread_mutex_unlock(&hcd.lock));
}

#include "usb_stream_lifecycle_cases.inc"

struct fixture {
	struct usb_device dev;
	struct usb_host_endpoint endpoint, sibling;
	struct usb_host_interface alt;
	struct usb_interface intf;
	struct lean_stream stream;
};

static void report(void *context, const u8 *data, unsigned int length)
{
	struct fixture *f = context;

	assert(data == f->stream.urb->transfer_buffer && length == 3);
	hcd.reports++;
}

static void prepare(struct fixture *f)
{
	memset(f, 0, sizeof(*f));
	hcd.setups = hcd.submits = hcd.reports = 0;
	hcd.setup_error = hcd.submit_error = 0;
	hcd.at_tail = hcd.return_tail = hcd.waiting_for_tail = hcd.paused = false;
	f->endpoint = (struct usb_host_endpoint){ { 0x81, 3, 4, 5 }, true };
	f->sibling = f->endpoint;
	f->dev = (struct usb_device){ USB_STATE_CONFIGURED, USB_SPEED_HIGH, 4, { [1] = &f->endpoint } };
	f->alt = (struct usb_host_interface){ { 1, 2 }, &f->endpoint };
	f->intf.parent = &f->dev;
	f->intf.cur_altsetting = &f->alt;
}

static void init(struct fixture *f)
{
	prepare(f);
	assert(!lean_stream_init(&f->intf, &f->stream, f, report));
	assert(f->stream.urb->transfer_buffer_length == 5 && f->stream.urb->interval == 8);
	assert(hcd.setups == 1 && hcd.submits == 0);
}

static void destroy(struct fixture *f, bool initialized)
{
	if (initialized) {
		lean_stop(&f->stream, true);
		assert(!f->stream.urb->active && !f->stream.urb->callbacks);
		usb_free_urb(f->stream.urb);
	}
	assert(!pthread_mutex_destroy(&f->stream.lifecycle.lock));
	assert(!pthread_mutex_destroy(&f->stream.gate));
	free(f->intf.dev.allocation);
}

static void suspend_and_reset(struct fixture *f)
{
	struct lean_stream *s = &f->stream;

	init(f);
	assert(!lean_pause(s, false));
	assert(!lean_start(s) && s->opened && !s->running && hcd.submits == 0);
	lean_stop(s, false);
	assert(!lean_wake(s) && !s->opened && hcd.submits == 0);
	assert(!lean_start(s) && s->urb->active && hcd.submits == 1);
	assert(!lean_pause(s, false) && s->opened && !s->urb->active);
	assert(!lean_wake(s) && s->urb->active && hcd.submits == 2 && hcd.setups == 1);
	assert(!lean_wake(s) && hcd.submits == 2);
	assert(!lean_pause(s, true) && !s->urb->active);
	f->dev.devnum++;
	assert(!lean_recover(s, false) && s->urb->active && hcd.submits == 3 && hcd.setups == 2);
	assert(s->urb->pipe == usb_rcvintpipe(&f->dev, 1));
	assert(!lean_pause(s, true));
	lean_stop(s, false);
	assert(!lean_recover(s, false) && !s->urb->active && hcd.submits == 3 && hcd.setups == 3);
	assert(!lean_pause(s, false));
	assert(!lean_start(s) && !s->urb->active);
	assert(!lean_recover(s, true) && s->urb->active && hcd.submits == 4 && hcd.setups == 4);
	assert(!lean_pause(s, false));
	lean_stop(s, true);
	assert(lean_wake(s) == -ENODEV && lean_start(s) == -ENODEV && hcd.submits == 4);
	destroy(f, true);
}

static void ownership_and_errors(struct fixture *f)
{
	struct lean_stream *s = &f->stream;

	prepare(f);
	f->dev.ep_in[1] = &f->sibling;
	assert(lean_stream_init(&f->intf, s, f, report) == -ENODEV && hcd.setups == 0);
	destroy(f, false);

	init(f);
	assert(!lean_start(s));
	assert(!lean_pause(s, true));
	f->dev.ep_in[1] = &f->sibling;
	assert(lean_recover(s, false) == -ENODEV && !s->running && hcd.setups == 1);
	assert(!lean_pause(s, true));
	f->dev.ep_in[1] = &f->endpoint;
	f->endpoint.enabled = false;
	assert(lean_recover(s, false) == -ENODEV && hcd.setups == 1);
	f->endpoint.enabled = true;
	assert(!lean_pause(s, true));
	f->endpoint.desc.bInterval++;
	assert(lean_recover(s, false) == -ENODEV && hcd.setups == 1);
	f->endpoint.desc.bInterval--;
	assert(!lean_pause(s, true));
	f->dev.state = USB_STATE_NOTATTACHED;
	assert(lean_recover(s, false) == -ENODEV && hcd.setups == 1);
	f->dev.state = USB_STATE_CONFIGURED;
	assert(!lean_pause(s, false));
	hcd.setup_error = -EPIPE;
	assert(lean_recover(s, true) == -EPIPE && hcd.setups == 2 && !s->running);
	assert(!lean_pause(s, false));
	assert(lean_wake(s) == -EPIPE && hcd.setups == 2 && hcd.submits == 1);
	lean_stop(s, false);
	assert(lean_start(s) == -EPIPE && !s->opened);
	assert(!lean_pause(s, true));
	hcd.setup_error = 0;
	assert(!lean_recover(s, false) && hcd.setups == 3 && hcd.submits == 1);
	hcd.submit_error = -ENOSPC;
	assert(lean_start(s) == -ENOSPC && !s->opened && !s->running);
	hcd.submit_error = 0;
	assert(!lean_start(s) && s->running);
	assert(!lean_pause(s, false));
	hcd.submit_error = -ENOSPC;
	assert(lean_wake(s) == -ENOSPC && s->opened && !s->running);
	hcd.submit_error = 0;
	lean_stop(s, false);
	assert(!lean_start(s) && s->running);
	unsigned int submits = hcd.submits;
	f->dev.ep_in[1] = &f->sibling;
	assert(!pthread_mutex_lock(&hcd.lock));
	giveback_locked(s->urb, 0, false);
	assert(!pthread_mutex_unlock(&hcd.lock));
	assert(hcd.reports == 1 && hcd.submits == submits && !s->running);
	destroy(f, true);
}

static void *complete_in_thread(void *arg)
{
	assert(!pthread_mutex_lock(&hcd.lock));
	giveback_locked(arg, 0, true);
	assert(!pthread_mutex_unlock(&hcd.lock));
	return NULL;
}

static void *suspend_in_thread(void *arg)
{
	assert(!lean_pause(arg, false));
	assert(!pthread_mutex_lock(&hcd.lock));
	hcd.paused = true;
	assert(!pthread_cond_broadcast(&hcd.changed));
	assert(!pthread_mutex_unlock(&hcd.lock));
	return NULL;
}

static void callback_tail(struct fixture *f)
{
	pthread_t completion, suspend;

	init(f);
	assert(!lean_start(&f->stream));
	assert(!pthread_create(&completion, NULL, complete_in_thread, f->stream.urb));
	assert(!pthread_mutex_lock(&hcd.lock));
	while (!hcd.at_tail)
		assert(!pthread_cond_wait(&hcd.changed, &hcd.lock));
	assert(hcd.reports == 1 && hcd.submits == 2);
	assert(!pthread_create(&suspend, NULL, suspend_in_thread, &f->stream));
	while (!hcd.waiting_for_tail && !hcd.paused)
		assert(!pthread_cond_wait(&hcd.changed, &hcd.lock));
	assert(!hcd.paused && !f->stream.urb->active && f->stream.urb->callbacks == 1);
	hcd.return_tail = true;
	assert(!pthread_cond_broadcast(&hcd.changed));
	assert(!pthread_mutex_unlock(&hcd.lock));
	assert(!pthread_join(completion, NULL));
	assert(!pthread_join(suspend, NULL));
	assert(hcd.paused && hcd.reports == 1 && hcd.submits == 2);
	assert(!lean_wake(&f->stream) && hcd.submits == 3);
	destroy(f, true);
}

int main(void)
{
	struct fixture f;

	suspend_and_reset(&f);
	ownership_and_errors(&f);
	callback_tail(&f);
	puts("Generated USB stream lifecycle gates and drains transfers across sleep and reset");
	return 0;
}
