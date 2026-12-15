// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <time.h>

typedef uint8_t u8;
typedef int64_t loff_t;
typedef struct { unsigned int wakeups; } wait_queue_head_t;

#define __user
#define GFP_KERNEL 0U
#define USB_ENDPOINT_NUMBER_MASK 15U
#define USB_DIR_IN 0x80U
#define READ_ONCE(value) __atomic_load_n(&(value), __ATOMIC_RELAXED)
#define WRITE_ONCE(value, next) __atomic_store_n(&(value), (next), __ATOMIC_RELAXED)

struct list_head { void *unused; };
struct kref { unsigned int unused; };
struct mutex { pthread_mutex_t lock; };
struct file { void *private_data; int f_flags; };
struct usb_device { int unused; };
struct usb_interface { struct usb_device *device; int bulk_error; };
struct usb_anchor { unsigned int count; };
struct completion { struct urb *urb; bool done; };

struct urb {
	struct usb_anchor *anchor;
	struct completion *context;
	void (*complete)(struct urb *);
	u8 *buffer;
	unsigned int pipe, length, actual_length;
	int status;
	bool in_flight, callback_running;
};

static struct mutex hcd_lock = { PTHREAD_MUTEX_INITIALIZER };
static pthread_cond_t hcd_changed = PTHREAD_COND_INITIALIZER;

static struct {
	struct urb *last_submitted;
	struct timespec deadline;
	unsigned int urbs, buffers, checks, submits, unanchors, kills, waits;
	unsigned int copy_reads, copy_writes, actual;
	int submit_error, status;
	long waited;
	bool fail_urb, fail_buffer, fail_copy;
	bool pause_waiters, manual_giveback, hold_tail, waiting_for_tail;
	u8 out[8];
	unsigned int out_length;
} hcd;

#define DECLARE_COMPLETION_ONSTACK(name) struct completion name = { 0 }
#define mutex_lock(m) assert(!pthread_mutex_lock(&(m)->lock))
#define mutex_unlock(m) assert(!pthread_mutex_unlock(&(m)->lock))
#define interface_to_usbdev(intf) ((intf)->device)
#define msecs_to_jiffies(ms) (ms)
#define wake_up_all(drained) ((drained)->wakeups++)

static const u8 input_packet[] = {
	0x7e, 0xe7, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc,
	0xde, 0xf0, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab,
};

static void hcd_signal(void)
{
	assert(!pthread_cond_broadcast(&hcd_changed));
}

static void hcd_wait(void)
{
	assert(!pthread_cond_timedwait(&hcd_changed, &hcd_lock.lock, &hcd.deadline));
}

static int lean_bulk_check(struct usb_interface *intf)
{
	hcd.checks++;
	return intf->bulk_error;
}

static unsigned int usb_sndbulkpipe(struct usb_device *dev, unsigned int ep)
{
	assert(dev && ep <= USB_ENDPOINT_NUMBER_MASK);
	return ep;
}

static unsigned int usb_rcvbulkpipe(struct usb_device *dev, unsigned int ep)
{
	return usb_sndbulkpipe(dev, ep) | USB_DIR_IN;
}

static void *kmalloc(size_t length, unsigned int flags)
{
	u8 *buffer;

	if (hcd.fail_buffer)
		return NULL;
	buffer = malloc(length);
	assert(buffer);
	memset(buffer, 0xcc, length);
	mutex_lock(&hcd_lock);
	hcd.buffers++;
	mutex_unlock(&hcd_lock);
	return buffer;
}

static void kfree(void *buffer)
{
	mutex_lock(&hcd_lock);
	assert(hcd.buffers);
	hcd.buffers--;
	mutex_unlock(&hcd_lock);
	free(buffer);
}

static size_t copy_from_user(void *dst, const void *src, size_t length)
{
	hcd.copy_writes++;
	if (hcd.fail_copy)
		return length;
	memcpy(dst, src, length);
	return 0;
}

