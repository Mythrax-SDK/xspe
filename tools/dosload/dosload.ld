/* dosload.ld - XSPE.COM's layout: a .COM file, loaded at offset 0x100 of its segment.
 * SPDX-License-Identifier: GPL-3.0-or-later */
OUTPUT_FORMAT("binary")
ENTRY(start)
SECTIONS
{
	. = 0x100;
	.text : { *(.text) }
	.data : { *(.data) *(.rodata*) }
	.bss (NOLOAD) : { *(.bss) }
	/DISCARD/ : { *(.comment) *(.note*) }
	ASSERT(bss_end < 0xFE00, "XSPE.COM: the loader and its buffers pass 64 KiB")
}
