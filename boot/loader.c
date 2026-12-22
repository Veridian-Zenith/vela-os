/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/*
 * Vela OS UEFI loader.
 *
 * This is intentionally a single small C translation unit with no libc and no
 * GNU-EFI. It is compiled as a PE32+ EFI application. The Hare kernel ELF is
 * embedded in the .rdata section by embed.S and is therefore covered by the
 * same Authenticode signature that UEFI Secure Boot verifies.
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;
typedef unsigned long long usize;

#define EFIAPI __attribute__((ms_abi))
#define NULL ((void *)0)

#define KERNEL_LOAD_ADDR 0x04000000ULL
#define KERNEL_MAX_BYTES (48ULL * 1024 * 1024)
#define BOOT_MAGIC 0x56454c41424f4f54ULL /* "VELABOOT" */
#define BOOT_VERSION 2

typedef u64 EFI_STATUS;
typedef void *EFI_HANDLE;
typedef struct {
    u32 a;
    u16 b;
    u16 c;
    u8 d[8];
} EFI_GUID;

typedef struct {
    u64 Signature;
    u32 Revision;
    u32 HeaderSize;
    u32 CRC32;
    u32 Reserved;
} EFI_TABLE_HEADER;

typedef struct {
    u16 ScanCode;
    u16 UnicodeChar;
} EFI_INPUT_KEY;

typedef struct EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL {
    EFI_STATUS (EFIAPI *Reset)(struct EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *, u8);
    EFI_STATUS (EFIAPI *OutputString)(struct EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *, u16 *);
    void *TestString;
    void *QueryMode;
    void *SetMode;
    void *SetAttribute;
    void *ClearScreen;
    void *SetCursorPosition;
    void *EnableCursor;
    void *Mode;
} EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL;

typedef struct {
    EFI_TABLE_HEADER Hdr;
    void *fns[44];
} EFI_BOOT_SERVICES;

typedef struct {
    EFI_TABLE_HEADER Hdr;
    u16 *FirmwareVendor;
    u32 FirmwareRevision;
    EFI_HANDLE ConsoleInHandle;
    void *ConIn;
    EFI_HANDLE ConsoleOutHandle;
    EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *ConOut;
    EFI_HANDLE StandardErrorHandle;
    EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *StdErr;
    void *RuntimeServices;
    EFI_BOOT_SERVICES *BootServices;
    u64 NumberOfTableEntries;
    void *ConfigurationTable;
} EFI_SYSTEM_TABLE;

#define EFI_SUCCESS 0ULL
#define EFI_ERROR_BIT (1ULL << 63)
#define EFI_BUFFER_TOO_SMALL (EFI_ERROR_BIT | 5ULL)

typedef EFI_STATUS (EFIAPI *EFI_ALLOCATE_PAGES)(u32 type, u32 memory_type, usize pages, u64 *memory);
typedef EFI_STATUS (EFIAPI *EFI_GET_MEMORY_MAP)(usize *map_size, void *map, usize *map_key,
                                                usize *desc_size, u32 *desc_version);
typedef EFI_STATUS (EFIAPI *EFI_FREE_POOL)(void *buffer);
typedef EFI_STATUS (EFIAPI *EFI_EXIT_BOOT_SERVICES)(EFI_HANDLE image, usize map_key);
typedef EFI_STATUS (EFIAPI *EFI_LOCATE_PROTOCOL)(EFI_GUID *guid, void *registration, void **interface);
typedef EFI_STATUS (EFIAPI *EFI_SET_WATCHDOG_TIMER)(usize timeout, u64 code, usize data_size, void *data);

typedef struct {
    EFI_GUID VendorGuid;
    void *VendorTable;
} EFI_CONFIGURATION_TABLE;

/* BootServices function indexes (UEFI 2.10, table 7-1, zero based after Hdr). */
#define BS_ALLOCATE_PAGES 2
#define BS_GET_MEMORY_MAP 4
#define BS_FREE_POOL 6
#define BS_EXIT_BOOT_SERVICES 26
#define BS_SET_WATCHDOG_TIMER 29
#define BS_LOCATE_PROTOCOL 37

/* ACPI RSDP configuration table GUIDs (ACPI 2.0+ and ACPI 1.0). */
static const EFI_GUID acpi20_guid = {
    0x8868e871U, 0xe4f1U, 0x11d3U,
    {0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81}
};
static const EFI_GUID acpi10_guid = {
    0xeb9d2d30U, 0x2d88U, 0x11d3U,
    {0x9a, 0x16, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d}
};

#define ALLOCATE_ADDRESS 2
#define EFI_LOADER_CODE 1

