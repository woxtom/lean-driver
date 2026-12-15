// SPDX-License-Identifier: GPL-2.0-only
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t s64;

enum event_kind { TAKE, DROP, READ, WRITE, DMA_WRITE, DMA_READ, DMA_WMB, DMA_RMB };
struct event {
	enum event_kind kind;
	u32 address;
	u32 value;
};

struct lean_device {
	uint8_t *base;
	bool lock;
	enum { SLOT_CPU, SLOT_DEVICE, SLOT_DONE } owner;
	u32 *word;
};

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))

static uint8_t registers[4096];
static u32 coherent;
static struct lean_device device = { .base = registers, .word = &coherent };
static struct event actual[128];
static size_t event_count;
static const u32 *input;
static size_t reads, consumed;
static const char *case_name;

static void require(bool condition, const char *what)
{
	if (!condition) {
		fprintf(stderr, "%s: %s\n", case_name, what);
		exit(1);
	}
}

static void record(enum event_kind kind, u32 offset, u32 value)
{
	require(event_count < ARRAY_SIZE(actual), "too many events");
	actual[event_count++] = (struct event){ kind, offset, value };
}

static u32 dma_event(enum event_kind kind, u32 value)
{
	require(device.lock, "DMA outside the lock");
	record(kind, 0, value);
	return value;
}

#define WRITE_ONCE(word, value) ((word) = dma_event(DMA_WRITE, value))
#define READ_ONCE(word) dma_event(DMA_READ, word)
#define dma_wmb() dma_event(DMA_WMB, 0)
#define dma_rmb() dma_event(DMA_RMB, 0)

static void take(bool *lock)
{
	require(!*lock, "recursive lock");
	*lock = true;
	record(TAKE, 0, 0);
}

static void drop(bool *lock)
{
	require(*lock, "unlock without lock");
	*lock = false;
	record(DROP, 0, 0);
}

#define spin_lock_irqsave(lock, flags) do { (flags) = 0; take(lock); } while (0)
#define spin_unlock_irqrestore(lock, flags) do { (void)(flags); drop(lock); } while (0)

static u32 checked_offset(const uint8_t *ptr)
{
	u64 address = (uintptr_t)ptr;
	u64 base = (uintptr_t)registers;

	require(device.lock, "MMIO outside the lock");
	require(address >= base && address - base <= sizeof(registers) - sizeof(u32) &&
		(address - base) % sizeof(u32) == 0, "invalid MMIO address");
	return address - base;
}

static u32 readl(const uint8_t *ptr)
{
	record(READ, checked_offset(ptr), 0);
	require(consumed < reads, "unexpected MMIO read");
	return input[consumed++];
}

static void writel(u32 value, const uint8_t *ptr)
{
	record(WRITE, checked_offset(ptr), value);
}

static void begin(const char *name, const uint32_t *values, size_t count)
{
	case_name = name;
	input = values;
	reads = count;
	consumed = 0;
	event_count = 0;
}

static void verify(s64 result, s64 want, const struct event *expected, size_t count)
{
	size_t i;

	require(result == want, "return value differs from Lean");
	require(consumed == reads, "read count differs from Lean");
	require(event_count == count && !device.lock, "trace length or final lock differs from Lean");
	for (i = 0; i < count; i++)
		require(actual[i].kind == expected[i].kind &&
			actual[i].address == expected[i].address &&
			actual[i].value == expected[i].value, "trace differs from Lean");
}

#include "core_cases.inc"

int main(void)
{
	run_cases();
	puts("Generated C matches the Lean oracle for every core case");
}
