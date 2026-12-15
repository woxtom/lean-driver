// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/gpio.h>
#include <linux/input.h>
#include <linux/rtc.h>
#include <linux/usb/ch9.h>
#include <linux/usb/ch11.h>
#include <linux/usbdevice_fs.h>
#include <linux/watchdog.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include "usb-host.h"
#include "usb-system.h"

#define LINES 8
#define ALL_LINES 0xffU
#define GPIO_LABEL "pl061-gpio"
#define GOOD_DEVICE "9030000.pl061"
#define RETRY_DEVICE "9030000.retry-gpio"
#define PLATFORM_BUS "/sys/bus/platform/"
#define DRIVER_DIR PLATFORM_BUS "drivers/" GPIO_LABEL "/"
#define OHCI_DRIVER_DIR "/sys/bus/pci/drivers/ohci-usb/"
#define OHCI_CONTROLLER "0000:00:05.0"
#define OHCI_SYSFS "/sys/bus/pci/devices/" OHCI_CONTROLLER
#define MOUSE_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-mouse/"
#define TABLET_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-tablet/"
#define SERIAL_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-serial/"
#define BULK_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-bulk-loopback/"
#define DESCRIPTOR_DRIVER_DIR "/sys/bus/usb/drivers/lean-usb-descriptor/"
#define USB_PORT 3
#define OHCI_DISK_ROUTE "3.1"

static void stop(void)
{
	fflush(NULL);
	reboot(RB_POWER_OFF);
	_exit(1);
}

static void require(bool condition, const char *what)
{
	if (!condition) {
		fprintf(stderr, "lean-gpio: FAIL %s (errno %d)\n", what, errno);
		stop();
	}
}

/* Return the only open chip with the prototype's label, if present. */
static int find_chip(void)
{
	DIR *devices = opendir("/dev");
	struct dirent *entry;
	int chip = -1;

	require(devices != NULL, "open /dev");
	while ((entry = readdir(devices))) {
		struct gpiochip_info info;
		int candidate;

		if (strncmp(entry->d_name, "gpiochip", sizeof("gpiochip") - 1))
			continue;
		candidate = openat(dirfd(devices), entry->d_name, O_RDONLY | O_CLOEXEC);
		require(candidate >= 0, "open gpiochip node");
		require(ioctl(candidate, GPIO_GET_CHIPINFO_IOCTL, &info) == 0,
			"get chip info");
		if (strcmp(info.label, GPIO_LABEL)) {
			close(candidate);
			continue;
		}
		require(chip < 0 && info.lines == LINES, "single eight-line gpiochip");
		chip = candidate;
	}
	closedir(devices);
	return chip;
}

static void check_directions(int chip, uint64_t outputs)
{
	unsigned int i;

	for (i = 0; i < LINES; i++) {
		struct gpio_v2_line_info info = { .offset = i };
		uint64_t direction;

		require(ioctl(chip, GPIO_V2_GET_LINEINFO_IOCTL, &info) == 0,
			"get line info");
		direction = outputs & (1ULL << i) ?
			GPIO_V2_LINE_FLAG_OUTPUT : GPIO_V2_LINE_FLAG_INPUT;
		require((info.flags & (GPIO_V2_LINE_FLAG_INPUT | GPIO_V2_LINE_FLAG_OUTPUT))
			== direction, "line direction");
	}
}

static struct gpio_v2_line_config output_config(uint64_t bits)
{
	struct gpio_v2_line_config config = {
		.flags = GPIO_V2_LINE_FLAG_OUTPUT,
		.num_attrs = 1,
		.attrs[0] = {
			.attr.id = GPIO_V2_LINE_ATTR_ID_OUTPUT_VALUES,
			.attr.values = bits,
			.mask = ALL_LINES,
		},
	};

	return config;
}

static int request_lines(int chip, struct gpio_v2_line_config config)
{
	struct gpio_v2_line_request request = {
		.num_lines = LINES,
		.consumer = "gpio-test",
		.config = config,
	};
	unsigned int i;

	for (i = 0; i < LINES; i++)
		request.offsets[i] = i;
	require(ioctl(chip, GPIO_V2_GET_LINE_IOCTL, &request) == 0, "request lines");
	return request.fd;
}