/* UEFI Graphics Output Protocol. */
static const EFI_GUID gop_guid = {
    0x9042a9deU, 0x23dcU, 0x4a38U,
    {0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a}
};

typedef struct {
    u32 Version;
    u32 HorizontalResolution;
    u32 VerticalResolution;
    u32 PixelFormat;
    u32 PixelInformation[4];
    u32 PixelsPerScanLine;
} EFI_GOP_MODE_INFO;

typedef struct {
    u32 MaxMode;
    u32 Mode;
    EFI_GOP_MODE_INFO *Info;
    usize SizeOfInfo;
    u64 FrameBufferBase;
    usize FrameBufferSize;
} EFI_GOP_MODE;

typedef struct {
    EFI_STATUS (EFIAPI *QueryMode)(void *self, u32 mode, usize *info_size, EFI_GOP_MODE_INFO **info);
    EFI_STATUS (EFIAPI *SetMode)(void *self, u32 mode);
    void *Blt;
    EFI_GOP_MODE *Mode;
} EFI_GOP;

/* Kernel ABI. Keep this layout in sync with kernel/boot/boot.ha. */
typedef struct {
    u64 magic;
    u32 version;
    u32 fb_width;
    u32 fb_height;
    u32 fb_stride;
    u32 fb_format;
    u32 fb_red_mask;
    u32 fb_green_mask;
    u32 fb_blue_mask;
    u64 fb_base;
    u64 fb_size;
    u64 kernel_phys;
    u64 kernel_size;
    u64 mmap_addr;
    u64 mmap_count;
    u64 mmap_entry_size;
    u64 loader_sig;
    u64 runtime_services;
    u64 rsdp_addr;
    u64 reserved[3];
} BootInfo;

typedef struct {
    u64 base;
    u64 pages;
    u32 type;
    u32 reserved;
} VelaMmapEntry;

#define MMAP_MAX_ENTRIES 1024
#define RAW_MMAP_BYTES (128 * 1024)

static BootInfo g_boot;
static VelaMmapEntry g_mmap[MMAP_MAX_ENTRIES];
static u8 g_raw_mmap[RAW_MMAP_BYTES];

/* ELF64 structures. */
typedef struct {
    u8 ident[16];
    u16 type;
    u16 machine;
    u32 version;
    u64 entry;
    u64 phoff;
    u64 shoff;
    u32 flags;
    u16 ehsize;
    u16 phentsize;
    u16 phnum;
    u16 shentsize;
    u16 shnum;
    u16 shstrndx;
} Elf64_Ehdr;

typedef struct {
    u32 type;
    u32 flags;
    u64 offset;
    u64 vaddr;
    u64 paddr;
    u64 filesz;
    u64 memsz;
    u64 align;
} Elf64_Phdr;

/* Symbols from embed.S. */
extern const u8 vela_kernel_start[];
extern const u8 vela_kernel_end[];
extern void vela_enter(void *entry, BootInfo *info) __attribute__((noreturn));

_Static_assert(sizeof(EFI_TABLE_HEADER) == 24, "EFI table header layout");
_Static_assert(sizeof(BootInfo) == 144, "BootInfo layout changed");
_Static_assert(sizeof(VelaMmapEntry) == 24, "memory map entry layout");

