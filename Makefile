LAKE ?= lake
ARCH ?= arm64
CROSS_COMPILE ?= aarch64-linux-gnu-
JOBS ?= 4

SOURCES := Driver.lean Main.lean $(shell find Driver -name '*.lean' -type f)
FILES := pl061_gpio.c sbsa_wdt.c pl031_rtc.c pl011_uart.c poll_spi.c ohci_usb.c edu_dma.c usb_mouse.c
RENDERED := $(FILES:%=build/rendered/%) build/rendered/core_cases.inc build/rendered/dma_reuse.c \
            build/rendered/usb_input_cases.inc build/rendered/usb_input_reuse.c \
            build/rendered/usb_command_cases.inc build/rendered/usb_command_reuse.c \
            build/rendered/usb_interrupt_command_cases.inc \
            build/rendered/usb_stream_lifecycle_cases.inc build/rendered/usb_serial_cases.inc \
            build/rendered/usb_hid_key_cases.inc build/rendered/usb_ecm_cases.inc \
            build/rendered/usb_channel_cases.inc build/rendered/usb_descriptor.c build/rendered/usb-capabilities.json

.DELETE_ON_ERROR:
.PHONY: all proof generate check-generated check host-test usb-author-test usb-inventory-check usb-config usb-nanopc-t6 qemu clean
all: proof generate

proof:
	$(LAKE) build Driver

$(RENDERED) &: $(SOURCES) Makefile lakefile.toml lake-manifest.json lean-toolchain | proof
	$(LAKE) build emit
	.lake/build/bin/emit build/rendered

generate: $(RENDERED)
	mkdir -p generated docs/usb
	install -m 644 build/rendered/usb-capabilities.json docs/usb/capabilities.json
	for file in $(FILES); do install -m 644 "build/rendered/$$file" "generated/$$file" || exit; done

check-generated: $(RENDERED)
	cmp build/rendered/usb-capabilities.json docs/usb/capabilities.json
	for file in $(FILES); do cmp "build/rendered/$$file" "generated/$$file" || exit; done

build/core-differential: tests/host/core-differential.c build/rendered/core_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-input: tests/host/usb-input.c build/rendered/usb_input_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-commands: tests/host/usb-commands.c build/rendered/usb_command_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-interrupt-commands: tests/host/usb-interrupt-commands.c build/rendered/usb_interrupt_command_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-serial: tests/host/usb-serial.c build/rendered/usb_serial_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-hid-keys: tests/host/usb-hid-keys.c build/rendered/usb_hid_key_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-channel: tests/host/usb-channel.c build/rendered/usb_channel_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -pthread \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-ecm: tests/host/usb-ecm.c build/rendered/usb_ecm_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

build/usb-lifecycle: tests/host/usb-lifecycle.c build/rendered/usb_stream_lifecycle_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -pthread \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

host-test: build/core-differential build/usb-input build/usb-commands build/usb-interrupt-commands \
           build/usb-serial build/usb-hid-keys build/usb-channel build/usb-ecm build/usb-lifecycle
	build/core-differential
	build/usb-input
	build/usb-commands
	build/usb-interrupt-commands
	build/usb-serial
	build/usb-hid-keys
	build/usb-channel
	build/usb-ecm
	build/usb-lifecycle

usb-author-test: check-generated
	LAKE="$(LAKE)" python3 tests/usb-authoring.py
	python3 -B -m unittest discover -s tests/usb-inventory

usb-inventory-check:
	python3 scripts/usb-inventory.py check --kernel "$(KERNEL_SRC)"
	python3 scripts/usb-abi.py check --kernel "$(KERNEL_SRC)"
	USB_INVENTORY_TEST_KERNEL="$(KERNEL_SRC)" python3 -B -m unittest discover -s tests/usb-inventory

check: proof check-generated host-test usb-author-test

usb-config:
	ARCH="$(ARCH)" CROSS_COMPILE="$(CROSS_COMPILE)" \
		sh drivers/usb/configure.sh "$(KERNEL_SRC)" "$(KERNEL_OUT)"

usb-nanopc-t6:
	CROSS_COMPILE="$(CROSS_COMPILE)" JOBS="$(JOBS)" \
		sh drivers/usb/build-nanopc-t6.sh "$(KERNEL_SRC)" "$(or $(KERNEL_OUT),$(CURDIR)/build/usb-nanopc-t6)"

qemu: check
	CROSS_COMPILE="$(CROSS_COMPILE)" JOBS="$(JOBS)" \
		tests/qemu/run.sh "$(KERNEL_SRC)" "$(KERNEL_OUT)"

clean:
	rm -rf .lake build