static void check_values(int lines, uint64_t expected)
{
	struct gpio_v2_line_values values = { .mask = ALL_LINES };

	require(ioctl(lines, GPIO_V2_LINE_GET_VALUES_IOCTL, &values) == 0, "get values");
	if (values.bits != expected)
		fprintf(stderr, "lean-gpio: values %02llx expected %02llx\n",
			(unsigned long long)values.bits, (unsigned long long)expected);
	require(values.bits == expected, "GPIO readback for all eight lines");
}

static uint64_t check_operations(int chip, uint64_t outputs)
{
	uint64_t bits = 0xa5;
	struct gpio_v2_line_config config = { .flags = GPIO_V2_LINE_FLAG_INPUT };
	int lines = request_lines(chip, output_config(bits));
	unsigned int i;

	check_directions(chip, ALL_LINES);
	check_values(lines, bits);
	for (i = 0; i < LINES; i++) {
		struct gpio_v2_line_values values = { .mask = 1ULL << i };

		bits ^= values.mask;
		values.bits = bits & values.mask;
		require(ioctl(lines, GPIO_V2_LINE_SET_VALUES_IOCTL, &values) == 0,
			"set the selected GPIO");
		check_values(lines, bits);
	}
	require(ioctl(lines, GPIO_V2_LINE_SET_CONFIG_IOCTL, &config) == 0,
		"switch all lines to input");
	check_directions(chip, 0);
	check_values(lines, bits);

	/* All lines start as inputs in this request. Override two as outputs. */
	config = (struct gpio_v2_line_config) {
		.flags = GPIO_V2_LINE_FLAG_INPUT,
		.num_attrs = 2,
		.attrs[0] = {
			.attr.id = GPIO_V2_LINE_ATTR_ID_FLAGS,
			.attr.flags = GPIO_V2_LINE_FLAG_OUTPUT,
			.mask = outputs,
		},
		.attrs[1] = {
			.attr.id = GPIO_V2_LINE_ATTR_ID_OUTPUT_VALUES,
			.attr.values = 1,
			.mask = outputs,
		},
	};
	require(ioctl(lines, GPIO_V2_LINE_SET_CONFIG_IOCTL, &config) == 0,
		"configure mixed input and output directions");
	check_directions(chip, outputs);
	bits = (bits & ~outputs) | 1;
	check_values(lines, bits);
	close(lines);
	return bits;
}

static void write_attribute(const char *path, const char *value, int expected_error)
{
	size_t length = strlen(value);
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	ssize_t result;
	int error;

	require(fd >= 0, path);
	result = write(fd, value, length);
	error = errno;
	close(fd);
	if (expected_error) {
		if (result != -1 || error != expected_error)
			fprintf(stderr, "lean-gpio: %s %s returned %zd, errno %d expected %d\n",
				path, value, result, error, expected_error);
		require(result == -1 && error == expected_error, "expected sysfs bind error");
	} else {
		require(result == (ssize_t)length, "write sysfs attribute");
	}
}

static void allow_fixture_bind(const char *device)
{
	char path[256];
	int length = snprintf(path, sizeof(path), PLATFORM_BUS "devices/%s/driver_override",
			      device);

	require(length > 0 && (size_t)length < sizeof(path), "format driver_override path");
	write_attribute(path, GPIO_LABEL, 0);
}

static void check_bad_resource(const char *device)
{
	allow_fixture_bind(device);
	write_attribute(DRIVER_DIR "bind", device, EINVAL);
}

static void check_watchdog(void)
{
	struct watchdog_info info;
	int seconds = 6;
	int options = WDIOS_DISABLECARD;
	int fd = open("/dev/watchdog0", O_WRONLY | O_CLOEXEC);

	require(fd >= 0, "open and start watchdog");
	require(ioctl(fd, WDIOC_GETSUPPORT, &info) == 0, "watchdog capabilities");
	require(!strcmp((const char *)info.identity, "Lean SBSA watchdog"), "watchdog identity");
	require(ioctl(fd, WDIOC_SETTIMEOUT, &seconds) == 0 && seconds == 6,
		"program watchdog timeout");
	seconds = 0;
	require(ioctl(fd, WDIOC_GETTIMEOUT, &seconds) == 0 && seconds == 6,
		"read configured watchdog timeout");
	require(ioctl(fd, WDIOC_KEEPALIVE, 0) == 0, "ping watchdog");
	require(ioctl(fd, WDIOC_SETOPTIONS, &options) == 0, "stop watchdog");
	close(fd);
	puts("lean-wdt: start, timeout, ping and stop passed");
}