static size_t copy_to_user(void *dst, const void *src, size_t length)
{
	mutex_lock(&hcd_lock);
	hcd.copy_reads++;
	mutex_unlock(&hcd_lock);
	if (hcd.fail_copy)
		return length;
	memcpy(dst, src, length);
	return 0;
}

static struct urb *usb_alloc_urb(int iso_packets, unsigned int flags)
{
	struct urb *urb;

	if (hcd.fail_urb)
		return NULL;
	urb = calloc(1, sizeof(*urb));
	assert(urb);
	mutex_lock(&hcd_lock);
	hcd.urbs++;
	mutex_unlock(&hcd_lock);
	return urb;
}

static void usb_free_urb(struct urb *urb)
{
	mutex_lock(&hcd_lock);
	assert(hcd.urbs && !urb->anchor && !urb->in_flight && !urb->callback_running);
	hcd.urbs--;
	mutex_unlock(&hcd_lock);
	free(urb);
}

static void usb_fill_bulk_urb(struct urb *urb, struct usb_device *dev, unsigned int pipe,
			      void *buffer, unsigned int length, void (*callback)(struct urb *),
			      struct completion *done)
{
	assert(dev && (pipe == 0x83 || pipe == 4));
	urb->pipe = pipe;
	urb->buffer = buffer;
	urb->length = length;
	urb->complete = callback;
	urb->context = done;
	done->urb = urb;
}

static void usb_anchor_urb(struct urb *urb, struct usb_anchor *anchor)
{
	mutex_lock(&hcd_lock);
	assert(!urb->anchor);
	urb->anchor = anchor;
	anchor->count++;
	mutex_unlock(&hcd_lock);
}

static void unanchor_locked(struct urb *urb)
{
	assert(urb->anchor && urb->anchor->count);
	urb->anchor->count--;
	urb->anchor = NULL;
}

static void usb_unanchor_urb(struct urb *urb)
{
	mutex_lock(&hcd_lock);
	hcd.unanchors++;
	unanchor_locked(urb);
	mutex_unlock(&hcd_lock);
}

static int usb_submit_urb(struct urb *urb, unsigned int flags)
{
	mutex_lock(&hcd_lock);
	assert(urb->anchor && urb->buffer && urb->length);
	hcd.submits++;
	if (!hcd.submit_error) {
		urb->in_flight = true;
		hcd.last_submitted = urb;
		if (urb->pipe & USB_DIR_IN) {
			assert(urb->length == 16);
		} else {
			assert(urb->length <= sizeof(hcd.out));
			hcd.out_length = urb->length;
			memcpy(hcd.out, urb->buffer, urb->length);
		}
	}
	mutex_unlock(&hcd_lock);
	return hcd.submit_error;
}

static void complete(struct completion *done)
{
	mutex_lock(&hcd_lock);
	done->done = true;
	hcd_signal();
	mutex_unlock(&hcd_lock);
}

/* USB core removes the anchor before invoking the completion callback. */
static void giveback_locked(struct urb *urb, int status, unsigned int actual)
{
	assert(urb->in_flight);
	unanchor_locked(urb);
	urb->in_flight = false;
	urb->callback_running = true;
	urb->status = status;
	urb->actual_length = actual;
	if (urb->pipe & USB_DIR_IN) {
		assert(urb->length >= sizeof(input_packet));
		memcpy(urb->buffer, input_packet, sizeof(input_packet));
	}
	mutex_unlock(&hcd_lock);
	urb->complete(urb);
	mutex_lock(&hcd_lock);
	while (hcd.hold_tail)
		hcd_wait();
	urb->callback_running = false;
	hcd_signal();
}

