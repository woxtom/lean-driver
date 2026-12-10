// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/gpio.h>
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

static void check_usb(void)
{
	struct usb_host_paths paths;

	require(access(OHCI_DRIVER_DIR OHCI_CONTROLLER, F_OK) == 0, "generated OHCI binds the PCI controller");
	require(wait_for_usb_disk(OHCI_SYSFS, OHCI_DISK_ROUTE, &paths), "enumerate disk behind the OHCI external hub");
	check_usb_disk(paths.disk);
	check_usb_descriptor(paths.peripheral);
	check_usb_ports(paths.root);
	write_attribute(OHCI_DRIVER_DIR "unbind", OHCI_CONTROLLER, 0);
	require(access(paths.root, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB root hub");
	require(access(paths.peripheral, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB peripheral");
	require(access(paths.disk, F_OK) == -1 && errno == ENOENT, "PCI unbind removes the USB disk");
	write_attribute(OHCI_DRIVER_DIR "bind", OHCI_CONTROLLER, 0);
	require(wait_for_usb_disk(OHCI_SYSFS, OHCI_DISK_ROUTE, &paths), "enumerate disk after OHCI rebind");
	check_usb_disk(paths.disk);
	check_usb_descriptor(paths.peripheral);
	check_usb_ports(paths.root);
	puts("lean-usb: OHCI port control, USB control and bulk transfers, and PCI rebind passed");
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
	check_usb();
	require(test_usb_system(NULL) == 0, "USB validation device integration");
	puts("lean-driver: LEAN DRIVER TEST PASS");
	stop();
	return 1;
}