static void check_rtc(void)
{
	struct rtc_time set = { .tm_year = 125, .tm_mon = 4, .tm_mday = 13,
				.tm_hour = 12, .tm_min = 30, .tm_sec = 37 };
	struct rtc_time got;
	int fd = open("/dev/rtc0", O_RDWR | O_CLOEXEC);

	require(fd >= 0, "open RTC");
	require(ioctl(fd, RTC_SET_TIME, &set) == 0, "write RTC time");
	require(ioctl(fd, RTC_RD_TIME, &got) == 0, "read RTC time");
	require(got.tm_year == set.tm_year && got.tm_mon == set.tm_mon &&
		got.tm_mday == set.tm_mday && got.tm_hour == set.tm_hour &&
		got.tm_min == set.tm_min && got.tm_sec >= 37 && got.tm_sec <= 39, "RTC readback");
	close(fd);
	puts("lean-rtc: set and read time through the RTC class passed");
}

static void check_uart(void)
{
	const char sent[] = "Lean UART";
	char got[sizeof(sent) - 1];
	struct termios settings;
	size_t used = 0;
	int fd = open("/dev/ttyLEAN0", O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
	struct pollfd watch = { .fd = fd, .events = POLLIN };

	require(fd >= 0, "open serial_core port");
	require(tcgetattr(fd, &settings) == 0, "get serial settings");
	cfmakeraw(&settings);
	settings.c_cflag |= CLOCAL | CREAD;
	require(tcsetattr(fd, TCSANOW, &settings) == 0, "set UART raw mode");
	require(write(fd, sent, sizeof(got)) == sizeof(got), "write UART bytes");
	while (used < sizeof(got)) {
		ssize_t count;

		require(poll(&watch, 1, 4000) == 1 && (watch.revents & POLLIN),
			"UART loopback became readable");
		count = read(fd, got + used, sizeof(got) - used);
		require(count > 0, "read UART loopback bytes");
		used += count;
	}
	require(!memcmp(got, sent, sizeof(got)), "UART loopback payload");
	close(fd);
	puts("lean-uart: serial_core TX and RX passed on the second PL011");
}

static int open_usb_node(const char *path, int mode, const char *what)
{
	for (unsigned int attempt = 0; attempt < 240; attempt++) {
		int fd = open(path, mode | O_CLOEXEC);

		if (fd >= 0)
			return fd;
		/* The storage node can appear before the SCSI disk is openable. */
		if (errno != ENOENT && errno != ENODEV && errno != ENXIO)
			break;
		usleep(25000);
	}
	require(false, what);
	return -1;
}

static void check_usb_disk(const char *disk)
{
	const char expected[] = "Lean USB data via OHCI";
	char payload[sizeof(expected) - 1];
	int fd = open_usb_node(disk, O_RDONLY, "open USB mass-storage disk");

	require(pread(fd, payload, sizeof(payload), 0) == sizeof(payload), "read USB mass storage");
	require(!memcmp(payload, expected, sizeof(payload)), "USB bulk transfer payload");
	close(fd);
}

static void check_usb_descriptor(const char *peripheral)
{
	struct usb_device_descriptor descriptor;
	struct usbdevfs_ctrltransfer request = {
		.bRequestType = USB_DIR_IN | USB_TYPE_STANDARD | USB_RECIP_DEVICE,
		.bRequest = USB_REQ_GET_DESCRIPTOR,
		.wValue = USB_DT_DEVICE << 8,
		.wLength = sizeof(descriptor),
		.timeout = 1000,
		.data = &descriptor,
	};
	int fd = open_usb_node(peripheral, O_RDWR, "open enumerated USB peripheral");

	require(ioctl(fd, USBDEVFS_CONTROL, &request) == sizeof(descriptor), "USB device descriptor control transfer");
	require(descriptor.bLength == USB_DT_DEVICE_SIZE && descriptor.bDescriptorType == USB_DT_DEVICE &&
		descriptor.bNumConfigurations == 1, "USB peripheral descriptor contents");
	close(fd);
}

static void check_usb_ports(const char *root_hub)
{
	uint8_t bytes[4];
	struct usbdevfs_ctrltransfer request = {
		.bRequestType = USB_DIR_IN | USB_TYPE_CLASS | USB_RECIP_OTHER,
		.bRequest = USB_REQ_GET_STATUS,
		.wIndex = USB_PORT,
		.wLength = sizeof(bytes),
		.timeout = 1000,
		.data = bytes,
	};
	int fd = open_usb_node(root_hub, O_RDWR, "open OHCI root hub");

	require(ioctl(fd, USBDEVFS_CONTROL, &request) == sizeof(bytes), "read occupied USB port status");
	require((bytes[0] & (USB_PORT_STAT_CONNECTION | USB_PORT_STAT_ENABLE)) ==
		(USB_PORT_STAT_CONNECTION | USB_PORT_STAT_ENABLE), "external USB hub port is connected and enabled");
	request.wIndex = 1;
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == sizeof(bytes), "read empty USB port status");
	require(!(bytes[0] & USB_PORT_STAT_CONNECTION), "empty USB port has no connection");
	request.wIndex = 0;
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == -1 && errno == EPIPE, "USB port zero stalls");
	request.wIndex = USB_PORT + 1;
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == -1 && errno == EPIPE, "missing USB port stalls");

	request.bRequestType = USB_DIR_OUT | USB_TYPE_CLASS | USB_RECIP_OTHER;
	request.bRequest = USB_REQ_CLEAR_FEATURE;
	request.wValue = USB_PORT_FEAT_C_RESET;
	request.wLength = 0;
	request.data = NULL;
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == -1 && errno == EPIPE, "missing USB port change stalls");
	request.wIndex = USB_PORT;
	require(ioctl(fd, USBDEVFS_CONTROL, &request) == 0, "acknowledge USB port reset change");
	close(fd);
}