static long wait_for_completion_interruptible_timeout(struct completion *done,
						     unsigned int timeout)
{
	assert(timeout == 500);
	mutex_lock(&hcd_lock);
	hcd.waits++;
	hcd_signal();
	while (hcd.pause_waiters || (hcd.manual_giveback && !done->done))
		hcd_wait();
	if (!hcd.manual_giveback && hcd.waited > 0)
		giveback_locked(done->urb, hcd.status, hcd.actual);
	mutex_unlock(&hcd_lock);
	return hcd.waited;
}

static void usb_kill_urb(struct urb *urb)
{
	mutex_lock(&hcd_lock);
	hcd.kills++;
	if (urb->in_flight)
		giveback_locked(urb, -ENOENT, 0);
	if (urb->callback_running) {
		hcd.waiting_for_tail = true;
		hcd_signal();
	}
	while (urb->callback_running)
		hcd_wait();
	mutex_unlock(&hcd_lock);
}

static void check_result(bool dead, long waited, int status, unsigned int actual,
			 unsigned int requested, bool write, int expected);

#include "usb_channel_cases.inc"

static void check_result(bool dead, long waited, int status, unsigned int actual,
			 unsigned int requested, bool write, int expected)
{
	assert(lean_transfer_result(dead, waited, status, actual, requested, write) == expected);
}

struct fixture {
	struct lean_channel ch;
	struct usb_device dev;
	struct usb_interface intf;
	struct file file;
};

static void init(struct fixture *f)
{
	memset(&hcd, 0, sizeof(hcd));
	assert(timespec_get(&hcd.deadline, TIME_UTC) == TIME_UTC);
	hcd.deadline.tv_sec += 10;
	hcd.waited = 1;
	hcd.actual = 6;
	memset(f, 0, sizeof(*f));
	assert(!pthread_mutex_init(&f->ch.gate.lock, NULL));
	f->intf.device = &f->dev;
	f->ch.intf = &f->intf;
	f->file.private_data = &f->ch;
}

static void finish(struct fixture *f)
{
	assert(!f->ch.active && !f->ch.pending.count && !hcd.urbs && !hcd.buffers);
	assert(!pthread_mutex_destroy(&f->ch.gate.lock));
}

static void check_untouched(const u8 *buffer, size_t length)
{
	for (size_t i = 0; i < length; i++)
		assert(buffer[i] == 0x6c);
}

static void check_packets(void)
{
	static const char output[] = "abcdef";
	static const u8 outgoing[] = { 0x55, 0xa3, 'a', 'b', 'c', 'd', 'e', 'f' };
	struct fixture f;
	u8 dst[LEAN_RX_LIMIT + 2];

	init(&f);
	memset(dst, 0x6c, sizeof(dst));
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == 4);
	assert(memcmp(dst, input_packet + 2, 4) == 0);
	check_untouched(dst + 4, sizeof(dst) - 4);
	assert(hcd.copy_reads == 1);
	hcd.actual = sizeof(input_packet);
	assert(lean_read(&f.file, (char *)dst, LEAN_RX_LIMIT, NULL) == LEAN_RX_LIMIT);
	assert(memcmp(dst, input_packet + LEAN_RX_SKIP, LEAN_RX_LIMIT) == 0);
	check_untouched(dst + LEAN_RX_LIMIT, sizeof(dst) - LEAN_RX_LIMIT);

	hcd.actual = sizeof(outgoing);
	assert(lean_write(&f.file, output, sizeof(output) - 1, NULL) == LEAN_TX_LIMIT);
	assert(hcd.out_length == sizeof(outgoing));
	assert(memcmp(hcd.out, outgoing, sizeof(outgoing)) == 0);
	assert(hcd.submits == 3 && hcd.kills == 3 && f.ch.drained.wakeups == 3);
	finish(&f);
}

