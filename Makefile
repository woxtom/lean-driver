LAKE ?= lake
ARCH ?= arm64
CROSS_COMPILE ?= aarch64-linux-gnu-
JOBS ?= 4

SOURCES := Driver.lean Main.lean $(shell find Driver -name '*.lean' -type f)
FILES := pl061_gpio.c sbsa_wdt.c pl031_rtc.c pl011_uart.c poll_spi.c ohci_usb.c
RENDERED := $(FILES:%=build/rendered/%) build/rendered/core_cases.inc

.DELETE_ON_ERROR:
.PHONY: all proof generate check-generated check host-test usb-config usb-nanopc-t6 qemu clean
all: proof generate

proof:
	$(LAKE) build Driver

$(RENDERED) &: $(SOURCES) Makefile lakefile.toml lake-manifest.json lean-toolchain | proof
	$(LAKE) build emit
	.lake/build/bin/emit build/rendered

generate: $(RENDERED)
	mkdir -p generated
	for file in $(FILES); do install -m 644 "build/rendered/$$file" "generated/$$file" || exit; done

check-generated: $(RENDERED)
	for file in $(FILES); do cmp "build/rendered/$$file" "generated/$$file" || exit; done

build/core-differential: tests/host/core-differential.c build/rendered/core_cases.inc
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
		-fsanitize=undefined -fno-sanitize-recover=all -Ibuild/rendered $< -o $@

host-test: build/core-differential
	$<

check: proof check-generated host-test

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