/* The same test peripheral provides a fixed command and a sequential TTY.
 * Bind the second profile only after the first has released the interface.
 */
static void check_serial_stream(const char *root)
{
	unsigned int bus;
	char name[32], path[128];
	struct termios settings;
	unsigned char sent[143], received[sizeof(sent)];
	size_t used = 0;
	int fd;

	require(sscanf(root, "/dev/bus/usb/%u/", &bus) == 1, "serial bus number");
	require(snprintf(name, sizeof(name), "%u-3.2:1.0", bus) < (int)sizeof(name),
		"format serial interface");
	write_attribute(BULK_DRIVER_DIR "unbind", name, 0);
	write_attribute(SERIAL_DRIVER_DIR "bind", name, 0);
	snprintf(path, sizeof(path), SERIAL_DRIVER_DIR "%s/ttyUSB0", name);
	require(access(path, F_OK) == 0, "generated USB serial owns the port");
	fd = open_usb_node("/dev/ttyUSB0", O_RDWR | O_NOCTTY | O_NONBLOCK, "open generated USB serial");
	require(tcgetattr(fd, &settings) == 0, "read USB serial settings");
	cfmakeraw(&settings);
	settings.c_cflag |= CLOCAL | CREAD;
	require(tcsetattr(fd, TCSANOW, &settings) == 0, "raw USB serial");
	for (size_t i = 0; i < sizeof(sent); i++)
		sent[i] = (i * 47 + 3) & 0xff;
	require(write(fd, sent, sizeof(sent)) == sizeof(sent), "send multi-packet USB serial data");
	while (used < sizeof(sent)) {
		struct pollfd ready = { .fd = fd, .events = POLLIN };
		ssize_t n;

		require(poll(&ready, 1, 5000) == 1 && (ready.revents & POLLIN), "poll USB serial");
		n = read(fd, received + used, sizeof(received) - used);
		require(n > 0, "read USB serial data");
		used += (size_t)n;
	}
	require(!memcmp(sent, received, sizeof(sent)), "USB serial echo strips every packet prefix");
	write_attribute(SERIAL_DRIVER_DIR "unbind", name, 0);
	struct pollfd removed = { .fd = fd, .events = POLLIN };
	require(poll(&removed, 1, 2000) == 1 && (removed.revents & POLLHUP),
		"USB serial unbind hangs up open TTY");
	close(fd);
	write_attribute(BULK_DRIVER_DIR "bind", name, 0);
	require(check_usb_bulk(root), "bulk command still works after TTY release");
	puts("lean-usb-serial: multi-packet raw TTY echo, hangup and interface handoff passed");
}

