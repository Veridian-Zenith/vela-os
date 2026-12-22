/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)
PHDRS {
	text PT_LOAD FLAGS(5);
	data PT_LOAD FLAGS(6);
}

SECTIONS {
	. = 0x04000000;
	_kernel_start = .;

	.text : {
		KEEP(*(.text._start))
		*(.text)
		*(.text.*)
	} :text

	. = ALIGN(4096);
	.data.hare_init_array : {
		PROVIDE_HIDDEN(__hare_init_array_start = .);
		KEEP(*(.data.hare_init_array))
		PROVIDE_HIDDEN(__hare_init_array_end = .);
	} :data

	.data.hare_fini_array : {
		PROVIDE_HIDDEN(__hare_fini_array_start = .);
		KEEP(*(.data.hare_fini_array))
		PROVIDE_HIDDEN(__hare_fini_array_end = .);
	} :data

	.rodata : {
		*(.rodata)
		*(.rodata.*)
	} :data

	.data : {
		*(.data)
		*(.data.*)
	} :data

	.bss (NOLOAD) : {
		*(.bss)
		*(.bss.*)
		*(COMMON)
		. = ALIGN(4096);
		_heap_start = .;
		. += 0x01800000; /* 24 MiB kernel heap arena */
		_heap_end = .;
		. = ALIGN(16);
		_kernel_stack_bottom = .;
		. += 0x00010000; /* 64 KiB boot stack */
		_kernel_stack_top = .;
		. = ALIGN(4096);
	} :data

	_kernel_end = .;

	/DISCARD/ : {
		*(.eh_frame)
		*(.note.*)
		*(.comment)
	}
}
