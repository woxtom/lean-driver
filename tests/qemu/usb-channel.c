// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

#include "usb-host.h"

#define CHANNEL_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-channel/"
#define BULK_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-bulk-loopback/"
#define CHANNEL_PROC "/usb-channel-proc"
#define PACKET_SIZE 64
#define PAYLOAD_SIZE (PACKET_SIZE - 2)
#define QUEUE_DEPTH 4

struct read_result {
	ssize_t length;
	int error;
	unsigned char data[PAYLOAD_SIZE];
};

struct readers {
	pid_t pid[QUEUE_DEPTH];
	int results;
	unsigned int count;
};

static bool fail(const char *what)
{
	fprintf(stderr, "lean-usb-channel: %s\n", what);
	return false;
}

static bool expect_error(ssize_t result, int wanted, const char *what)
{
	if (result == -1 && errno == wanted)
		return true;
	fprintf(stderr, "lean-usb-channel: %s returned %zd, errno %d (expected %d)\n",
		what, result, errno, wanted);
	return false;
}

static bool load_channel(void)
{
	const char *path = "/lean-usb-channel.ko";
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	bool loaded;

	if (fd < 0) {
		perror(path);
		return false;
	}
	loaded = syscall(SYS_finit_module, fd, "", 0) == 0;
	if (!loaded)
		perror(path);
	close(fd);
	return loaded;
}

static bool write_interface(const char *path, const char *interface)
{
	size_t length = strlen(interface);
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	ssize_t written;

	if (fd < 0) {
		perror(path);
		return false;
	}
	written = write(fd, interface, length);
	if (written < 0)
		perror(path);
	else if ((size_t)written != length)
		fprintf(stderr, "%s: short write\n", path);
	close(fd);
	return written == (ssize_t)length;
}

static int open_channel(const char *interface, char *node, size_t size)
{
	char pattern[128];
	glob_t matches = {0};
	const char *name;
	int fd = -1;

	snprintf(pattern, sizeof(pattern), CHANNEL_DRIVER_DIR "%s/usbmisc/lean-usb-channel*", interface);
	if (glob(pattern, 0, NULL, &matches) != 0 || matches.gl_pathc != 1) {
		fail("expected one character device under the USB interface");
		goto out;
	}
	name = strrchr(matches.gl_pathv[0], '/') + 1;
	if (snprintf(node, size, "/dev/%s", name) >= (int)size) {
		fail("character device path is too long");
		goto out;
	}
	fd = open(node, O_RDWR | O_CLOEXEC);
	if (fd < 0)
		perror(node);
out:
	globfree(&matches);
	return fd;
}

static ssize_t read_payload(int fd, unsigned char *data, size_t size)
{
	ssize_t length;

	/* A status-only FTDI reply carries no payload. */
	for (unsigned int attempt = 0; attempt < 8; attempt++) {
		length = read(fd, data, size);
		if (length != -1 || errno != ENODATA)
			return length;
	}
	return -1;
}

static bool exchange(int fd, const unsigned char *sent, size_t length)
{
	unsigned char received[PACKET_SIZE];
	size_t used = 0;

	if (write(fd, sent, length) != (ssize_t)length)
		return fail("write did not complete the full packet");
	while (used < length) {
		ssize_t count = read_payload(fd, received, sizeof(received));

		if (count <= 0 || count > PAYLOAD_SIZE || (size_t)count > length - used ||
		    memcmp(received, sent + used, (size_t)count))
			return fail("read did not return the expected FTDI payload");
		used += (size_t)count;
	}
	return true;
}

static bool check_packets(int fd)
{
	unsigned char data[PACKET_SIZE + 1];

	memset(data, 0x5b, sizeof(data));
	if (read(fd, data, 0) != 0 || write(fd, data, 0) != 0)
		return fail("empty read and write must succeed");
	if (!expect_error(read(fd, data, PAYLOAD_SIZE - 1), EMSGSIZE, "short read") ||
	    !expect_error(write(fd, data, sizeof(data)), EMSGSIZE, "oversized write"))
		return false;
	if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0)
		return fail("could not set O_NONBLOCK");
	if (!expect_error(read(fd, data, PAYLOAD_SIZE), EOPNOTSUPP, "nonblocking read") ||
	    !expect_error(write(fd, data, 1), EOPNOTSUPP, "nonblocking write"))
		return false;
	if (fcntl(fd, F_SETFL, 0) < 0)
		return fail("could not restore blocking mode");
	for (size_t i = 0; i < PACKET_SIZE; i++)
		data[i] = (i * 37 + 0x5b) & 0xff;
	return exchange(fd, data, 1) && exchange(fd, data, PACKET_SIZE) &&
	       expect_error(read_payload(fd, data, PAYLOAD_SIZE), ETIMEDOUT, "idle read");
}