static void check_command_descriptor(const char *root)
{
	struct usb_device_descriptor d;
	char name[32], path[160];
	unsigned int bus;
	int fd;

	require(sscanf(root, "/dev/bus/usb/%u/", &bus) == 1, "descriptor bus number");
	require(snprintf(name, sizeof(name), "%u-3.3:1.0", bus) < (int)sizeof(name),
		"format keyboard interface");
	snprintf(path, sizeof(path), DESCRIPTOR_DRIVER_DIR "%s/command_response", name);
	fd = open_usb_node(path, O_RDONLY, "open generated USB command descriptor");
	require(read(fd, &d, 1) == -1 && errno == EINVAL, "reject short sysfs destination");
	require(read(fd, &d, sizeof(d)) == sizeof(d), "exact keyboard descriptor transaction");
	require(d.bLength == sizeof(d) && d.bDescriptorType == USB_DT_DEVICE &&
		d.idVendor == 0x0627 && d.idProduct == 0x0001, "keyboard descriptor match");
	require(read(fd, &d, sizeof(d)) == 0, "descriptor EOF");
	write_attribute(DESCRIPTOR_DRIVER_DIR "unbind", name, 0);
	require(access(path, F_OK) == -1 && errno == ENOENT, "command endpoint removed");
	require(pread(fd, &d, sizeof(d), 0) == -1 && errno == ENODEV,
		"stale descriptor cannot submit after disconnect");
	write_attribute(DESCRIPTOR_DRIVER_DIR "bind", name, 0);
	require(pread(fd, &d, sizeof(d), 0) == -1 && errno == ENODEV,
		"rebind keeps the old descriptor invalid");
	close(fd);
	fd = open_usb_node(path, O_RDONLY, "open rebound command descriptor");
	require(read(fd, &d, sizeof(d)) == sizeof(d), "new command after rebind");
	close(fd);
	puts("lean-usb: generated control descriptor, rejection, disconnect and rebind passed");
}

static void mouse_interface(const char *root, char *name, size_t size)
{
	unsigned int bus;

	require(sscanf(root, "/dev/bus/usb/%u/", &bus) == 1, "OHCI bus number");
	require(snprintf(name, size, "%u-2:1.0", bus) < (int)size, "format OHCI mouse interface name");
}

static int open_pointer_evdev(const char *driver, const char *interface)
{
	char pattern[128], node[64];

	snprintf(pattern, sizeof(pattern), "%s%s/input/input*/event*", driver, interface);
	for (unsigned int attempt = 0; attempt < 240; attempt++) {
		glob_t matches = {0};
		int status = glob(pattern, 0, NULL, &matches);

		if (status == GLOB_NOMATCH) {
			globfree(&matches);
			usleep(25000);
			continue;
		}
		require(status == 0 && matches.gl_pathc == 1, "one evdev device for each generated pointer");
		const char *event = strrchr(matches.gl_pathv[0], '/');

		require(snprintf(node, sizeof(node), "/dev/input%s", event) < (int)sizeof(node),
			"format pointer event node");
		globfree(&matches);
		return open_usb_node(node, O_RDONLY | O_NONBLOCK, "open USB pointer evdev");
	}
	errno = ETIMEDOUT;
	require(false, "generated pointer binds the OHCI USB interface");
	return -1;
}

static void check_tablet_frame(int fd, int x, int y, int wheel, bool pressed)
{
	struct pollfd ready = { .fd = fd, .events = POLLIN };
	struct input_event event;
	unsigned int seen = 0;

	for (;;) {
		require(poll(&ready, 1, 5000) == 1 && (ready.revents & POLLIN), "wait for USB tablet report");
		require(read(fd, &event, sizeof(event)) == sizeof(event), "read USB tablet event");
		if (event.type == EV_SYN)
			break;
		if (event.type == EV_ABS && event.code == ABS_X && event.value == x)
			seen |= 1;
		else if (event.type == EV_ABS && event.code == ABS_Y && event.value == y)
			seen |= 2;
		else if (event.type == EV_REL && event.code == REL_WHEEL && event.value == wheel)
			seen |= 4;
		else if (event.type == EV_KEY && event.code == BTN_LEFT && event.value == pressed)
			seen |= 8;
		else
			require(false, "unexpected USB tablet event");
	}
	require(event.code == SYN_REPORT && seen == 15, "USB tablet coordinates, wheel and button in one frame");
}

