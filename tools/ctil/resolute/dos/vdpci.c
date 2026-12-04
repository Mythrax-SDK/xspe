/* vdpci.c - the voodoo primitives (src/isa/voodoo/host.lisp) on MS-DOS: PCI configuration
 * mechanism #1 on ports 0xCF8 and 0xCFC (the program runs with IOPL 3 under the loader), and
 * the card's memory mapped uncached by the loader (X_MAPPHYS: 4 KiB pages with PCD and PWT).
 * [OPTN64] core/dos/voodoo.s scans bus 0 the same way; this scan also takes every function of
 * a device.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <stdint.h>

#include "ctilrt.h"
#include "dos.h"

static volatile uint32_t *window;

static void outl(uint16_t port, uint32_t v) { __asm__ __volatile__("outl %0, %1" : : "a"(v), "Nd"(port)); }

static uint32_t inl(uint16_t port)
{
	uint32_t v;
	__asm__ __volatile__("inl %1, %0" : "=a"(v) : "Nd"(port));
	return v;
}

/* configuration dword REG of the function at A (bus 23:16, device 15:11, function 10:8) */
static uint32_t cfg_read(uint32_t a, uint32_t reg)
{
	outl(0xCF8, 0x80000000u | (a & 0x00FFFF00u) | (reg & 0xFCu));
	return inl(0xCFC);
}

uint32_t CTIL_N(host_pci_find)(uint32_t vendor, uint32_t device)
{
	uint32_t a, want = (device & 0xFFFFu) << 16 | (vendor & 0xFFFFu);
	for (a = 0; a < 0x10000u; a += 0x100u)
		if (cfg_read(a, 0) == want)
			return a;
	return 0xFFFFFFFFu;
}

uint32_t CTIL_N(host_pci_read32)(uint32_t a, uint32_t reg) { return cfg_read(a, reg); }

void CTIL_N(host_pci_write32)(uint32_t a, uint32_t reg, uint32_t v)
{
	outl(0xCF8, 0x80000000u | (a & 0x00FFFF00u) | (reg & 0xFCu));
	outl(0xCFC, v);
}

uint32_t CTIL_N(host_phys_map)(uint64_t phys, uint32_t bytes)
{
	int32_t va;
	if (phys >> 32)
		return 0;
	va = dos_sys(DOS_X_MAPPHYS, (uint32_t)phys, bytes, 0, 0);
	if (va == 0)
		return 0;
	window = (volatile uint32_t *)(uintptr_t)(uint32_t)va;
	return 1;
}

/* the loader's windows stay mapped to the end of the run (it has no unmap) */
void CTIL_N(host_phys_unmap)(void) { window = 0; }

void CTIL_N(host_vd_write32)(uint32_t offset, uint32_t v)
{
	if (window)
		window[offset >> 2] = v;
}

uint32_t CTIL_N(host_vd_read32)(uint32_t offset) { return window ? window[offset >> 2] : 0; }