static bool start_readers(struct readers *readers, int fd, unsigned int count)
{
	int results[2];

	if (pipe2(results, O_CLOEXEC) < 0) {
		perror("lean-usb-channel: pipe");
		return false;
	}
	readers->results = results[0];
	for (unsigned int i = 0; i < count; i++) {
		pid_t child = fork();

		if (child < 0) {
			perror("lean-usb-channel: fork");
			break;
		}
		if (child == 0) {
			struct read_result result = {0};

			close(results[0]);
			result.length = read_payload(fd, result.data, sizeof(result.data));
			if (result.length < 0)
				result.error = errno;
			_exit(write(results[1], &result, sizeof(result)) != (ssize_t)sizeof(result));
		}
		readers->pid[readers->count++] = child;
	}
	close(results[1]);
	return readers->count == count;
}

static bool waiting_in_read(pid_t child, int fd)
{
	char path[64];
	long syscall_number;
	unsigned long syscall_fd;
	FILE *file;
	bool waiting;

	snprintf(path, sizeof(path), CHANNEL_PROC "/%ld/syscall", (long)child);
	file = fopen(path, "r");
	if (!file)
		return false;
	waiting = fscanf(file, "%ld %lx", &syscall_number, &syscall_fd) == 2 &&
		  syscall_number == SYS_read && syscall_fd == (unsigned long)fd;
	fclose(file);
	return waiting;
}

static bool wait_for_readers(const struct readers *readers, int fd)
{
	/* The idle FTDI endpoint NAKs. Observe each client waiting in read()
	 * before attempting to fill the remaining slot or disconnecting.
	 */
	for (unsigned int attempt = 0; attempt < 200; attempt++) {
		unsigned int ready = 0;

		for (unsigned int i = 0; i < readers->count; i++)
			ready += waiting_in_read(readers->pid[i], fd);
		if (ready == readers->count)
			return true;
		usleep(1000);
	}
	return fail("readers did not block in the channel");
}

static bool next_result(int results, struct read_result *result)
{
	struct pollfd ready = { .fd = results, .events = POLLIN };

	if (poll(&ready, 1, 2500) == 1 && (ready.revents & POLLIN) &&
	    read(results, result, sizeof(*result)) == (ssize_t)sizeof(*result))
		return true;
	return fail("missing concurrent read result");
}

static bool finish_readers(struct readers *readers, bool passed)
{
	for (unsigned int i = 0; i < readers->count; i++) {
		pid_t pid = readers->pid[i];
		int status;

		if (!passed)
			kill(pid, SIGKILL);
		if (waitpid(pid, &status, 0) != pid ||
		    (passed && (!WIFEXITED(status) || WEXITSTATUS(status))))
			passed = fail("reader process exited unsuccessfully");
	}
	if (readers->results >= 0)
		close(readers->results);
	return passed;
}

static bool check_concurrent_echo(int fd)
{
	struct readers readers = { .results = -1 };
	bool passed = false;

	if (!start_readers(&readers, fd, QUEUE_DEPTH - 1) || !wait_for_readers(&readers, fd))
		goto out;
	for (unsigned int i = 0; i < readers.count; i++) {
		unsigned char payload = 0x81 + i;
		struct read_result result;

		/* One byte per exchange keeps each result independent of how the
		 * FIFO backend happens to frame consecutive USB writes.
		 */
		if (write(fd, &payload, 1) != 1) {
			fail("write while reads are pending did not complete");
			goto out;
		}
		if (!next_result(readers.results, &result))
			goto out;
		if (result.length != 1 || result.data[0] != payload) {
			fail("concurrent read did not return its byte");
			goto out;
		}
	}
	passed = true;
out:
	return finish_readers(&readers, passed);
}