static void check_tablet(const char *root)
{
	unsigned int bus;
	char name[32];
	struct input_absinfo abs;
	int fd;

	require(sscanf(root, "/dev/bus/usb/%u/", &bus) == 1, "tablet bus number");
	require(snprintf(name, sizeof(name), "%u-3.4:1.0", bus) < (int)sizeof(name),
		"format tablet interface");
	fd = open_pointer_evdev(TABLET_DRIVER_DIR, name);
	require(ioctl(fd, EVIOCGABS(ABS_X), &abs) == 0 && abs.minimum == 0 && abs.maximum == 32767,
		"advertised tablet X range");
	require(ioctl(fd, EVIOCGABS(ABS_Y), &abs) == 0 && abs.minimum == 0 && abs.maximum == 32767,
		"advertised tablet Y range");
	puts("lean-usb-tablet: ready for press");
	check_tablet_frame(fd, 0x1234, 0x2345, 1, true);
	puts("lean-usb-tablet: ready for release");
	check_tablet_frame(fd, 0x2468, 0x468a, -1, false);
	close(fd);
	puts("lean-usb-tablet: absolute coordinates, wheel and button passed");
}

static void check_mouse_frame(int fd, int x, int y, int button_state)
{
	struct pollfd ready = { .fd = fd, .events = POLLIN };
	struct input_event event;
	bool saw_x = false, saw_y = false;
	unsigned int buttons = 0;

	for (;;) {
		require(poll(&ready, 1, 5000) == 1 && (ready.revents & POLLIN), "wait for USB mouse report");
		require(read(fd, &event, sizeof(event)) == sizeof(event), "read USB mouse event");
		if (event.type == EV_SYN)
			break;
		if (event.type == EV_REL && event.code == REL_X) {
			require(!saw_x && event.value == x, "USB mouse X motion");
			saw_x = true;
		} else if (event.type == EV_REL && event.code == REL_Y) {
			require(!saw_y && event.value == y, "USB mouse Y motion");
			saw_y = true;
		} else {
			require(event.type == EV_KEY && event.code >= BTN_LEFT && event.code <= BTN_MIDDLE &&
				event.value == button_state, "USB mouse button event");
			buttons |= 1U << (event.code - BTN_LEFT);
		}
	}
	require(event.code == SYN_REPORT && saw_x && saw_y && buttons == 7, "complete USB mouse frame");
}

static void check_mouse_reports(int fd)
{
	puts("lean-usb-mouse: ready for motion and press");
	check_mouse_frame(fd, 19, -11, 1);
	puts("lean-usb-mouse: ready for motion and release");
	check_mouse_frame(fd, -7, 13, 0);
}

static int check_usb_mouse(const char *interface, bool test_sleep)
{
	int fd = open_pointer_evdev(MOUSE_DRIVER_DIR, interface);
	char device[128], node[64];
	int usb;

	snprintf(device, sizeof(device), MOUSE_DRIVER_DIR "%s/..", interface);
	require(usb_devnode(device, node, sizeof(node)), "reset mouse USB device");
	usb = open_usb_node(node, O_RDWR, "open active USB device for reset");
	require(ioctl(usb, USBDEVFS_RESET) == 0, "reset USB mouse with open input client");
	close(usb);
	check_mouse_reports(fd);
	puts("lean-usb-mouse: live USB reset preserved the evdev client");
	if (test_sleep) {
		require(check_usb_sleep(), "exercise USB device suspend and resume");
		check_mouse_reports(fd);
		puts("lean-usb-sleep: the same evdev client received fresh input");
	}
	return fd;
}

/* The mouse remains idle after the release report, so its interrupt IN
 * endpoint keeps requests pending while we exercise the periodic queue.
 */