static void check_rejected_calls(void)
{
	struct fixture f;

	init(&f);
	assert(lean_read(&f.file, NULL, 0, NULL) == 0);
	assert(lean_write(&f.file, NULL, 0, NULL) == 0);
	assert(lean_read(&f.file, NULL, LEAN_RX_LIMIT - 1, NULL) == -EMSGSIZE);
	assert(lean_write(&f.file, NULL, SIZE_MAX, NULL) == -EMSGSIZE);
	f.file.f_flags = O_NONBLOCK;
	assert(lean_read(&f.file, NULL, LEAN_RX_LIMIT, NULL) == -EOPNOTSUPP);
	assert(lean_write(&f.file, NULL, LEAN_TX_LIMIT, NULL) == -EOPNOTSUPP);
	f.file.f_flags = 0;
	f.ch.dead = true;
	assert(lean_read(&f.file, NULL, LEAN_RX_LIMIT, NULL) == -ENODEV);
	assert(lean_write(&f.file, NULL, LEAN_TX_LIMIT, NULL) == -ENODEV);
	assert(!hcd.submits && !hcd.checks && !hcd.copy_reads && !hcd.copy_writes);
	finish(&f);
}

static void check_admission_errors(void)
{
	struct fixture f;
	u8 dst[LEAN_RX_LIMIT];

	init(&f);
	memset(dst, 0x6c, sizeof(dst));
	hcd.fail_buffer = true;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -ENOMEM);
	assert(lean_write(&f.file, "a", 1, NULL) == -ENOMEM);
	hcd.fail_buffer = false;
	hcd.fail_urb = true;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -ENOMEM);
	hcd.fail_urb = false;
	f.ch.dead = true;
	assert(lean_transfer(&f.ch, false, dst, sizeof(dst)) == -ENODEV);
	f.ch.dead = false;
	f.intf.bulk_error = -ENODEV;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -ENODEV);
	f.intf.bulk_error = 0;
	hcd.fail_copy = true;
	assert(lean_write(&f.file, "a", 1, NULL) == -EFAULT);
	hcd.fail_copy = false;
	assert(hcd.checks == 1 && !hcd.submits);

	hcd.submit_error = -EPIPE;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -EPIPE);
	assert(hcd.submits == 1 && hcd.unanchors == 1 && f.ch.drained.wakeups == 1);
	assert(!hcd.kills && !hcd.waits && !hcd.copy_reads);
	check_untouched(dst, sizeof(dst));

	hcd.submit_error = 0;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == 4);
	finish(&f);
}

static void check_read_errors(void)
{
	static const struct {
		long waited;
		int status;
		unsigned int actual;
		int expected;
	} cases[] = {
		{ 1, -EPIPE, 6, -EPIPE },
		{ 1, 1, 6, -EIO },
		{ 1, 0, LEAN_BULK_RX_PACKET + 1, -EOVERFLOW },
		{ 1, 0, LEAN_RX_SKIP, -ENODATA },
		{ 0, 0, 6, -ETIMEDOUT },
		{ -512, 0, 6, -EINTR }, /* Linux -ERESTARTSYS */
	};
	struct fixture f;
	u8 dst[LEAN_RX_LIMIT];

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		init(&f);
		memset(dst, 0x6c, sizeof(dst));
		hcd.waited = cases[i].waited;
		hcd.status = cases[i].status;
		hcd.actual = cases[i].actual;
		assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == cases[i].expected);
		assert(hcd.submits == 1 && hcd.kills == 1 && !hcd.copy_reads);
		check_untouched(dst, sizeof(dst));
		finish(&f);
	}

	init(&f);
	hcd.fail_copy = true;
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -EFAULT);
	assert(hcd.copy_reads == 1 && hcd.kills == 1);
	finish(&f);
}

static void check_out_errors(void)
{
	struct fixture f;

	init(&f);
	hcd.actual = LEAN_TX_HEADER;
	assert(lean_write(&f.file, "a", 1, NULL) == -EIO);
	assert(hcd.submits == 1 && hcd.kills == 1);
	hcd.waited = -512;
	hcd.actual = LEAN_TX_HEADER + 1;
	assert(lean_write(&f.file, "b", 1, NULL) == -EINTR);
	assert(hcd.submits == 2 && hcd.kills == 2);
	finish(&f);
}