static bool check_disconnect(int fd, const char *interface, bool *bound)
{
	struct readers readers = { .results = -1 };
	unsigned char data[PAYLOAD_SIZE] = {0xa6};
	bool passed = false;

	if (!start_readers(&readers, fd, QUEUE_DEPTH) || !wait_for_readers(&readers, fd) ||
	    !expect_error(read(fd, data, sizeof(data)), EAGAIN, "read with all slots occupied") ||
	    !expect_error(write(fd, data, 1), EAGAIN, "write with all slots occupied") ||
	    !write_interface(CHANNEL_DRIVER_DIR "unbind", interface))
		goto out;
	*bound = false;
	for (unsigned int i = 0; i < readers.count; i++) {
		struct read_result result;

		if (!next_result(readers.results, &result))
			goto out;
		errno = result.error;
		if (!expect_error(result.length, ENODEV, "pending read on disconnect"))
			goto out;
	}
	passed = true;
out:
	return finish_readers(&readers, passed);
}

static bool check_old_fd(int fd)
{
	unsigned char data[PAYLOAD_SIZE] = {0xd4};

	return expect_error(read(fd, data, sizeof(data)), ENODEV, "read on disconnected fd") &&
	       expect_error(write(fd, data, 1), ENODEV, "write on disconnected fd");
}

bool check_usb_channel(const char *root)
{
	static const unsigned char rebound[] = {0x47, 0x10, 0x9c, 0xae};
	char interface[32], node[64];
	bool bound = false, passed = false;
	int old = -1, fresh = -1;
	unsigned int bus;

	if (sscanf(root, "/dev/bus/usb/%u/", &bus) != 1)
		return fail("invalid USB root path");
	snprintf(interface, sizeof(interface), "%u-3.2:1.0", bus);
	if (mkdir(CHANNEL_PROC, 0555) < 0) {
		perror(CHANNEL_PROC);
		return false;
	}
	if (mount("proc", CHANNEL_PROC, "proc", 0, NULL) < 0) {
		perror(CHANNEL_PROC);
		goto remove_proc;
	}
	if (!load_channel() || !write_interface(BULK_DRIVER_DIR "unbind", interface))
		goto unmount_proc;
	if (!write_interface(CHANNEL_DRIVER_DIR "bind", interface))
		goto restore_bulk;
	bound = true;
	old = open_channel(interface, node, sizeof(node));
	if (old < 0 || !check_packets(old) || !check_concurrent_echo(old) ||
	    !check_disconnect(old, interface, &bound) || !check_old_fd(old))
		goto restore_bulk;
	if (access(node, F_OK) == 0 || errno != ENOENT) {
		fail("character device node survived disconnect");
		goto restore_bulk;
	}
	if (!write_interface(CHANNEL_DRIVER_DIR "bind", interface))
		goto restore_bulk;
	bound = true;
	fresh = open_channel(interface, node, sizeof(node));
	if (fresh < 0 || !check_old_fd(old) || !exchange(fresh, rebound, sizeof(rebound)))
		goto restore_bulk;
	close(old);
	old = -1;
	close(fresh);
	fresh = open_channel(interface, node, sizeof(node));
	passed = fresh >= 0 && exchange(fresh, rebound, sizeof(rebound));

restore_bulk:
	if (old >= 0)
		close(old);
	if (fresh >= 0)
		close(fresh);
	if (bound && !write_interface(CHANNEL_DRIVER_DIR "unbind", interface))
		passed = false;
	if (!write_interface(BULK_DRIVER_DIR "bind", interface))
		passed = false;
	else if (!check_usb_bulk(root))
		passed = fail("bulk challenge failed after restoring the original driver");
unmount_proc:
	if (umount(CHANNEL_PROC) < 0) {
		perror(CHANNEL_PROC);
		passed = false;
	}
remove_proc:
	if (rmdir(CHANNEL_PROC) < 0) {
		perror(CHANNEL_PROC);
		passed = false;
	}
	if (passed)
		puts("lean-usb-channel: packet I/O, concurrent queue, timeout, disconnect and handoff passed");
	return passed;
}