static void check_usb_unbind(const char *mouse, int mouse_fd)
{
	unsigned int interface = 0;
	char path[128], node[64];
	struct pollfd mouse_input = { .fd = mouse_fd, .events = POLLIN };
	unsigned char first[8], second[8];
	struct usbdevfs_urb cancel = {
		.type = USBDEVFS_URB_TYPE_INTERRUPT, .endpoint = 0x81,
		.buffer = first, .buffer_length = sizeof(first),
	};
	struct usbdevfs_urb pending = {
		.type = USBDEVFS_URB_TYPE_INTERRUPT, .endpoint = 0x81,
		.buffer = second, .buffer_length = sizeof(second),
	};
	struct usbdevfs_urb *returned = NULL;
	int fd;

	snprintf(path, sizeof(path), MOUSE_DRIVER_DIR "%s/..", mouse);
	require(usb_devnode(path, node, sizeof(node)), "OHCI mouse enumerated");
	fd = open_usb_node(node, O_RDWR, "open OHCI mouse");
	write_attribute(MOUSE_DRIVER_DIR "unbind", mouse, 0);
	require(poll(&mouse_input, 1, 0) == 1 && (mouse_input.revents & POLLHUP),
		"mouse unbind disconnects its open evdev device");
	close(mouse_fd);
	require(ioctl(fd, USBDEVFS_CLAIMINTERFACE, &interface) == 0, "claim mouse");
	require(ioctl(fd, USBDEVFS_SUBMITURB, &cancel) == 0, "queue first interrupt URB");
	require(ioctl(fd, USBDEVFS_SUBMITURB, &pending) == 0, "queue second interrupt URB");
	require(ioctl(fd, USBDEVFS_DISCARDURB, &cancel) == 0, "cancel first interrupt URB");
	require(ioctl(fd, USBDEVFS_REAPURBNDELAY, &returned) == 0 &&
		returned == &cancel && cancel.status == -ENOENT, "reap cancelled URB");
	require(ioctl(fd, USBDEVFS_REAPURBNDELAY, &returned) == -1 && errno == EAGAIN,
		"second interrupt URB still pending");

	write_attribute(OHCI_DRIVER_DIR "unbind", OHCI_CONTROLLER, 0);
	require(ioctl(fd, USBDEVFS_REAPURBNDELAY, &returned) == 0 &&
		returned == &pending && (pending.status == -ESHUTDOWN || pending.status == -ENOENT),
		"reap pending URB after PCI removal");
	require(ioctl(fd, USBDEVFS_REAPURBNDELAY, &returned) == -1 && errno == ENODEV,
		"no duplicate completions on disconnected device");
	close(fd);
	printf("lean-usb: OHCI interrupt URBs returned once on cancellation and PCI removal (%d, %d)\n",
	       cancel.status, pending.status);
}

