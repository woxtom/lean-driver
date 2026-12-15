// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <unistd.h>

#define PM_TEST "/sys/power/pm_test"
#define TRACEFS "/sys/kernel/tracing"
#define USB_STATE_TRACE TRACEFS "/events/usbcore/usb_set_device_state/enable"
#define MOUSE_DRIVER "/sys/bus/usb/drivers/lean-usb-mouse"

static bool write_setting(const char *path, const char *value)
{
	size_t length = strlen(value);
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	ssize_t written;

	if (fd < 0) {
		perror(path);
		return false;
	}
	written = write(fd, value, length);
	if (written < 0)
		perror(path);
	else if ((size_t)written != length)
		fprintf(stderr, "%s: short write\n", path);
	close(fd);
	return written >= 0 && (size_t)written == length;
}

static bool find_mouse_device(char *name, size_t size)
{
	DIR *directory = opendir(MOUSE_DRIVER);
	struct dirent *entry;
	bool found = false;

	if (!directory) {
		perror(MOUSE_DRIVER);
		return false;
	}
	while ((entry = readdir(directory))) {
		const char *separator = strchr(entry->d_name, ':');
		size_t length;

		if (!separator)
			continue;
		length = separator - entry->d_name;
		if (found || length == 0 || length >= size) {
			found = false;
			break;
		}
		memcpy(name, entry->d_name, length);
		name[length] = '\0';
		found = true;
	}
	closedir(directory);
	if (!found)
		fprintf(stderr, "lean-usb-sleep: expected one bound USB mouse\n");
	return found;
}

static bool clear_trace(void)
{
	int fd = open(TRACEFS "/trace", O_WRONLY | O_TRUNC | O_CLOEXEC);

	if (fd < 0) {
		perror(TRACEFS "/trace");
		return false;
	}
	close(fd);
	return true;
}

static bool mouse_suspended_and_resumed(const char *mouse)
{
	static const char event[] = "usb_set_device_state: usb ";
	FILE *trace = fopen(TRACEFS "/trace", "r");
	char *line = NULL;
	size_t capacity = 0, mouse_length = strlen(mouse);
	bool suspended = false, resumed = false;

	if (!trace) {
		perror(TRACEFS "/trace");
		return false;
	}
	while (getline(&line, &capacity, trace) >= 0) {
		const char *name = strstr(line, event);
		const char *state;

		if (!name)
			continue;
		name += sizeof(event) - 1;
		if (strncmp(name, mouse, mouse_length) || name[mouse_length] != ' ')
			continue;
		state = strstr(name, " state ");
		if (state && !strncmp(state, " state suspended ", sizeof(" state suspended ") - 1))
			suspended = true;
		if (state && suspended &&
		    !strncmp(state, " state configured ", sizeof(" state configured ") - 1)) {
			resumed = true;
			break;
		}
	}
	free(line);
	fclose(trace);
	if (!resumed)
		fprintf(stderr, "lean-usb-sleep: no suspend and resume states for USB device %s\n", mouse);
	return resumed;
}

/* Keep the caller's evdev client open and verify a fresh mouse frame after
 * this function returns. The devices test stops before platform sleep. */
bool check_usb_sleep(void)
{
	char mouse[64];
	bool ok = false;

	if (!find_mouse_device(mouse, sizeof(mouse)))
		return false;
	if (mount("tracefs", TRACEFS, "tracefs", 0, NULL)) {
		perror("mount tracefs");
		return false;
	}
	if (!clear_trace() || !write_setting(USB_STATE_TRACE, "1\n"))
		goto unmount;
	if (write_setting(PM_TEST, "devices\n")) {
		ok = write_setting("/sys/power/state", "freeze\n");
		if (!write_setting(PM_TEST, "none\n"))
			ok = false;
	}
	if (!write_setting(USB_STATE_TRACE, "0\n"))
		ok = false;
	if (ok)
		ok = mouse_suspended_and_resumed(mouse);
unmount:
	if (umount(TRACEFS)) {
		perror("unmount tracefs");
		return false;
	}
	if (ok)
		puts("lean-usb-sleep: mouse passed through USB suspend and resume");
	return ok;
}