static void *memcpy(void *dst, const void *src, usize n) {
    u8 *d = (u8 *)dst;
    const u8 *s = (const u8 *)src;
    for (usize i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

static void *memset(void *dst, u8 value, usize n) {
    u8 *d = (u8 *)dst;
    for (usize i = 0; i < n; i++) d[i] = value;
    return dst;
}

static inline void outb(u16 port, u8 value) {
    __asm__ volatile("outb %0, %1" : : "a"(value), "Nd"(port));
}

static inline u8 inb(u16 port) {
    u8 value;
    __asm__ volatile("inb %1, %0" : "=a"(value) : "Nd"(port));
    return value;
}

static void serial_init(void) {
    outb(0x3f9, 0x00);
    outb(0x3fb, 0x80);
    outb(0x3f8, 0x01);
    outb(0x3f9, 0x00);
    outb(0x3fb, 0x03);
    outb(0x3fa, 0xc7);
    outb(0x3fc, 0x0b);
}

static void serial_putc(char c) {
    for (int i = 0; i < 100000; i++) {
        if (inb(0x3fd) & 0x20) break;
    }
    outb(0x3f8, (u8)c);
}

static void serial_puts(const char *s) {
    while (*s) serial_putc(*s++);
}

static void serial_hex(u64 value) {
    static const char digits[] = "0123456789abcdef";
    serial_puts("0x");
    for (int shift = 60; shift >= 0; shift -= 4) {
        serial_putc(digits[(value >> shift) & 0xf]);
    }
}

static void serial_dec(u64 value) {
    char buf[24];
    int n = 0;
    if (value == 0) {
        serial_putc('0');
        return;
    }
    while (value > 0 && n < (int)sizeof(buf)) {
        buf[n++] = (char)('0' + (value % 10));
        value /= 10;
    }
    while (n > 0) serial_putc(buf[--n]);
}

static void con_puts(EFI_SYSTEM_TABLE *st, const char *s) {
    if (st == NULL || st->ConOut == NULL) return;
    u16 line[128];
    usize n = 0;
    while (*s && n + 2 < sizeof(line) / sizeof(line[0])) {
        if (*s == '\n') line[n++] = '\r';
        line[n++] = (u16)(u8)*s++;
    }
    line[n] = 0;
    st->ConOut->OutputString(st->ConOut, line);
}

static int guid_eq(const EFI_GUID *a, const EFI_GUID *b) {
    if (a->a != b->a || a->b != b->b || a->c != b->c) return 0;
    for (int i = 0; i < 8; i++) {
        if (a->d[i] != b->d[i]) return 0;
    }
    return 1;
}

static u64 find_rsdp(EFI_SYSTEM_TABLE *st) {
    if (st == NULL || st->ConfigurationTable == NULL) return 0;
    u64 first = 0;
    for (u64 i = 0; i < st->NumberOfTableEntries; i++) {
        const EFI_CONFIGURATION_TABLE *ct = (const EFI_CONFIGURATION_TABLE *)
            ((const u8 *)st->ConfigurationTable + i * sizeof(EFI_CONFIGURATION_TABLE));
        if (guid_eq(&ct->VendorGuid, &acpi20_guid)) return (u64)(usize)ct->VendorTable;
        if (first == 0 && guid_eq(&ct->VendorGuid, &acpi10_guid)) {
            first = (u64)(usize)ct->VendorTable;
        }
    }
    return first;
}

static void fail(EFI_SYSTEM_TABLE *st, const char *msg, u64 code) {
    serial_puts("[loader] FAIL: ");
    serial_puts(msg);
    serial_puts(" status=");
    serial_hex(code);
    serial_puts("\n");
    con_puts(st, "Vela loader error: ");
    con_puts(st, msg);
    con_puts(st, "\r\n");
}

/* The compiler rejects some direct void* to function-pointer casts, so all
 * BootServices calls go through these small typed helpers. */
static EFI_BOOT_SERVICES *g_bs;

static EFI_STATUS choose_mode(EFI_GOP *gop) {
    EFI_GOP_MODE *mode = gop->Mode;
    u32 best_mode = mode->Mode;
    u64 best_area = 0;

    for (u32 m = 0; m < mode->MaxMode; m++) {
        usize info_size = 0;
        EFI_GOP_MODE_INFO *info = NULL;
        EFI_STATUS st = gop->QueryMode(gop, m, &info_size, &info);
        if (st != EFI_SUCCESS || info == NULL) continue;
        if (info->PixelFormat <= 1 && info->HorizontalResolution >= 800 &&
            info->VerticalResolution >= 600 && info->HorizontalResolution <= 1920 &&
            info->VerticalResolution <= 1080) {
            u64 area = (u64)info->HorizontalResolution * info->VerticalResolution;
            if (area > best_area) {
                best_area = area;
                best_mode = m;
            }
        }
        EFI_FREE_POOL free_pool = (EFI_FREE_POOL)g_bs->fns[BS_FREE_POOL];
        free_pool(info);
    }

    if (best_mode != mode->Mode) {
        EFI_STATUS st = gop->SetMode(gop, best_mode);
        if (st != EFI_SUCCESS) return st;
    }
    return EFI_SUCCESS;
}

static u32 normalize_type(u32 t) {
    switch (t) {
    case 7: /* EfiConventionalMemory */
        return 1;
    case 1: /* EfiLoaderCode (reclaimable after ExitBootServices) */
    case 2: /* EfiLoaderData */
    case 3: /* EfiBootServicesCode */
    case 4: /* EfiBootServicesData */
        return 1;
    case 11: /* EfiMemoryMappedIO */
        return 3;
    default:
        return 2;
    }
}

static int load_kernel(u64 *entry_out, u64 *size_out) {
    const u8 *image = vela_kernel_start;
    usize image_size = (usize)(vela_kernel_end - vela_kernel_start);
    if (image_size < sizeof(Elf64_Ehdr)) {
        serial_puts("[loader] kernel blob too small\n");
        return 0;
    }
    const Elf64_Ehdr *eh = (const Elf64_Ehdr *)image;
    if (eh->ident[0] != 0x7f || eh->ident[1] != 'E' || eh->ident[2] != 'L' || eh->ident[3] != 'F' ||
        eh->ident[4] != 2 || eh->ident[5] != 1 || eh->machine != 62 || eh->phentsize != sizeof(Elf64_Phdr)) {
        serial_puts("[loader] bad kernel ELF header\n");
        return 0;
    }

    u64 min_addr = ~0ULL;
    u64 max_addr = 0;
    for (u16 i = 0; i < eh->phnum; i++) {
        const Elf64_Phdr *ph = (const Elf64_Phdr *)(image + eh->phoff + (u64)i * eh->phentsize);
        if (ph->type != 1 || ph->memsz == 0) continue;
        if (ph->paddr < KERNEL_LOAD_ADDR) {
            serial_puts("[loader] kernel segment linked too low\n");
            return 0;
        }
        if (ph->offset > image_size || ph->filesz > image_size - ph->offset || ph->filesz > ph->memsz) {
            serial_puts("[loader] kernel segment outside blob\n");
            return 0;
        }
        if (ph->paddr < min_addr) min_addr = ph->paddr;
        if (ph->paddr + ph->memsz > max_addr) max_addr = ph->paddr + ph->memsz;
    }
    if (min_addr != KERNEL_LOAD_ADDR) {
        serial_puts("[loader] kernel must be linked at KERNEL_LOAD_ADDR\n");
        return 0;
    }
    u64 size = (max_addr - KERNEL_LOAD_ADDR + 4095ULL) & ~4095ULL;
    if (size == 0 || size > KERNEL_MAX_BYTES) {
        serial_puts("[loader] kernel size invalid\n");
        return 0;
    }

    EFI_ALLOCATE_PAGES allocate_pages = (EFI_ALLOCATE_PAGES)g_bs->fns[BS_ALLOCATE_PAGES];
    u64 addr = KERNEL_LOAD_ADDR;
    usize pages = (usize)(size / 4096ULL);
    EFI_STATUS st = allocate_pages(ALLOCATE_ADDRESS, EFI_LOADER_CODE, pages, &addr);
    if (st != EFI_SUCCESS || addr != KERNEL_LOAD_ADDR) {
        serial_puts("[loader] AllocatePages at kernel address failed\n");
        return 0;
    }
    memset((void *)(usize)KERNEL_LOAD_ADDR, 0, (usize)size);

    for (u16 i = 0; i < eh->phnum; i++) {
        const Elf64_Phdr *ph = (const Elf64_Phdr *)(image + eh->phoff + (u64)i * eh->phentsize);
        if (ph->type != 1 || ph->memsz == 0) continue;
        u8 *dst = (u8 *)(usize)ph->paddr;
        memcpy(dst, image + ph->offset, (usize)ph->filesz);
        if (ph->memsz > ph->filesz) {
            memset(dst + ph->filesz, 0, (usize)(ph->memsz - ph->filesz));
        }
    }
    *entry_out = eh->entry;
    *size_out = size;
    return 1;
}

EFI_STATUS EFIAPI efi_main(EFI_HANDLE image_handle, EFI_SYSTEM_TABLE *st) {
    serial_init();
    serial_puts("[loader] Vela UEFI loader\n");
    if (st == NULL || st->BootServices == NULL) {
        serial_puts("[loader] no boot services\n");
        return 1;
    }
    g_bs = st->BootServices;
    EFI_STATUS status;

    /* The firmware watchdog must not reset a kernel that owns the timer. */
    EFI_SET_WATCHDOG_TIMER set_watchdog = (EFI_SET_WATCHDOG_TIMER)g_bs->fns[BS_SET_WATCHDOG_TIMER];
    set_watchdog(0, 0, 0, NULL);

    /* Locate the Graphics Output Protocol. */
    EFI_LOCATE_PROTOCOL locate_protocol = (EFI_LOCATE_PROTOCOL)g_bs->fns[BS_LOCATE_PROTOCOL];
    EFI_GOP *gop = NULL;
    status = locate_protocol((EFI_GUID *)&gop_guid, NULL, (void **)&gop);
    if (status != EFI_SUCCESS || gop == NULL || gop->Mode == NULL || gop->Mode->Info == NULL) {
        fail(st, "GOP not found", status);
        return status;
    }
    status = choose_mode(gop);
    if (status != EFI_SUCCESS) {
        fail(st, "could not set display mode", status);
        return status;
    }

    EFI_GOP_MODE_INFO *mode_info = gop->Mode->Info;
    u32 width = mode_info->HorizontalResolution;
    u32 height = mode_info->VerticalResolution;
    u32 stride = mode_info->PixelsPerScanLine;
    u32 format = mode_info->PixelFormat;
    if (format > 1 || gop->Mode->FrameBufferBase == 0) {
        fail(st, "unsupported framebuffer format", format);
        return status;
    }
    serial_puts("[loader] display ");
    serial_dec(width);
    serial_puts("x");
    serial_dec(height);
    serial_puts(" stride=");
    serial_dec(stride);
    serial_puts(" format=");
    serial_dec(format);
    serial_puts("\n");

    u64 kernel_entry = 0;
    u64 kernel_size = 0;
    if (!load_kernel(&kernel_entry, &kernel_size)) {
        fail(st, "kernel load failed", 0);
        return 1;
    }
    serial_puts("[loader] embedded kernel loaded at ");
    serial_hex(KERNEL_LOAD_ADDR);
    serial_puts(" size=");
    serial_dec(kernel_size);
    serial_puts(" bytes\n");

    /* Final memory map. No boot-services allocation happens after this point. */
    usize map_size = sizeof(g_raw_mmap);
    usize map_key = 0;
    usize desc_size = 0;
    u32 desc_version = 0;
    EFI_GET_MEMORY_MAP get_memory_map = (EFI_GET_MEMORY_MAP)g_bs->fns[BS_GET_MEMORY_MAP];
    status = get_memory_map(&map_size, g_raw_mmap, &map_key, &desc_size, &desc_version);
    if (status != EFI_SUCCESS) {
        fail(st, "GetMemoryMap failed", status);
        return status;
    }
    if (desc_size < 40 || map_size > sizeof(g_raw_mmap)) {
        fail(st, "memory map descriptor size unexpected", desc_size);
        return 1;
    }

    u64 count = map_size / desc_size;
    if (count > MMAP_MAX_ENTRIES) {
        fail(st, "memory map exceeds loader table", count);
        return 1;
    }
    for (u64 i = 0; i < count; i++) {
        const u8 *d = g_raw_mmap + i * desc_size;
        u32 raw_type = *(const u32 *)(d + 0);
        u64 phys = *(const u64 *)(d + 8);
        u64 pages = *(const u64 *)(d + 24);
        g_mmap[i].base = phys;
        g_mmap[i].pages = pages;
        g_mmap[i].type = normalize_type(raw_type);
        g_mmap[i].reserved = 0;
    }

    memset(&g_boot, 0, sizeof(g_boot));
    g_boot.magic = BOOT_MAGIC;
    g_boot.version = BOOT_VERSION;
    g_boot.fb_width = width;
    g_boot.fb_height = height;
    g_boot.fb_stride = stride;
    g_boot.fb_format = format;
    if (format == 0) {
        g_boot.fb_red_mask = 0x000000ffU;
        g_boot.fb_green_mask = 0x0000ff00U;
        g_boot.fb_blue_mask = 0x00ff0000U;
    } else {
        g_boot.fb_red_mask = 0x00ff0000U;
        g_boot.fb_green_mask = 0x0000ff00U;
        g_boot.fb_blue_mask = 0x000000ffU;
    }
    g_boot.fb_base = gop->Mode->FrameBufferBase;
    g_boot.fb_size = gop->Mode->FrameBufferSize;
    g_boot.kernel_phys = KERNEL_LOAD_ADDR;
    g_boot.kernel_size = kernel_size;
    g_boot.mmap_addr = (u64)(usize)&g_mmap[0];
    g_boot.mmap_count = count;
    g_boot.mmap_entry_size = sizeof(VelaMmapEntry);
    g_boot.loader_sig = 0x56454c41ULL; /* "VELA" */
    g_boot.runtime_services = (u64)(usize)st->RuntimeServices;
    g_boot.rsdp_addr = find_rsdp(st);
    serial_puts("[loader] acpi rsdp=");
    serial_hex(g_boot.rsdp_addr);
    serial_puts("\n");

    EFI_EXIT_BOOT_SERVICES exit_boot_services = (EFI_EXIT_BOOT_SERVICES)g_bs->fns[BS_EXIT_BOOT_SERVICES];
    status = exit_boot_services(image_handle, map_key);
    if (status != EFI_SUCCESS) {
        fail(st, "ExitBootServices failed", status);
        return status;
    }

    serial_puts("[loader] secure UEFI boot chain handed off; entering kernel\n");
    vela_enter((void *)(usize)kernel_entry, &g_boot);
}