struct reader {
	struct file *file;
	u8 dst[LEAN_RX_LIMIT];
	ssize_t result;
};

static void *read_packet(void *data)
{
	struct reader *reader = data;

	reader->result = lean_read(reader->file, (char *)reader->dst, sizeof(reader->dst), NULL);
	return NULL;
}

static void *complete_packet(void *data)
{
	mutex_lock(&hcd_lock);
	giveback_locked(hcd.last_submitted, hcd.status, hcd.actual);
	mutex_unlock(&hcd_lock);
	return NULL;
}

static void check_full_channel(void)
{
	struct reader readers[LEAN_DEPTH] = { 0 };
	pthread_t threads[LEAN_DEPTH];
	struct fixture f;
	u8 dst[LEAN_RX_LIMIT];

	init(&f);
	hcd.pause_waiters = true;
	for (size_t i = 0; i < LEAN_DEPTH; i++) {
		readers[i].file = &f.file;
		assert(!pthread_create(&threads[i], NULL, read_packet, &readers[i]));
	}
	mutex_lock(&hcd_lock);
	while (hcd.waits < LEAN_DEPTH)
		hcd_wait();
	assert(f.ch.pending.count == LEAN_DEPTH);
	mutex_unlock(&hcd_lock);
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == -EAGAIN);

	mutex_lock(&hcd_lock);
	assert(hcd.submits == LEAN_DEPTH);
	hcd.pause_waiters = false;
	hcd_signal();
	mutex_unlock(&hcd_lock);
	for (size_t i = 0; i < LEAN_DEPTH; i++) {
		assert(!pthread_join(threads[i], NULL));
		assert(readers[i].result == 4);
		assert(memcmp(readers[i].dst, input_packet + 2, 4) == 0);
	}
	assert(hcd.kills == LEAN_DEPTH && f.ch.drained.wakeups == 1);
	assert(lean_read(&f.file, (char *)dst, sizeof(dst), NULL) == 4);
	finish(&f);
}

static void check_callback_tail(void)
{
	struct fixture f;
	struct reader reader = { .file = &f.file };
	pthread_t read_thread, callback_thread;

	init(&f);
	memset(reader.dst, 0x6c, sizeof(reader.dst));
	hcd.manual_giveback = true;
	hcd.hold_tail = true;
	assert(!pthread_create(&read_thread, NULL, read_packet, &reader));
	mutex_lock(&hcd_lock);
	while (!hcd.waits)
		hcd_wait();
	mutex_unlock(&hcd_lock);
	assert(!pthread_create(&callback_thread, NULL, complete_packet, NULL));

	mutex_lock(&hcd_lock);
	while (!hcd.waiting_for_tail)
		hcd_wait();
	assert(!f.ch.pending.count && hcd.urbs == 1 && hcd.buffers == 1 && !hcd.copy_reads);
	mutex_unlock(&hcd_lock);
	assert(!pthread_mutex_trylock(&f.ch.gate.lock));
	assert(f.ch.active == 1 && !f.ch.drained.wakeups);
	WRITE_ONCE(f.ch.dead, true);
	mutex_unlock(&f.ch.gate);

	mutex_lock(&hcd_lock);
	hcd.hold_tail = false;
	hcd_signal();
	mutex_unlock(&hcd_lock);
	assert(!pthread_join(callback_thread, NULL));
	assert(!pthread_join(read_thread, NULL));
	assert(reader.result == -ENODEV && f.ch.drained.wakeups == 1);
	assert(!hcd.copy_reads);
	check_untouched(reader.dst, sizeof(reader.dst));
	finish(&f);
}

int main(void)
{
	run_policy_cases();
	check_packets();
	check_rejected_calls();
	check_admission_errors();
	check_read_errors();
	check_out_errors();
	check_full_channel();
	check_callback_tail();
	puts("USB channel host tests passed");
	return 0;
}