static void check_usb(void)
{
	struct usb_host_paths paths;
	char mouse[32];
	int mouse_fd;

	require(access(OHCI_DRIVER_DIR OHCI_CONTROLLER, F_OK) == 0, "generated OHCI binds the PCI controller");
	require(wait_for_usb_disk(OHCI_SYSFS, OHCI_DISK_ROUTE, &paths), "enumerate disk behind the OHCI external hub");
	require(check_usb_network(paths.root), "isolated CDC Ethernet pair");
	check_usb_disk(paths.disk);
	check_usb_descriptor(paths.peripheral);
	check_usb_ports(paths.root);
	check_command_descriptor(paths.root);
	check_tablet(paths.root);
	require(check_usb_bulk(paths.root), "USB command bulk challenge and echo");
	check_serial_stream(paths.root);
	require(check_usb_channel(paths.root), "cancellable concurrent USB packet I/O");
	mouse_interface(paths.root, mouse, sizeof(mouse));
	mouse_fd = check_usb_mouse(mouse, true);
	check_usb_unbind(mouse, mouse_fd);
	require(access(paths.root, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB root hub");
	require(access(paths.peripheral, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB peripheral");
	require(access(paths.disk, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB disk");
	write_attribute(OHCI_DRIVER_DIR "bind", OHCI_CONTROLLER, 0);
	require(wait_for_usb_disk(OHCI_SYSFS, OHCI_DISK_ROUTE, &paths), "enumerate disk after OHCI rebind");
	check_usb_disk(paths.disk);
	check_usb_descriptor(paths.peripheral);
	check_usb_ports(paths.root);
	check_command_descriptor(paths.root);
	check_tablet(paths.root);
	require(check_usb_bulk(paths.root), "USB command bulk challenge and echo");
	check_serial_stream(paths.root);
	mouse_interface(paths.root, mouse, sizeof(mouse));
	close(check_usb_mouse(mouse, false));
	require(check_usb_hid(paths.root), "load the HID policy and rebind the command driver");
	puts("lean-usb-mouse: USB mouse motion, button transitions, disconnect and rebind passed");
	puts("lean-usb: OHCI port control, USB control and bulk transfers, and PCI rebind passed");
}

#define EDU_DRIVER "/sys/bus/pci/drivers/lean-edu/"
#define EDU_BDF "0000:00:06.0"
#define EDU_REQUEST EDU_DRIVER EDU_BDF "/roundtrip"

/* Submit more clients than there are coherent slots. A full pool must
 * apply backpressure without mixing the payloads of admitted clients.
 */
static void check_dma(void)
{
	static const char *values[] = {
		"0", "0xffffffff", "0x12345678", "0xabcdef01",
		"1", "2", "0x80000000", "0x7fffffff",
	};
	pid_t children[sizeof(values) / sizeof(values[0])];
	int gate[2], status, retried = 0;

	write_attribute(EDU_REQUEST, "not-a-word", EINVAL);
	require(pipe(gate) == 0, "DMA start gate");
	for (size_t i = 0; i < sizeof(children) / sizeof(children[0]); i++) {
		children[i] = fork();
		require(children[i] >= 0, "fork DMA client");
		if (!children[i]) {
			char token;
			int fd = open(EDU_REQUEST, O_WRONLY | O_CLOEXEC);

			require(fd >= 0, "open DMA request");
			close(gate[1]);
			require(read(gate[0], &token, 1) == 0, "release DMA clients");
			for (unsigned int attempt = 0; attempt < 200; attempt++) {
				ssize_t written = write(fd, values[i], strlen(values[i]));

				if (written == (ssize_t)strlen(values[i]))
					_exit(attempt ? 10 : 0);
				require(written == -1 && errno == EAGAIN, "DMA request or backpressure");
				usleep(25000);
			}
			_exit(2);
		}
	}
	close(gate[0]);
	close(gate[1]);
	for (size_t i = 0; i < sizeof(children) / sizeof(children[0]); i++) {
		require(waitpid(children[i], &status, 0) == children[i] && WIFEXITED(status) &&
			(WEXITSTATUS(status) == 0 || WEXITSTATUS(status) == 10), "concurrent DMA client");
		retried += WEXITSTATUS(status) == 10;
	}
	printf("lean-edu: eight DMA clients completed, %d retried after EAGAIN\n", retried);
	write_attribute(EDU_DRIVER "unbind", EDU_BDF, 0);
	require(access(EDU_REQUEST, F_OK) < 0 && errno == ENOENT, "DMA removed");
	write_attribute(EDU_DRIVER "bind", EDU_BDF, 0);
	write_attribute(EDU_REQUEST, "42", 0);
	puts("lean-edu: concurrent IRQ-driven DMA round trips and rebind passed");
}

int main(void)
{
	const uint64_t outputs = 0x81;
	uint64_t levels;
	int chip, lines;

	setvbuf(stdout, NULL, _IONBF, 0);
	require(mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) == 0, "mount /dev");
	require(mount("sysfs", "/sys", "sysfs", 0, NULL) == 0, "mount /sys");
	chip = find_chip();
	require(chip >= 0, "built-in probe exposes /dev/gpiochip");
	check_directions(chip, 0);

	check_bad_resource("missing-gpio");
	check_bad_resource("9050000.short-gpio");
	check_bad_resource("9051001.unaligned-gpio");
	puts("lean-gpio: missing, short and unaligned MMIO resources rejected");

	allow_fixture_bind(RETRY_DEVICE);
	write_attribute(DRIVER_DIR "bind", RETRY_DEVICE, EBUSY);
	puts("lean-gpio: busy MMIO mapping rejected while the good device owns it");

	levels = check_operations(chip, outputs);
	close(chip);
	puts("lean-gpio: GPIO v2 direction, write, read and bit isolation passed on all eight lines");

	write_attribute(DRIVER_DIR "unbind", GOOD_DEVICE, 0);
	require(find_chip() < 0, "unbind removes the gpiochip");
	write_attribute(DRIVER_DIR "bind", RETRY_DEVICE, EINVAL);
	require(find_chip() < 0, "failed gpiolib registration leaves no gpiochip");
	puts("lean-gpio: malformed hog rejected at registration after successful MMIO mapping");

	write_attribute(DRIVER_DIR "bind", GOOD_DEVICE, 0);
	chip = find_chip();
	require(chip >= 0, "probe succeeds after failed registration released MMIO");
	check_directions(chip, outputs);
	lines = request_lines(chip, (struct gpio_v2_line_config){});
	check_values(lines, levels);
	close(lines);
	close(chip);
	write_attribute(DRIVER_DIR "unbind", GOOD_DEVICE, 0);
	require(find_chip() < 0, "final unbind removes the gpiochip");
	puts("lean-gpio: clean rebind restored access to the existing direction and data");
	check_watchdog();
	check_rtc();
	check_uart();
	check_dma();
	check_usb();
	require(test_usb_system(NULL) == 0, "USB validation device integration");
	puts("lean-driver: LEAN DRIVER TEST PASS");
	stop();
	return 1;
}
