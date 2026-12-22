# Vela OS Research Record

This is the research and design record behind Vela OS 0.1 "First Light". It is
written to be auditable: research claims are tagged with their evidence
source, and claims about Vela itself are tagged **[local]** only when they
were actually observed in this repository.

**Evidence tags**

- **[spec]** primary specification or vendor documentation.
- **[upstream]** documentation, source or release notes from a project.
- **[paper]** peer-reviewed or conference publication.
- **[third-party]** measurement published by someone other than us and not
  independently reproduced here.
- **[local]** measured or observed in this repository during this build.
- **[plan]** decision or design for work not yet implemented.

`[upstream]` is also used for maintained community references such as the
OSDev wiki where no vendor document is convenient.

The brief: a desktop-first, native, efficient operating system from scratch,
UEFI only, no BIOS, no VMs or sandboxes, no GNU Rust/Limine shortcuts, with a
credible mobile path later. Efficiency is not an excuse to be minimal: the
system should be a real desktop, and each subsystem should be chosen or
rejected for stated reasons, including niche alternatives.

## 0. How the research was done

1. **Primary sources first**: Intel SDM volume 3A for paging/PAT, Microsoft PE
   format and Secure Boot servicing guidance, UEFI 2.11 for GOP and boot
   services, ACPI 6.6 for tables/FADT/MADT/HPET, upstream documentation for
   Hare 0.26.3 and QBE 1.3 IL, lwIP, littlefs, Btrfs, dm-verity, TPM PCR
   conventions, PipeWire/JACK/ALSA latency notes.
2. **Upstream code and package metadata** for dependency and size questions:
   wlroots, Blend2D, tiny-skia, smoltcp, labwc issue reports, Arch package
   dependency lists.
3. **Independent measurements**: Theseus OSDI'20, seL4 performance and
   whitepaper, Redox EEVDF results, Unikraft EuroSys'21, Blend2D benchmarks.
   These are quoted as external evidence, not as our own measurements.
4. **Local experiments**: staged Hare/QBE toolchain size, kernel and loader
   builds, OVMF boot logs, framebuffer captures, QEMU monitor input injection,
   Secure Boot signed/unsigned boot tests. These are the only numbers we treat
   as proven for Vela itself.
5. **Conflict resolution**: where sources disagreed, we preferred primary
   specs and direct tests. Example: PE data appended as a post-image overlay is
   not reliably covered by section hashing; we embedded the kernel ELF in a
   real `.rdata` section and verified the result with `sbverify` and OVMF.

There are no benchmarks of Vela on real hardware. QEMU TCG/OVMF results describe
the boot path and UI behaviour only and are far from native performance.

---

## 1. Language and compiler

### Decision

- **Kernel and desktop: Hare 0.26.3** compiled by **harec** to **QBE IR** and
  lowered by **QBE 1.3** to x86-64.
- **UEFI loader: one small C file** compiled with clang and linked with
  lld-link (PE32+). C is used only where the UEFI ABI is C-like and the loader
  must stay small and auditable.
- No libc, no LLVM, no Rust, no Go runtime, no GC.

### Why Hare + QBE

- **Freestanding is an official build mode**: Hare documents `hare build -F`
  for no-libc builds with a user-provided runtime, which is exactly what
  `kernel/rt` implements [upstream: Hare freestanding docs]. The kernel uses
  the upstream runtime's allocator, heap and memory routines copied from the
  installed Hare 0.26.3 source (`malloc.ha`, `heap.ha`, `ensure.ha`,
  `memfunc_ptr.ha`, `memcpy.ha`, `memmove.ha`, `memset.ha`, `strcmp.ha`), with
  our own startup, linker script and page allocator hooks.
- **Small toolchain**: staging Hare 0.26.3, harec and QBE 1.3 produced binaries
  of about 1.5 MiB (`hare`), 351 KiB (`harec`) and 280 KiB (`qbe`) [local]. The
  compiler itself is not in the boot image; only the 337 KiB kernel ELF is.
- **Language features fit a kernel**: slices with bounds checks, non-null
  pointers, tagged unions, explicit error handling (`!`/`?`), `defer`/`ensure`,
  manual memory management, no hidden exception unwinding and no GC. There is
  no borrow checker; unsafe code is possible and assembly escape hatches exist.
- **QBE 1.3 quality is adequate, not maximal**: Hare's FAQ reports typical
  codegen in the 25-75% of LLVM range [upstream: Hare FAQ], while QBE 1.3's
  release notes report CoreMark above 63% of gcc -O2 unmodified and around 70%
  with tuning [upstream: QBE 1.3 release, LWN coverage]. These are upstream
  claims, not our measurements. For an event loop, text rendering and UI
  composition, memory traffic and drawing dominate, so a small predictable
  compiler was preferred over an LLVM-scale dependency.
- **Release timing**: Hare 0.26.3 was released 2026-12-01 [upstream: Hare
  0.26.3 release notes], so the toolchain is current and the language is still
  evolving.

### Costs and risks we accept

- QBE has fewer optimisations than LLVM (limited auto-vectorisation, less
  aggressive inlining and scheduling). Compute-heavy future work (audio DSP,
  image scaling, crypto, TLS, GPU command submission) may need hand-tuned code
  or a second code generator. That is a deliberate trade for a 2 MiB-class
  compiler instead of a multi-hundred-MiB LLVM install.
- Hare's ecosystem is small. Drivers and libraries are ours to write or port.
- Hare is not formally verified; memory safety is not proven. One compiler or
  `unsafe` bug in kernel mode can corrupt anything.
- `tools/setup-toolchain.sh` pins exact Arch Linux x86_64 packages (Hare
  0.26.3-1, harec 0.26.3-1, QBE 1.3-1), downloads them from
  `archive.archlinux.org` and verifies pinned SHA-256 digests before
  extraction [local: archive URLs and digests checked]. Non-x86_64 hosts must
  follow the upstream bootstrap guide or build from source; compiler upgrades
  must be treated like ABI changes.

### Toolchain documentation notes (Hare 0.26.3, harec, QBE 1.3)

The build commands and kernel style come from the current upstream
 documentation, not from memory:

- **Freestanding builds**: Hare documents `-F` (no libc) and a custom runtime
  (`-R`) for freestanding targets; `kernel/rt` supplies startup, page
  allocator hooks and the upstream allocator/heap/mem routines
  [upstream: Hare freestanding builds]. The build uses the pinned 0.26.3
  toolchain; the host `hare` package is also 0.26.3 (`hare version`).
- **Assembly sources**: Hare's assembly-source rules explain how `.s` files
  join a package and how globals use the dotted package namespace. Vela's
  `cpu.tss`, `cpu.ist*_stack`, `cpu.isr_stub_table`, `k_pml4`, `k_pds`,
  `k_high_pds` and `x86` helpers follow that scheme [upstream: Hare assembly
  sources].
- **Attributes**: the Hare 0.26.3 language reference lists the attributes used
  here (`@symbol`, `@packed`, `@init`, `@fini`, `@test`, `@threadlocal`,
  `@undefined`) and has no `@section`, `@align`, `@inline` or `volatile`
  qualifier. That is why BSS page tables and IST stacks live in a `.s` file,
  and why MMIO/port I/O use asm wrappers (`x86.mmio_read32/write32` etc.)
  instead of a volatile pointer [upstream: Hare language reference].
- **No atomics**: Hare 0.26.3 has no atomic or memory-order operations. With
  one CPU and interrupt gates, the kernel uses short `cli`/`sti` windows in
  the input queue and no lock-free structures; SMP work would need an asm or
  compiler path for atomics.
- **Cross-compilation**: Hare's cross-build documentation was checked for
  target flags and runtime selection; the pinned toolchain emits x86-64 for
  bare metal through `-F -R` [upstream: Hare cross builds].
- **QBE 1.3**: the QBE IL documentation and 1.3 release notes were reviewed
  for the backend's limits. QBE 1.3's driver has only `-o`, `-t`, `-d` and
  `-h` flags; its optimisation passes always run (there is no `-O0`/`-O2`
  switch), and 1.3 has no function inlining. Hare recommends arrays over
  slices for hot data where bounds and header costs matter, which matches the
  fixed arrays and static tables used in `mem`, `cpu` and `acpi` [upstream:
  QBE IL documentation, QBE 1.3 release notes]. The kernel therefore keeps
  hot paths allocation-free and uses explicit fixed-size buffers.

### Alternatives evaluated and rejected

| Option | Why it was considered | Why it was rejected |
|---|---|---|
| **Rust** (`no_std`, kernel crates, Redox/Theseus) | Memory safety, strong ecosystem, real SAS and microkernel precedents | LLVM dependency, large toolchain and crate ecosystem, and the brief explicitly rules out the comfortable Rust path; `unsafe` is still required for paging, port I/O and boot |
| **Zig** | Explicit allocators, `comptime`, easy cross-compilation, no hidden runtime | LLVM-centric default toolchain and large distribution; language and std are pre-1.0 and moving; freestanding kernel still needs its own runtime and build rules |
| **Odin** | Good data-oriented syntax, explicit memory management | LLVM dependency; desktop/game-oriented std; weak freestanding OS story |
| **C3** | Modernised C with contracts and slices | LLVM-based, young language and ecosystem; no freestanding OS precedent |
| **V** | Self-hosted, simple syntax | GC/autofree runtime model and large stdlib; not designed for freestanding kernels; small OS ecosystem |
| **Austral** | Linear types give strong resource discipline | LLVM-based; very small ecosystem and tooling; linear type ergonomics for low-level paging/IRQ code unproven |
| **Nim** | Productive, compiles via C/LLVM/JS | Runtime/GC/ARC and exception model complicate freestanding kernels; heavy toolchain; not a systems-first design |
| **Ada / SPARK** | Strong typing, contracts, formal verification, safety-critical track record | GNAT toolchain is large; tasking/exception runtime needs certification for bare metal; verification effort is valuable but does not fit a 2 MiB class toolchain goal |
| **Oberon / Active Oberon** | Minimal, clean, self-hosting, historically ran on bare metal | Tiny modern ecosystem, limited tooling and libraries, fewer contributors; good inspiration, impractical alone |
| **Forth** | Smallest possible interactive system; bootstrap friendly | Hard to maintain a 3,000-line typed compositor and services; no static type safety; niche hardware/firmware only |
| **Myrddin** | Small self-hosted compiler, no LLVM | Very small ecosystem and community; uncertain long-term maintenance |
| **Jai** | High-performance game-focused systems language | Closed/proprietary; not an open foundation for an OS |
| **Tiny C compilers** (TCC, chibicc, cproc) | Tiny, fast, easy bootstrap | C-only kernel lacks slices/error unions; using C everywhere would sacrifice the safety and ergonomics we wanted; kept C for the loader only |

Managed-runtime languages (Go, Java/Kotlin, C#, Swift, D) were not serious
candidates: GC/runtimes and large support libraries conflict with a single
address-space bare-metal boot. C++ was rejected for the kernel because it
would repeat the C-with-extra-complexity path (and exceptions/RTTI need runtime
support); it remains acceptable for host tools only.

Niche inspiration kept: Oberon's small modular systems, Forth's REPL as a
debugging style (the shell), and capability systems (section 3 and 11).

---

## 2. Boot and firmware

### UEFI only

- BIOS/CSM was rejected: 16-bit real mode, 640 KiB conventions and option ROM
  legacy contradict a clean 64-bit native design, and modern laptops are UEFI
  Class 3 (no CSM). UEFI also gives us GOP, a memory map and a signed PE/COFF
  loading path across x86-64 and potentially ARM64.
- ARM64 phones typically boot with U-Boot/device-tree rather than UEFI; that is
  a mobile-path problem for later (section 10), not a reason to carry BIOS.

### Own loader instead of an existing bootloader

| Option | Assessment |
|---|---|
| **Limine** | Capable, modern, many features; explicitly ruled out by the brief; also brings a large Linux-oriented protocol and its own license/code surface |
| **GRUB** | Huge modular codebase, config language, need for shim/dbx on Secure Boot and multiboot protocol; opposite of a small owned chain |
| **systemd-boot** | UEFI boot manager tied to Unified Kernel Images and Linux-style PE kernels; would mean making the Hare kernel a PE image or wrapping it and depending on systemd tooling |
| **rEFInd** | Mostly a graphical boot manager launching EFI applications; not a minimal loader for a raw ELF kernel |
| **LinuxBoot** | Uses a Linux kernel as firmware, contradicting no-Linux/no-bloat and bringing drivers just to boot |
| **Everything in one PE kernel** | Would let firmware load the kernel directly, but firmware only relocates PE images; we still need our own ELF loader, page-table setup, map handling and handoff, which is what the loader does |

### What our loader does (and why)

- Locates GOP by its GUID, enumerates modes, picks the largest 32-bit
  RGBX/BGRX mode between 800x600 and 1920x1080 (chosen on OVMF: 1920x1080
  BGRX, stride 1920; 1600x900 BGRX is also checked) [local]. 32 bpp only;
  other formats are rejected with a serial message. A later version should add
  a Blt-based fallback for firmware that exposes only unusual formats.
- Validates the embedded ELF64: magic, machine x86-64, program headers inside
  the blob, first segment linked exactly at `0x04000000`, total size within
  48 MiB. It does not validate a hash; integrity comes from Secure Boot over
  the whole PE file.
- Allocates the kernel memory image with `AllocatePages(AllocateAddress,
  EfiLoaderCode)`, zeros it (BSS arena and stack), copies PT_LOAD segments.
- Calls `GetMemoryMap` with a 128 KiB static raw buffer, collapses UEFI types
  into usable/reserved/MMIO entries and copies them into static storage.
- Caps the normalized map at 1024 entries; if it does not fit, prints a serial
  error and stops instead of truncating. Finds the ACPI RSDP through the UEFI
  configuration table GUIDs (`8868e871-e4f1-11d3-bc22-0080c73c8881` for ACPI
  2.0+, `eb9d2d30-2d88-11d3-9a16-0090273fc14d` for ACPI 1.0), calls
  `SetWatchdogTimer(0, 0, 0, NULL)` so firmware does not reset a slow boot,
  fills the 144-byte BootInfo v2 (version 2, `rsdp_addr`, GOP colour masks),
  calls `ExitBootServices` with the matching map key, then jumps with `cli`.
  No firmware calls after that [spec: UEFI 2.11 configuration table; ACPI 6.6
  RSDP; local: OVMF logs `acpi rsdp=...`].
- BootInfo is asserted with `_Static_assert(sizeof(BootInfo) == 144)` and
  `sizeof(VelaMmapEntry) == 24` on the C side and mirrored in
  `kernel/boot/boot.ha`. `rsdp_addr` replaced the first reserved word (still
  144 bytes total). The loader fills `fb_red_mask/green_mask/blue_mask` from
  the selected GOP mode; the kernel carries them but `gfx` still accepts only
  `PixelFormat <= 1` (RGBX/BGRX).
- **Lesson learned locally:** UEFI memory map descriptors are 48 bytes on OVMF,
  and an allocation between `GetMemoryMap` and `ExitBootServices` invalidates
  the map key. The loader does all allocations before the final map call. The
  kernel copies the normalized map into its own BSS before touching the heap,
  because loader pages are reclaimable after handoff.

### Secure Boot, certificates and measured boot

- **PE/COFF section hashing**: Authenticode signs a PE image by hashing its
  headers and sections, then storing a certificate table whose location is
  excluded from the hash. Data appended after the image as an overlay is not
  part of section hashing, and firmware handling of overlays varies. Therefore
  the kernel ELF is embedded in `.rdata` via `.incbin`, not appended, so one
  signature covers loader and kernel [spec: Microsoft PE format; local:
  `sbverify` + OVMF test].
- **Microsoft 2011 CA sunset**: Microsoft's servicing notices list expiration
  of the KEK CA 2011 on 2026-06-24, UEFI CA 2011 on 2026-06-27 and Windows
  Production PCA 2011 on 2026-10-19, with 2023 replacement CAs (KEK CA 2023,
  UEFI CA 2023, Windows UEFI CA 2023) [spec: Microsoft Secure Boot certificate
  expiration and KB5132953 bootloader updates]. As of December 2026 those 2011
  certificates are past their validity dates. A real Vela release cannot rely
  on the old 2011 CA chain: it must use an updated firmware db (2023 CAs),
  enroll its own PK/KEK and sign with its own db, or use a third-party UEFI CA
  signing service. Our lab test intentionally enrolls a private PK/KEK/db and
  disables Microsoft certs (`--no-microsoft`), so it does not depend on either
  Microsoft chain.
- **Unified Kernel Image (UKI) and TPM PCR conventions**: systemd's UKI is a PE
  binary combining kernel, initrd, command line and other sections;
  `systemd-measure` computes PCR values, and systemd documents PCR usage:
  PCR 4 (boot manager code), PCR 7 (Secure Boot policy/state), PCR 11 (UKI
  section names and data via EV_IPL), PCR 12 (kernel command line)
  [upstream: uapi-group UKI specification, systemd TPM2 PCR measurements].
  These PCR numbers are conventions, not silicon rules. Vela does not have a
  TPM driver or event log yet; section 6 of `SECURE-BOOT.md` describes the
  planned adaptation: measure loader + kernel sections into PCR 4/11-like
  events, record Secure Boot state in PCR 7, seal secrets to a policy, and use
  an external event log for attestation.
- **dm-verity**: Linux's dm-verity provides transparent integrity checking of
  a read-only block device via a Merkle hash tree, but its security depends on
  a trusted root hash delivered by a signed boot image or sealed in TPM
  [spec: kernel dm-verity docs, Android verified boot docs]. The hash chain
  alone does not prove authenticity. Vela's planned verified root filesystem
  will pin a Merkle root in the signed loader/kernel manifest; no storage
  driver or hash tree exists yet.

### Other firmware choices

- We use OVMF 4M (`OVMF_CODE.4m.fd` / `OVMF_VARS.4m.fd`) for tests and
  `OVMF_CODE.secboot.4m.fd` with SMM and a secure pflash for the Secure Boot
  test. Real firmware is a major unknown (memory map shape, GOP placement,
  above-4 GiB framebuffer, buggy `ExitBootServices`, broken TPM event logs).
- ACPI is now parsed in the kernel (RSDP, RSDT/XSDT, FADT, MADT, HPET) using
  the loader's RSDP hint or an EBDA/`0xe0000` scan with checksum checks. The
  FADT reset register drives `reboot` (falling back to the 8042 pulse) and the
  PM1 control block gets S5 SLP_TYP 0 for `shutdown`, tested in OVMF. DSDT/AML
  parsing, real `\_S5` values, PCI config-space reset, power button, sleep
  states and EC/battery management remain for real hardware [spec: ACPI 6.6
  Tables 5.9 and 4.8.3.1; local: QEMU logs `reset space=1 reg=0xcf9 val=0x0f`,
  `acpi: S5 power-off requested`].

---

## 3. Kernel architecture

### Options on the table

- **Monolithic OS kernel** (Linux, BSD, Haiku): all services in one privileged
  kernel, drivers and filesystems linked in; best compatibility and mature
  drivers, but millions of lines and a "everything plus sandboxing" culture.
- **Microkernel** (seL4, L4, QNX, Redox, HelenOS): minimal kernel, services in
  separate protection domains, IPC-based; strong fault isolation and
  security, but IPC and context-switch overhead and much more machinery
  (scheduler, threads, user mode) even for a first desktop.
- **Single address space (SAS)** (Theseus, L4Linux-like designs, some
  embedded RTOSes): all software in one address space, direct calls, no page
  table switches; very low call/IPC cost and simple sharing, but no fault
  isolation and no memory protection between modules.
- **Unikernel** (Unikraft, MirageOS, IncludeOS, OSv): one application linked
  with a specialised library OS in a hypervisor; very small and fast boot, but
  requires a VM and is not a general desktop.
- **Exokernel / library OS** (Nemesis, early exokernel research): kernel only
  multiplexes hardware, OS services are libraries; minimal overhead, hard
  resource sharing and compatibility.

### Evidence from the field

- **Theseus (OSDI'20)** is the closest SAS precedent. Its LMBench figures
  reported in the paper: Linux null syscall 0.28 us vs Theseus 0.02 us;
  context switch 0.61 us vs 0.34 us; IPC 3.65 us vs 1.03-1.06 us; one-byte
  round-trip fast path 687 cycles on Theseus vs seL4 one-way 401 cycles
  [paper: Theseus OSDI'20]. It shows direct cross-cell calls remove the
  syscall/IPC wall, while its cell/state-transfer machinery is far larger
  than Vela needs.
- **seL4**: formal verification of a microkernel; performance page reports
  Skylake call IPC around 743 cycles and reply around 597 cycles [upstream:
  seL4 performance]; whitepaper argues for small trusted computing base and
  hardware isolation [upstream: seL4 whitepaper]. Powerful, but a wholly
  different, isolation-first point in the design space.
- **Redox EEVDF experiments**: with 16 CPU-bound processes on 4 cores, DWRR
  showed 389-617% scheduling variance; EEVDF cut that to 1.09-1.37%, and on
  16 processes / 1 core from 1940.52% to 2.48%. Redox also reported 82% fewer
  context switches and 2.6x throughput in its tests [third-party: Redox EEVDF
  blog]. These are Redox's own results, not reproduced here, but the design
  lesson is clear: fairness needs a modern EEVDF-style algorithm, not naive
  round-robin.
- **Unikraft (EuroSys'21)**: reports ~1 MB images and 1.7-2.7x performance over
  Linux guests for several workloads, with VMM boot around 1 ms; a hello-world
  unikernel measured 200 KB on KVM and 40 KB on Xen [third-party: Unikraft
  performance page and EuroSys'21 paper]. This validates tiny specialised
  images, but Unikraft needs a hypervisor and runs one application; the brief
  forbids VMs and wants a desktop.

### Decision: SAS modular kernel

All Vela modules (`mem`, `cpu`, `dev`, `fs`, `gfx`, `shell`, `ui`) are linked
into one kernel ELF at one physical address, call each other directly, and run
at CPL0 with the same page tables. No scheduler, process or user mode exists
in 0.1; the UI event loop is the one execution context and interrupts are only
the timer, keyboard and mouse.

Chosen because:

- Direct calls match the brief and give the lowest possible control transfer
  cost without building IPC, page-table switching or a scheduler first.
- A desktop needs tight coupling between compositor, shell and input; sharing
  a heap and canvases without serialisation is simple and fast.
- One CPU with `hlt` and a 1 kHz timer (LAPIC timer with PIT fallback) is
  enough to feel responsive and to ship a verified first-light system quickly.
  Upstream `rt` allocator gives a usable heap on day one.

Accepted costs:

- **No fault isolation**: a bad pointer in the UI, filesystem or future driver
  takes down the whole machine. There is no recovery except reboot.
- **No multi-user security**: any code runs with full privilege. Capabilities
  are accounting contracts only (section 11).
- **Single core only**: all memory and device state is unsynchronised apart
  from the short IRQ cli/sti window; SMP will require locking, per-CPU state
  and TSS, per-CPU IST stacks and AP startup. One TSS/IST stack set exists
  today for the boot CPU and is used by #DF, NMI and #MC.
- **Address space**: the first 4 GiB are identity-mapped and a 64 GiB NX
  direct map lives at `0xFFFF800000000000`; physical memory and framebuffers
  above 64 GiB are not managed. Section 4 describes the layout.

### Scheduling plan (not implemented)

When native threads or background services arrive, the plan is an
EEVDF-inspired fair scheduler [plan], adapted from the Redox/Linux experience:
eligibility based on lag, virtual deadlines for latency-sensitive tasks,
separate timer interrupt from reschedule IPI, and explicit per-CPU run queues
when SMP is added. Until then, latency-sensitive work (audio pump, input)
would run as IRQ/event handlers or top-priority cooperative tasks in the SAS
model. A full POSIX process model is not planned; if untrusted third-party
code must run, the no-isolation constraint would have to be revisited.

---

## 4. Memory management and allocators

### Paging and caching

- **Own 4-level map: low identity + high direct map**: `pml4[0]` maps the
  first 4 GiB with 4 x 512 2 MiB pages (identity); `pml4[256]` maps physical
  `0..64 GiB` at `0xFFFF800000000000` with 64 x 512 2 MiB pages, NX when
  available; kernel linked at `0x04000000`; CR3 points into the kernel image
  [local: `kernel/mem/pagetables.s` and `mem.ha`, OVMF log `paging: own
  4-level map, low 4 GiB + 64 GiB direct map`, `cr3=0x0000000004432000
  pat=1 nx=1 fb-wc-pages=4 mmio-uc-pages=4` at 1920x1080 (3 at 1600x900)].
  RAM and framebuffers below 4 GiB stay physical == virtual; above 4 GiB code
  uses `mem::phys_to_virt()`. The fixed layout still prevents a higher-half
  kernel and KASLR, and physical memory above 64 GiB is not managed.
- **PAT and UC MMIO**: Intel SDM volume 3A documents PAT MSR `0x277`, POR
  reset value `0x0007040600070406`, and the 2 MiB PDE index formula
  `4*PAT + 2*PCD + PWT` [spec: Intel SDM vol. 3A; overview: OSDev PAT]. We
  program `0x0007040100070106` so entry 4 is WC (`0x01`) and entry 0 remains
  WB (`0x06`), then set PAT (bit 12) on framebuffer PDEs in both maps.
  PCD+PWT with PAT clear selects entry 3 (UC) for UEFI MMIO descriptors and
  the core IOAPIC/HPET/LAPIC pages (the IOAPIC and HPET share one 2 MiB page).
  CPUID leaf 1 bit 16 checks PAT. Framebuffer WC setup still needs no MTRR
  reprogramming.
- **NX**: CPUID extended leaf `0x80000001` EDX bit 20; EFER.NXE bit 11 is
  enabled before CR3 load. The high direct map gets XD on every PDE, low-map
  framebuffer and UC MMIO PDEs get XD, while the 4 GiB identity RAM map stays
  executable, so kernel text, data, heap and stack remain executable in the
  coarse 2 MiB map. CR0.WP is enabled, so supervisor writes respect read-only
  pages, but we do not yet mark any kernel pages read-only.
- **Lessons learned locally**: CPUID clobbers RAX/RBX/RCX/RDX, and the first
  wrapper saved the output pointer in RBX across `cpuid`, corrupting the
  store; fixing it to preserve the pointer in R8 produced valid PAT/NX
  detection. GDT descriptors were also corrected to standard flat 64-bit
  values (`0x00af9a000000ffff` code, `0x00cf92000000ffff` data).

### Physical frame allocator

A 4 MiB bitmap with two bits per 4 KiB page covers 16,777,216 pages = 64 GiB.
Pages start PINNED (`0x55`); usable UEFI regions below 64 GiB become FREE
except the first 1 MiB (legacy area kept reserved deliberately) and the kernel
image. Only ALLOC pages can be freed; a pinned, reserved, out-of-range or
already-free page is rejected and counted. A moving hint allocates from the
whole window, `page_alloc_high()` only above 4 GiB, and addresses above 4 GiB
come back through the direct map. The boot self-test checks a low frame, a
double free, freeing page 0, and a high frame when RAM above 4 GiB exists
[local: 6 GiB run `selftest high frame 0x0100000000 OK`]; `memtest` exercises
16 low pages plus the bad-free checks and a high page [local: passes]. This is
deliberately simple and fast enough for bring-up. There is no buddy merging,
no zones, no NUMA, no copy-on-write, no swap and no demand paging.

### Kernel heap and allocator research

The kernel's heap is a 24 MiB BSS arena zeroed by the loader, carved into
4 KiB-aligned chunks by `kernel/rt/alloc.ha` and managed by the upstream Hare
allocator (`rt.malloc`/`free`, size-class heaps). It is not backed by physical
frames and never returns memory to the OS; the monitor shows used/total. The
1920x1080 backbuffer (8.29 MB) and wallpaper (8.29 MB) consume about 15.8 MiB
(16.6 MB), and normal desktop runtime reports 16,208 KiB used of the 24 MiB
arena (5.76 MB each and about 13 MiB used at 1600x900) [local].

Allocator designs considered for the future frame-backed heap:

- **rpmalloc**: per-thread caches, span-based small/large classes, upstream
  publishes benchmark tables where it leads a 29-benchmark suite on geometric
  mean [third-party: rpmalloc repository; not re-run here].
- **mimalloc**: free-list sharding, segment-based, designed for low metadata
  overhead and release-on-idle [third-party: mimalloc repository; not re-run].
- **jemalloc / tcmalloc / snmalloc**: strong multi-threaded allocators, larger
  code/configuration, tuned for user-space workloads.
- **Slab/buddy hybrid**: classic kernel choice; low fragmentation for fixed
  objects and page-granular bulk allocations, but more code than the current
  bitmap plus Hare heap.

Decision for 0.1: keep the upstream Hare allocator to avoid writing a kernel
allocator prematurely. Once memory becomes reclaimable (frames backing the
heap), implement a small slab cache for kernel objects plus a page-granular
arena; revisit mimalloc-style sharding only when SMP exists [plan].

### What must change for real hardware

1. RAM above 4 GiB, high framebuffers and MMIO are now mapped and the bitmap
   covers 64 GiB, tested in QEMU up to 6 GiB; remaining work is real-firmware
   validation, memory above 64 GiB, and frame-backed allocations for drivers.
2. 4 KiB page splitting for W^X (text RX, rodata R, data/heap/stack RW+NX),
   guard pages and stack overflow detection.
3. Cache/fence correctness: present currently uses normal stores; WC write
   draining and ordering relative to interrupts and scanout need careful
   `sfence`/`mfence` or UC-only paths, and must be tested on real GPUs.
4. Memory pressure behaviour: heap exhaustion currently aborts; there is no
   reclaim, OOM policy or swap.

---

## 4.5 Platform bring-up: CPU tables, interrupts, timers, serial and RTC

These implemented kernel parts also needed source-backed choices, not only the
larger subsystems above.

- **GDT, TSS and IDT**: flat 64-bit code/data descriptors
  (`0x00af9a000000ffff` / `0x00cf92000000ffff`) follow OSDev's GDT tutorial and
  Linux's 64-bit boot `head_64.S`; the GDT now has five slots with a 64-bit
  available TSS descriptor at selector `0x18` [upstream: OSDev GDT tutorial,
  Linux head_64.S]. The 104-byte TSS sets IST1 (vector 8, #DF), IST2 (vector
  2, NMI) and IST3 (vector 18, #MC) to three 8 KiB stacks in
  `kernel/cpu/tss.s`; `ltr(0x18)` loads TR, and QEMU's `cpu` command reads
  `TR=0x0018`. The IDT has 256 interrupt gates (selector `0x08`, flags `0x8e`)
  with per-vector stubs for 0-48 and a default stub for 49-255 [upstream:
  OSDev IDT]. This closes the earlier triple-fault gap on a bad stack. Limits:
  no ring transition, SYSCALL path, per-CPU GDT/TSS or SMP. The panic report
  names exceptions, dumps registers/CR2/CR3 with #PF decode into COM1 and a
  96-line ring, paints a full-screen panic page when graphics is ready, and
  halts; there is no unwinder or recovery. `fault` (`ud2`, `#PF`, `#DE`) tests
  it; the #UD and #PF paths were run in QEMU.
- **ACPI tables and power**: the kernel parses the RSDP from the loader hint or
  an EBDA/`0xe0000` scan, then RSDT/XSDT, FADT, MADT and HPET with length and
  checksum validation [spec: ACPI 6.6 sections 5.2.5-5.2.12; upstream: OSDev
  ACPI]. The FADT offsets were re-checked against ACPI 6.6 Table 5.9 and
  Linux `actbl.h`: PM1a/PM1b control at 64/68, century at 108, flags at 112
  (bit 10 = RESET_REG_SUP), reset GAS at 116, reset value at 128 and the
  extended X_PM1a/X_PM1b control GAS blocks at 172/184. The extended blocks
  are preferred when their address is non-zero and the space is System Memory
  or System I/O. An
  earlier build read flags at 96 and the reset fields at 100/104/112 (missing
  the ACPI 1.0 C2/C3/flush/century fields); that produced a bogus reset
  register until the offsets were fixed. QEMU shutdown (PM1a at 64) had
  already worked.   `reset()` handles System I/O (space 1) and System Memory
  (space 0) and logs only after a supported write; PCI config-space reset
  (space 2) is not implemented.
  `shutdown()` writes S5 SLP_TYP 0 (`0x2000`) to PM1a/PM1b, preferring the
  extended X_PM1a_CNT_BLK/X_PM1b_CNT_BLK GAS blocks when present and usable
  (System Memory or System I/O) and otherwise using the legacy 32-bit port
  fields. This is the QEMU/Bochs encoding; DSDT `\_S5` parsing, power button,
  sleep states, lid and EC are still missing. Both commands were verified in
  QEMU: `shutdown` exited QEMU,
  `reboot` hit the FADT reset register (`reset space=1
  reg=0x0000000000000cf9 val=0x0f`) and exited under `-no-reboot`.
- **LAPIC and IOAPIC**: with a MADT present, the kernel enables the xAPIC via
  SVR (`0x1ff`: enable bit 8, spurious vector 0xFF), masks every LVT,
  calibrates the LAPIC timer against PIT channel 2 for 50 ms (divisor 59659,
  LAPIC divide-by-16), and runs a periodic 1 kHz timer on vector 48 [spec:
  Intel SDM vol. 3A local APIC; upstream: OSDev APIC].
  With an IOAPIC it masks every redirection entry, routes ISA IRQ1 to vector
  33 and IRQ12 to vector 44 using the MADT interrupt source overrides
  (active-low/level flags, and the redirection index relative to the IOAPIC's
  MADT GSI base), and leaves the 8259 masked [spec: ACPI 6.6 MADT; upstream:
  OSDev IOAPIC]. Only the first IOAPIC, no MSI/MSI-X, no x2APIC, no
  TSC-deadline timer and no SMP are supported. Fallbacks: if the IOAPIC is
  absent or fails, LINT0 is set to ExtINT and the 8259 supplies IRQ1/IRQ12; if
  the LAPIC is absent or calibration fails, the kernel disables it (SVR `0`,
  APIC_BASE enable clear) and uses the 8259 + PIT. The fallback path was
  tested by temporarily skipping
  `acpi::init`: `cpu` showed `timer: PIT 1000 Hz` and `irqs: 8259 PIC`, and
  keyboard and mouse still worked. QEMU OVMF shows 1 CPU, one IOAPIC and an
  HPET with 3 timers.
- **HPET**: parsed and logged (base, period 10000000 fs = 100 MHz, timer count
  3); it is not used for timekeeping yet. Planned: use HPET or invariant TSC
  for higher-resolution scheduling/audio timing [spec: ACPI 6.6 HPET table].
- **8259 PIC (fallback)**: remapped to vectors 32-47, all IRQs masked at init;
  `dev::init` unmasks only lines not owned by the IOAPIC/LAPIC. EOI goes to
  the slave for IRQs 8-15 and to the master; spurious IRQ7/15 are skipped
  without EOI [upstream: OSDev 8259 PIC]. Limits: no MSI, IRQ sharing or
  routing beyond the fallback.
- **PIT**: channel 0 runs in mode 3 with control word `0x36` and divisor 1193
  from the 1,193,182 Hz input, giving 1000.15 Hz; it is the fallback timer and
  the LAPIC calibration reference [upstream: OSDev Programmable Interval Timer;
  local: serial log `PIT 1000 Hz` in fallback]. A 1 kHz tick is enough for the
  250 ms UI redraw and cursor blink; it is too coarse for low-latency audio.
  `bench` uses raw `rdtsc`; the `cpu` command reports invariant TSC (CPUID
  `0x80000007` EDX bit 8) but timing does not depend on it.
- **COM1 serial (0x3F8) and kernel log ring**: a polled 16550-style UART
  (divisor 1, 8N1, FIFO enabled) used for loader/kernel diagnostics and
  `[vela] PANIC ...` output; writes wait for THR-empty with a bounded spin.
  `klog::line` also stores each line in a 96-line ring (96 bytes per line, max
  95 characters), so `dmesg` shows the last 12 lines and the panic screen shows
  the last 8. There is no receive path, interrupt or flow control [upstream:
  OSDev Serial Ports]. The QEMU/OVMF serial log also carries firmware `BdsDxe`
  lines, which captured the unsigned Secure Boot rejection.
- **CMOS RTC**: ports `0x70`/`0x71`; waits for the update-in-progress bit in
  register A, takes a stable snapshot (re-reading seconds until unchanged and
  checking status B bit 7), and decodes BCD vs binary and 12-hour BCD/binary
  hours with the PM bit [upstream: OSDev CMOS, RTC]. The century byte uses the
  FADT century index (0x32 on QEMU) with fallback 0x32; the shell prints UTC
  and the top bar shows the time [local]. Gaps: no timezone/DST/leap-second
  policy, NTP or drift compensation; QEMU's RTC is the only clock source
  verified so far.
- **Capability lineage**: capability systems such as KeyKOS/EROS and seL4 use
  unforgeable kernel-managed references to objects, with seL4's manual as a
  reference for rights and derive operations [upstream: seL4 docs]. Vela's
  handles are integer indexes into a global registry with a rights mask and
  counters, checked only where a service entry point calls `caps::check`. They
  are an accounting/API contract, not unforgeable capabilities; enforcement
  needs a protection boundary this single-address-space ring-0 design
  deliberately does not have.

## 5. Input devices

### Current choice: PS/2 keyboard and mouse

PS/2 was chosen for first-light because the 8042 controller is simple, present
in QEMU and most x86 laptops/desktops in legacy mode, and needs only IRQ1/IRQ12
and port I/O. Primary references: OSDev PS/2 mouse and mouse input pages, and
QEMU's `hw/input/pckbd.c` and `ps2.c` for exact controller behaviour
[upstream: QEMU source; OSDev PS/2 docs].

Bring-up lessons recorded in detail:

- The controller configuration byte must have bit 0 (IRQ1) and bit 1 (IRQ12)
  set, bit 6 (translation) set, bits 4/5 (clocks) clear. The original code sent
  keyboard `0xF4` and then read the config byte without consuming the `0xFA`
  ACK, so it read `0xFA` and wrote it back, accidentally disabling IRQ1. The fix
  discusses draining ACKs explicitly and retrying mouse init.
- IRQ handlers drain all pending bytes and route by status bit 5 (AUX), so
  shared/spurious lines cannot strand a byte. Packets resynchronise on the
  first byte bit 3 and drop overflow packets.
- Keyboard uses scan code set 1 with controller translation; shift/caps tracked;
  US layout only. Mouse uses 3-byte packets, 2x screen scaling (kept for
  both 1600x900 and 1920x1080), left button events only in the UI. No wheel,
  no 4/5 buttons, no key repeat control, no LEDs, no layout switching.

### Alternatives evaluated

- **USB HID via xHCI**: necessary for modern keyboards/mice/touchpads and the
  biggest real-hardware input gap. Requires PCI enumeration, xHCI command and
  event rings, transfer rings, port reset, address device, configuration
  descriptors, HID report descriptor parsing, interrupt IN transfers and hotplug.
  Not implemented. [plan]
- **libinput**: Linux input stack abstraction; depends on evdev/udev and is
  large relative to Vela's whole kernel; rejected for native design.
- **PS/2 touchpad (Synaptics/ALPS)**: proprietary-ish protocols, legacy only;
  skip in favour of USB/I2C HID later.
- **I2C HID** (modern laptop touchpads): needs ACPI enumeration and an I2C
  controller driver; planned after USB HID.

For the desktop to be usable on real laptops, xHCI + HID boot protocol support
is a top-priority next step.

---

## 6. Display, compositor and fonts

### Display path

Firmware GOP gives a linear framebuffer and an optional Blt. Vela uses the
linear 32-bit BGRX/RGBX framebuffer directly (1920x1080, stride 1920 in the
current OVMF run; 1600x900, stride 1600 also checked) and ignores Blt. That is
simple and firmware-portable but has no vblank, page flip, modeset or
acceleration, and depends on the bootloader's chosen mode persisting
after `ExitBootServices` (true on OVMF; some firmware may require a modeset
driver for real hardware). Native modeset drivers and a GPU command path are
long-term work.

### Compositor/library research

- **wlroots** (Wayland compositor library): about 60k lines and depends on
  libdrm, libinput, libudev, xkbcommon, pixman and libseat [upstream: wlroots
  repository]; the Arch `wlroots0.20` package lists 29 dependencies including
  libinput and libudev [third-party: Arch package metadata]. Built for
  Linux/evdev/DRM, not a native Hare stack; only its compositor concepts
  (surfaces, buffers, damage, commit model from the Wayland book) transfer
  [upstream: Wayland book].
- **Blend2D**: C++ 2D CPU rasteriser with JIT and multithreading. Its published
  Tiger benchmark on an M1 Max (500 frames) lists Blaze 0.6 ms, Blend2D 0.8 ms,
  Skia 5.9 ms and CoreGraphics 11 ms [third-party: Blend2D performance pages
  and "Parallel rasterization on CPU"]. That is maintainer-published evidence
  for CPU rasterisation being viable, not an independent benchmark, and
  Blend2D brings C++/AsmJit dependencies. It is a strong reference design for
  a future high-quality rasteriser.
- **tiny-skia**: about 14 KLOC and ~200 KiB, Rust, CPU-only; upstream notes it
  is 20-100% slower than Skia on x86-64 and has no text rendering [upstream:
  tiny-skia repository]. It demonstrates that a compact CPU rasteriser is
  feasible, but requires Rust and a separate text stack.
- **Skia / Cairo**: large C++ codebases with heavy font/GPU dependencies and
  Linux/graphics-stack assumptions; rejected for a first-light native system.
- **Direct software compositor (chosen)**: wallpaper cached as native-format
  pixels; per-window rounded rectangles, shadows and text drawn into a
  backbuffer; full recomposition on keyboard/mouse-button/timer changes;
  cursor-only updates use two small damage rectangles. Presentation is
  `memcpy` per row. At 1920x1080 this is 8.29 MB wallpaper copy + drawing per
  full frame (5.76 MB at 1600x900); idle refresh is 250 ms (4 frames/s),
  typing/dragging recomposes on each input batch [local: QEMU screenshots,
  monitor FPS]. This is
  intentionally simple and works, but full-frame recomposition will not scale
  to 4K or high-refresh displays without region tracking and partial redraws.
- **Fonts**: current text is public-domain `font8x8` (95 ASCII glyphs, 8x8),
  drawn at 1x/2x. No kerning, shaping, hinting, anti-aliasing, Unicode or
  scalable fonts. Planned: TrueType/OpenType glyph rasteriser with anti-aliasing
  and subpixel positioning, HarfBuzz-class shaping (or own subset for Latin
  first), and a licensing-clean font bundle. Text shaping and bidi are a major
  effort and a reason many hobby OSes never feel finished.

Planned rendering upgrades [plan]: dirty-rectangle compositor with region
merging and per-window damage; cached window surfaces so dragging does not
re-rasterise contents; SIMD copies; optional Blend2D-style analytical
anti-aliased rasteriser; cursor planes. GPU acceleration via native drivers is
a separate multi-year track.

---

## 7. Audio

Audio is **not implemented**. It is included here because it is a common place
where hobby systems "cheap out" (no audio at all, or a 200 ms buffer).

### Latency research

- At 48 kHz, 128 frames is 2.67 ms per period; double-buffered playback gives
  5.33 ms of buffering, and a theoretical minimum round trip of about 8 ms
  [upstream: Arch Linux professional audio wiki; Microsoft low-latency HDA
  documentation states 128 samples = 2.66 ms]. Real HDA round trips reported
  in JACK latency tests are roughly 3.3-6 ms, USB around 6.5-10+ ms depending on
  device and period size [third-party: JACK latency results].
- Small periods increase interrupt load and underruns; large periods feel
  laggy for instruments and games. PipeWire's latency documentation explains
  the buffer/quantum trade-off [upstream: PipeWire latency docs].

### Planned design [plan]

- Native Intel HDA driver (controller, codec discovery, widget graph, stream
  DMA with position registers) plus a minimal mixer; no Linux ALSA ABI.
- Single native audio server with lock-free SPSC rings per stream, fixed
  32-bit float or 24-bit mixing, per-stream volume/pan, and period timer driven
  from a high-resolution timer (not the 1 kHz PIT eventually; 1 kHz gives 1 ms
  jitter, too coarse for 2.67 ms periods).
- Target: 128 frames at 48 kHz, double/triple buffered, low-latency path for
  one stream; no daemon-per-user or plugin graph in the first version.
- Rejected: PipeWire/PulseAudio/ALSA-lib as Linux daemons and dependencies
  (large, Linux-specific); raw application access to HDA (no mixing/volume
  control). USB Audio Class is a later driver once xHCI exists.

---

## 8. Storage and filesystems

The current "ramfs" is five string literals compiled into the kernel, exposed
read-only through `fs::get`; there is no block layer. That is adequate for a
first-light demo and nothing more.

| Candidate | Strengths | Costs / reasons rejected for Vela's root |
|---|---|---|
| **littlefs** | Very small, power-loss resilient, wear levelling, good on flash; clean C code [upstream: littlefs] | Designed for NOR/NAND microcontrollers, not a general desktop FS; no permissions, limited scale/features |
| **FAT32** | Universally understood, simple; we already use FAT16 for the 16 MiB ESP via `mkfs.vfat` | No journaling, permissions or checksums; 4 GiB file limit; long-filename complexity; not trustworthy as the OS root |
| **ext4** | Mature, journaled, good tooling, well understood | Large implementation surface (extents, journal, checksums, htree, quotas...) and Linux heritage; much work before it is safe |
| **Btrfs** | COW, checksums, snapshots, subvolumes | Complex; upstream documentation warns RAID56 is not production-ready [upstream: Btrfs docs]; Linux-oriented ioctls and scale |
| **bcachefs** | Modern COW/checksummed design | Removed from Linux 6.18 mainline after maintenance/process conflicts [third-party: LWN, Phoronix]; external DKMS and governance risk; rejected |
| **ZFS** | Enterprise checksums, snapshots, RAID | CDDL license, enormous ARC/ZIO/SPA code, memory-hungry defaults, not a fit for a small OS |
| **F2FS** | Flash-friendly, Linux | Complex and Linux/block-layer centric |

### Planned storage architecture [plan]

- Block drivers: AHCI and NVMe (PCIe) first; virtio-blk for testing.
- **Read-only verified root image**: deterministic build output with a Merkle
  hash tree; root hash embedded in the signed loader/kernel blob (or sealed to
  TPM later), dm-verity-style verification on read. Updates are whole-image
  A/B slot switches with anti-rollback counter.
- **Writable state**: small COW/log-structured volume with checksums and
  atomic rename; settings, caches and user data only. Keeping system files
  read-only shrinks the trusted computing base.
- Host-side image builder tools (Hare or host language) so we do not depend on
  Linux mkfs at runtime. FAT read/write may be added for exchange media, not
  as root.

No block, AHCI, NVMe, partition or filesystem driver code exists yet.

---

## 9. Networking

Networking is **not implemented**. Research focused on stack size and model:

- **lwIP**: mature C stack, target footprint around 40 KiB of code and tens of
  KiB of RAM depending on features [upstream: lwIP site]. Strengths: complete
  TCP/IP with many options, huge deployment record. Costs: C, callback/raw API
  design from an earlier era, porting layer and configuration, not designed
  around a single-threaded lock-free event loop.
- **smoltcp**: Rust, no heap, event-driven, designed for embedded/bare-metal;
  upstream reports loopback throughput around 15.4 Gbps and multi-Gbps over
  TAP in its benchmark setup [third-party: smoltcp repository]. Costs: Rust
  (wrong toolchain for Vela), incomplete features in some areas (the README
  lists unsupported items such as SACK, 802.1Q, jumbo frames and timestamps),
  and TCP congestion control choices are limited.
- **Linux/BSD stack**: rejected as huge, POSIX-socket centric and dependent on
  kernel infrastructure we do not have.
- **Niche**: uIP/Contiki, picoTCP, CycloneTCP, Mongoose/WebServer libraries;
  either tiny-but-dated, commercial, or HTTP-centric, not a cleaner path than
  a small native stack.

Decision [plan]: build a small event-driven IPv4/IPv6 + ICMP + UDP + TCP + ARP
+ NDP + DHCP + DNS stack in Hare, modeled on smoltcp's no-allocation message
passing and tested against a host TAP device, after a NIC driver exists
(e1000 first for QEMU/older Intel, then virtio-net for VMs; real Wi-Fi and
modern 2.5G NICs are separate multi-year drivers). Fall back to porting lwIP if
schedule pressure demands completeness. Do not adopt BSD socket ABI; native
apps use capability-based endpoints/channels.

**TLS and certificate validation** are a separate large problem: rolling our own
crypto is unacceptable, so the realistic path is porting a small audited library
(e.g. BearSSL or a minimal TLS 1.3 implementation) or writing a formally
verified core; this needs its own research spike before any serious browser or
package-update story. No code exists.

---

## 10. Desktop ecosystem, browsers, mobile and hardware

### The browser question

A modern browser is the single hardest desktop requirement:

- Chromium, Gecko and WebKit are multi-million-line C++/Rust codebases built
  around POSIX/Linux/Darwin/Win32 abstractions, GPU APIs (Vulkan/D3D/Metal/GL),
  font shaping, media codecs and multi-process sandboxing. Porting one to a
  single-address-space OS with no Linux ABI would be a multi-year project and
  would also conflict with the "no sandbox/VM" constraint (Chromium's security
  model depends on process sandboxes).
- Servo (Rust browser engine) is more modular, but still large, GPU/WebRender
  heavy, Rust-based and far from a drop-in full browser [upstream: Servo].
- Building a new engine: an HTML/CSS subset renderer plus a small JavaScript
  engine (e.g. QuickJS) is plausible for simple content, but modern sites and
  video conferencing require huge compatibility surface and codec stacks. It
  would not be an honest "web browser" for most users without years of work.

Direction [plan]: native apps and toolkits first; treat web compatibility as a
research spike with three options: (a) own lightweight document/browser subset
targeting a defined, honest compatibility level; (b) embed a compact JS engine
for scripting in the OS shell/apps, not for full websites; (c) revisit the
no-sandbox/no-VM rule if a real browser ever becomes a priority. No browser
code exists today.

### Application model

- No Linux/POSIX API, no ELF compatibility layer, no Wine/Proton, no VM.
  Existing apps cannot run unmodified. This is consistent with the brief but
  means Vela must grow its own SDK, toolkit, package format and developer
  story. A future POSIX compatibility layer was rejected as a shortcut that
  would import Linux complexity and security assumptions.
- Native app model [plan]: compiled Hare programs linked against a stable
  capability-based system ABI; for untrusted apps, the current SAS model gives
  no isolation, so app stores/third-party binaries would require trusting the
  developer or revisiting hardware isolation. That is the biggest unresolved
  architectural tension in the project and is stated plainly.

### Mobile path

- CPU/architecture: QBE targets multiple back ends (x86-64, ARM64, RISC-V and
  others per QBE docs), and Hare has an active architecture story, but a Vela
  ARM64 UEFI port is unstarted and unverified. It needs AArch64 assembly
  startup, page tables, exception levels, GIC/timer, UART, cache maintenance,
  PAC/BTI decisions and a Hare codegen audit.
- Boot/firmware: few phones boot via UEFI; most use U-Boot/device tree with
  secure boot chains (Android Verified Boot). Supporting a phone likely means
  either a Linux-driver-derived boot chain or a custom ARM64 device/board port,
  plus touchscreen, display panel, power/thermal, modem and Wi-Fi firmware
  (usually proprietary blobs).
- Path: first an ARM64 UEFI build on QEMU `virt` and a small set of
  UEFI-capable ARM laptops/boards; only later evaluate phone-class hardware
  with a device-tree/U-Boot port. Mobile remains a long-term goal, not a near
  deliverable.

### First real-hardware target: this system

The first real-hardware target is the development machine itself: an HP
ProBook 450 15.6 inch G9 laptop with an Intel Core i3-1215U (2 P-cores + 4
E-cores), 16 GiB RAM, a 1920x1080 eDP panel, Intel UHD Graphics `[8086:46b3]`,
KIOXIA BG5 NVMe, Realtek RTL8852BE Wi-Fi, Realtek RTL8111/8168 Ethernet,
Intel HDA/SOF audio, a Synaptics I2C HID touchpad, TPM 2.0 and Secure Boot
enabled [local: read-only host inventory, 2026-12-22]. This makes the gaps
concrete: the panel matches the loader's 1920x1080 cap, but 1080p output has
only been verified in OVMF, not on the laptop panel; the touchpad is not
PS/2; the 16 GiB of RAM and high MMIO fit inside the kernel's 64 GiB direct
map and 2-bit frame bitmap, tested in QEMU only up to 6 GiB; the internal
keyboard is PS/2 and may work first; Secure Boot is on, so the lab-signed
loader will be rejected until keys are handled; COM1 is not available for
logs, though the graphical panic page now shows crashes on the panel; Wi-Fi
and GPU need firmware and large drivers. ACPI tables, FADT reset/S5, xAPIC
timer and one IOAPIC were implemented and tested in OVMF, but the laptop's
firmware tables, DSDT `\_S5` value, x2APIC and 8 threads/SMP are untested.
The full inventory, risks, non-destructive bring-up order and
reverse-engineering/legal notes are in
[`HARDWARE-TARGET.md`](HARDWARE-TARGET.md).

### Real-hardware gaps (ranked)

1. Input (xHCI + HID) and display portability (GOP modeset and real panel
   output); without these many laptops cannot even be controlled.
2. Real-firmware validation of ACPI/APIC/HPET, DSDT/AML for `\_S5` and EC,
   x2APIC and SMP bring-up for 6 cores/8 threads, high-resolution timers.
3. Storage (NVMe/AHCI), USB mass storage.
4. Audio (HDA), networking (Ethernet/Wi-Fi), GPU drivers.
5. Firmware blob licensing and TPM 2.0 support.

Other hobby/native systems studied for lessons: **SerenityOS** (C++, POSIX-like
with browser and compositor; demonstrates full-stack hobby OS feasibility but
is large and POSIX-shaped), **Redox** (Rust microkernel; strong scheduling
research, different architecture), **Haiku** (BeOS-inspired; mature but POSIX
and C++ heavy), **Genode** (component OS framework on microkernels; isolation
first), **KolibriOS/MenuetOS** (tiny x86 assembly GUI OSes; prove small size is
possible but legacy BIOS and assembly-bound), **Fuchsia** (Zircon microkernel +
component framework; large, sandbox/VM-centric), **TempleOS** (single-address
ring-0 C OS with GUI; cautionary about maintainability and portability). None
is a template we could import without violating the brief.

---

## 11. Security architecture

- **Current mechanisms**: Hare language checks (bounds, null, unions),
  capability handles with per-module rights and call/deny counters in
  `kernel/caps`, `CR0.WP`, framebuffer NX, PAT WC, separate module namespaces
  and a read-only filesystem API. Boot integrity in the tested configuration
  comes from Secure Boot over the loader+kernel PE image.
- **What capabilities are not**: in one address space at CPL0 there is no
  hardware enforcement between caller and callee. Any module can call
  `caps::check` with any handle, or bypass it. Handles are integer indexes
  into a global registry, not unforgeable kernel object references. The
  accounting is useful for discipline, auditing and future design, but it is
  not a security boundary. This is stated in README, ARCHITECTURE and
  SECURE-BOOT to avoid overselling.
- **Threat model today**: protects against accidents (bugs caught by language
  checks, write-protect, NX on framebuffer) and against unsigned boot images
  when Secure Boot is enabled and keys are controlled. It does not protect
  against malicious native code, a compromised signed kernel, DMA attacks,
  firmware implants or physical access.
- **Optional hardware protections considered**: Intel CET shadow stacks and
  IBT (useful with control-flow attacks; no user mode today; IBT requires
  compiler support and ENDBR insertion), MPK (PKU) for cheap in-process domains
  (not a true boundary against CPL0 code), SMEP/SMAP (irrelevant without ring
  3), CHERI (strong capability hardware, not commodity x86-64), TPM 2.0 measured
  boot, memory encryption (SME/TDX/SEV are platform/VM features). None is
  implemented.
- **Planned security work** [plan]: signed update manifest with anti-rollback
  counter; TPM event log and PCR sealing; Merkle-verified read-only root;
  real-hardware key handling with HSM and Microsoft UEFI CA 2023 or own
  enrollment; KASLR (needs non-identity mapping); 4 KiB W^X and guard pages;
  fuzzing of filesystem/network parsers; formal models for the capability and
  update protocols. Third-party apps remain a trust problem until isolation is
  reconsidered.

---

## 12. Verification log (local)

All checks were run on the Linux host with QEMU 11.2.0, OVMF 4M firmware,
Hare 0.26.3/harec/QBE 1.3 staged in `.toolchain/root`, clang/lld-link,
xorriso, mtools, dosfstools, sbsign/sbverify and virt-fw-vars.

| Check | Result | Evidence |
|---|---|---|
| `make toolchain` | Pass | pinned qbe-1.3-1, harec-0.26.3-1, hare-0.26.3-1 packages fetched from archive.archlinux.org; all three SHA-256 digests match |
| `make image` | Pass | kernel.elf 317,488 bytes (2 LOAD segments, entry 0x04000000, 29,962,240-byte memory image); BOOTX64.EFI 324,096 bytes (3 sections, `.rdata` 0x4DB94 bytes); signed loader 325,568 bytes; 16,777,216-byte FAT16 ESP; `vela.iso` 17,154,048 bytes; a second `make image` is a no-op |
| ISO packaging | Pass | `xorriso -indev build/vela.iso -find` lists only `.`, `./boot.catalog` and `./esp.img`; `-report_el_torito plain` shows one UEFI El Torito image at `/esp.img` (LBA 34); `-report_system_area plain` is empty (no appended GPT partition); the ISO holds one 16 MiB ESP copy, not two; it is a CD-ROM El Torito image only, not a hybrid disk image (USB boot needs a separate ESP/stick path) |
| License update | Pass | `LICENSE` matches the SPDX OSL-3.0 text (SHA-256 `9329b26bc40104b49da35be76b7e972dada9f2561ca19d17aed4801bf5e1623c`); `tools/check-license.sh` passes; 33 project source/build files carry the OSL-3.0 copyright/license notice and SPDX identifier; 8 copied Hare runtime files keep MPL-2.0; `third_party/MPL-2.0.txt` and `NOTICE` are present; font8x8 stays public domain; an earlier licensing rebuild showed the OSL-3.0 ramfs text via `cat license` (screendump checked) |
| Normal OVMF boot | Pass on final single-ESP ISO | loader `display 1920x1080 stride=1920 format=1`, `embedded kernel loaded at 0x04000000 size=29962240 bytes`, `acpi rsdp=0x1fe6b014`; kernel `paging: own 4-level map, low 4 GiB + 64 GiB direct map`, `cr3=0x0000000004432000 pat=1 nx=1 fb-wc-pages=4 mmio-uc-pages=4`, `memory: usable=505 MiB free=476 MiB high-free=0 MiB`, `mem: selftest low frame OK, bad-free rejected`, ACPI `reset space=1 reg=0x0000000000000cf9 val=0x0f`, `cpu: LAPIC timer 1 kHz on vec 48; IOAPIC drives IRQ1/12`, `dev: PS/2 on IOAPIC IRQ1/12, CMOS clock ready`, `ui: wallpaper built, compositor ready`, `entering desktop event loop`; no panic; fresh 1920x1080 screendump in `docs/screenshot.png` |
| 1600x900 layout | Pass (cap test, earlier build) | same code with the loader cap temporarily set to 1600x1000: serial `[loader] display 1600x900 stride=1600 format=1`, `fb-wc-pages=3`; screendump confirms the side-by-side terminal, monitor, files, dock and top bar fit; the final `boot/loader.c` and ISO use the 1920x1080 cap |
| Framebuffer | Pass | real screendumps at 1920x1080 (normal and Secure Boot) show the amber-on-black desktop: blueprint grid and runes, top bar, terminal, monitor, files, dock and cursor |
| Desktop redesign / window manager | Pass (earlier desktop build) | headless mouse checks with monitor `mouse_move`/`mouse_button` and screendumps: dock hover tooltips (TERMINAL, MONITOR), control glyph hover, red-dot close and dock reopen of the monitor, amber-dot minimise and dock restore of the terminal and files windows, gold-dot maximise and double-click maximise/restore (including from a maximised title bar), monitor drag, terminal drag to the far right edge stopping at x=1780 (140 px visible), files resize from the corner grip, LICENSE row selection, and keyboard focus routing (a key pressed while Files was focused did not reach the terminal); typing `help` and `version` in the focused terminal produced expected output |
| Terminal and keyboard | Pass | earlier interactive runs confirmed Tab inserted two spaces (`echo  hi` -> `hi`), Esc cleared pending `echo nope` before `echo ok` -> `ok`, Shift produced `Echo`, Caps Lock produced uppercase, ten `echo a`..`echo j` commands followed by Up and Enter recalled and ran `echo j`, plus Backspace, `clear`, terminal close/reopen, `help`, `about`, `version`, `fetch`, `mem`, `uptime`, `date`, `ls`, `cat`, `caps`, `modules`, `echo`, `memtest`, `bench`. On the expansion build, IOAPIC IRQ1 delivered `help`, `cpu`, `acpi`, `dmesg`, `memtest`, `mem`; on the final build it delivered `memtest`, `mem`, `cpu` at 6 GiB and `fault`, `shutdown`, `reboot`; an earlier final-kernel run typed `mem` and `uptime` (`9 s (9210 ms at 1 kHz)`, screendump checked) |
| High memory (6 GiB) | Pass on final build | serial `usable=6137 MiB free=6108 MiB high-free=4096 MiB`, `mem: selftest high frame 0x0100000000 OK`, `acpi: lapic=0xfee00000 ioapic=0xfec00000 pm1a=0x0604`, reset line and HPET line; terminal screendump (viewed) `memtest`: `16 pages alloc/verify/free OK`, `bad-free rejected OK`, `high page 0x100000000 OK`; `mem`: 106 mmap entries, direct map 64 GiB, high free 4096 MiB; `cpu`: `irqs: IOAPIC`, `tss: TR=0x0018 IST stacks=3` |
| Fault tests | Pass | final ISO `fault` (`ud2`): serial `PANIC #UD invalid opcode vec=6 err=0x0000`, `rip=0x0000000004000133`, `cr2=0x0`, `cr3=0x4432000`, register groups; KERNEL PANIC screendump viewed (registers and last 8 log lines); `fault pf`: `PANIC #PF page fault vec=14 err=0x0002`, `cr2=0x700000000000`, `PANIC #PF not-present, write`; panic screenshot captured |
| Power | Pass on final ISO | `shutdown`: serial `acpi: S5 power-off requested`, QEMU exited; `reboot`: serial `shell: reboot requested`, `acpi: reset through FADT register`, QEMU exited under `-no-reboot` |
| PIC/PIT fallback | Pass (temporary build) | with `acpi::init` skipped: serial `cpu: APIC unavailable; using 8259 PIC and PIT`, `dev: PIC remapped, PIT 1000 Hz, CMOS clock`; keyboard typed `cpu`, mouse cursor moved, `cpu` showed `timer: PIT 1000 Hz` and `irqs: 8259 PIC`; source restored and the final image rebuilt |
| `memtest` | Pass | final 512 MiB run: `16 pages alloc/verify/free OK`, `bad-free rejected OK`, no RAM above 4 GiB; the final-build 6 GiB run adds `high page 0x100000000 OK` (screendump viewed) |
| `bench` | Pass (one run) | `memcpy 32 MiB in 48 ms`, `throughput: 666 MiB/s`, `3.56 cycles/byte` in QEMU (cached 2 MiB ping-pong) |
| Mouse/UI | Pass | included in the desktop redesign row above: cursor movement, hover states, dock open/restore/focus, close/minimise/maximise, double-click title, drag, resize, file-row selection and LICENSE preview; on the expansion build a mouse move through IOAPIC IRQ12 moved the cursor (pixel check) |
| Secure Boot, signed | Pass on final single-ESP ISO | lab PK/KEK/db enrolled in OVMF_VARS, OVMF secboot 4M code with SMM and secure pflash; serial on the final 17,154,048-byte ISO shows `display 1920x1080 stride=1920 format=1`, embedded kernel `size=29962240 bytes`, `acpi rsdp=0x1beef014`, loader handoff, `fb-wc-pages=4 mmio-uc-pages=2`, `ui: wallpaper built, compositor ready`, `entering desktop event loop`; no panic/abort; screendump checked |
| Secure Boot, unsigned | Rejected on final packaging | a separate ISO with the same El Torito `esp.img` but the unsigned loader: firmware logs `BdsDxe: failed to load Boot0002 ... Access Denied -- rejected probably by Secure Boot`, then `No bootable option or device was found`; no Vela serial output |

Not verified: real hardware of any kind (including the HP ProBook 450 G9); any
firmware other than OVMF; Secure Boot with OEM db or Microsoft 2023 CAs; RAM
above 6 GiB in QEMU or managed RAM above 64 GiB; a GOP RGBX (format 0)
display; resolutions/modes other than 1600x900 and 1920x1080 (and the
overlapping fallback layout below 1366x720); non-US keyboards; mouse
wheel/right button; key rollover/repeat timing; x2APIC, SMP, HPET timer mode,
multiple IOAPICs, MSI/MSI-X, or IRQs other than ISA 1/12 through the IOAPIC;
DSDT/AML parsing, real `\_S5` SLP_TYP values, PCI config-space reset, power
button, sleep, battery or EC; memory maps above 1024 entries on real
firmware; terminal mid-word wrapping; memory pressure, heap exhaustion or
4 KiB W^X/guard pages; sustained stability; VM accelerators or native
performance; TPM; audio/network/storage (not implemented).

---

## 13. Roadmap and exit criteria

Phases overlap; each has a testable exit criterion. These are plans, not
completed work.

**Phase 0 - First Light (current)**
Docs and research written; OVMF standard and lab Secure Boot boot verified;
signed/unsigned behaviour confirmed; architectural limits stated honestly.
Exit: this document set plus passing build and boot checks.

**Phase 1 - Credible own-hardware desktop**
- First target: the HP ProBook 450 G9 documented in
  [`HARDWARE-TARGET.md`](HARDWARE-TARGET.md). Start non-destructively from USB,
  with explicit user approval for any firmware or boot-order change.
- On-screen diagnostics (graphical panic page exists; a boot overlay does not),
  1024-entry UEFI map, 64 GiB memory/MMIO map, ACPI RSDP/FADT/MADT/HPET,
  LAPIC/IOAPIC timer and IRQ routing are done in OVMF; 1920x1080 layout needs
  laptop-panel verification, and DSDT/AML, x2APIC, SMP and HPET timer mode
  remain.
- xHCI + HID keyboard/mouse (and basic hub support), keymaps, key repeat, LEDs,
  mouse wheel; I2C HID touchpad path for the target.
- Dynamic layout and scaling from 1280x720 to 3840x2160; GOP format fallback via
  Blt or 24/32-bit handling; generic cursor scaling.
- Window snapping and workspaces, scrollback scrolling, scrollbars, clipboard,
  text selection, terminal tabs or splits; proper damage-region compositor
  with cached window surfaces.
- TrueType/OpenType rasteriser with anti-aliasing plus first shaping
  (Latin), settings app, basic file manager operations on a writable state FS.
- NVMe read-only test path; ACPI shutdown/reset is implemented and tested in
  OVMF but needs real-firmware verification (including the real `\_S5` value).
Exit: boots from USB and runs a 1-hour interactive session on the HP ProBook
450 G9 without changing the installed OS or firmware keys, then on a second
real x86-64 machine; working shutdown; no panic.

**Phase 2 - Core OS services**
- Frame-backed heap; real-firmware validation of >4 GiB physical memory and high
  MMIO beyond QEMU; 4 KiB W^X and guard pages.
- Native threads/tasks with EEVDF-inspired scheduler and basic IPC/capability
  endpoints; SMP bring-up on at least 2 cores with lock audit.
- AHCI/NVMe block driver, verified read-only root image (Merkle root in signed
  manifest), writable COW state volume, A/B updates with rollback counter.
Exit: SMP stress tests pass, read-only root tamper is detected and refused,
update/rollback tested in QEMU and one real machine.

**Phase 3 - Trust and updates**
- TPM 2.0 driver, event log, PCR policy sealing, measured boot manifest;
  signed updates verified before activation; key rotation and revocation plan.
- Real hardware Secure Boot path: own key enrollment instructions or signing
  via Microsoft UEFI CA 2023 / third-party CA; threat model published.
Exit: reproducible measured-boot quote on real TPM hardware and an external
security review of the boot/update chain (with SAS caveat documented).

**Phase 4 - Media, network and acceleration**
- HDA audio with low-latency 128-frame path; native audio server.
- NIC driver (e1000/virtio-net first, then a real Ethernet/Wi-Fi part), native
  IPv4/IPv6 TCP/UDP stack, TLS via ported audited library, DNS/DHCP; update
  client using it.
- GPU: modeset and 2D acceleration for at least one Intel/AMD generation; GPU
  drivers remain the largest hardware risk.
Exit: networked update and audio playback without underruns at target latency
on one real machine.

**Phase 5 - Applications and mobile path**
- Native SDK, toolkit docs, sample apps, package format, reproducible builds.
- Browser research spike with a concrete compatibility target and security
  model decision.
- ARM64 UEFI port on QEMU virt and one ARM64 laptop/board; touch and power
  management research; phone-class hardware deferred until these work.
Exit: third-party app built from SDK runs; ARM64 desktop boots in QEMU and on
one physical ARM64 device.

---

## 14. Sources

### Toolchain and language

- Hare freestanding builds: https://harelang.org/documentation/usage/freestanding.html
- Hare assembly sources: https://harelang.org/documentation/usage/assembly-sources.html
- Hare cross builds: https://harelang.org/documentation/usage/cross.html
- Hare language reference: https://harelang.org/documentation/language/
- Hare bootstrap guide: https://harelang.org/documentation/install/bootstrap.html
- QBE IL documentation: https://c9x.me/compile/doc/il.html
- Arch Linux Archive (pinned packages): https://archive.archlinux.org/
- Hare FAQ (performance, design): https://harelang.org/documentation/faq.html
- Hare 0.26.3 release notes: https://harelang.org/blog/2026-12-01-hare-0.26.3-released
- Hare runtime docs: https://docs.harelang.org/rt
- QBE compiler: https://c9x.me/compile/
- QBE 1.3 release: https://c9x.me/compile/release/qbe-1.3.html
- LWN coverage of QBE 1.3: https://lwn.net/Articles/1080519
- FOSDEM QBE slides: https://archive.fosdem.org/2022/schedule/event/lg_qbe/attachments/slides/4878/export/events/attachments/lg_qbe/slides/4878/qbe.pdf

### Kernel architecture and scheduling

- Theseus, OSDI'20: https://www.usenix.org/conference/osdi20/presentation/boos and https://www.usenix.org/system/files/osdi20-boos.pdf
- seL4 documentation/manual (capabilities): https://docs.sel4.systems/
- seL4 performance: https://sel4.org/performance.html
- seL4 whitepaper: https://www.sel4.systems/About/seL4-whitepaper.pdf
- Redox EEVDF scheduling results: https://www.redox-os.org/news/rsoc-eevdf/
- Unikraft performance: https://unikraft.org/docs/concepts/performance
- Unikraft, EuroSys'21: https://dl.acm.org/doi/10.1145/3447786.3456248

### Memory, x86 architecture and paging

- Intel SDM volume 3A (paging, PAT): https://cdrdv2-public.intel.com/929359/253668-093-sdm-vol-3a.pdf
- OSDev PAT: https://wiki.osdev.org/Pat
- OSDev x86 paging: https://wiki.osdev.org/X86_Paging
- OSDev memory map: https://wiki.osdev.org/Memory_Map
- OSDev GDT tutorial: https://wiki.osdev.org/GDT_Tutorial
- OSDev Interrupt Descriptor Table: https://wiki.osdev.org/Interrupt_Descriptor_Table
- OSDev 8259 PIC: https://wiki.osdev.org/8259_PIC
- OSDev Programmable Interval Timer: https://wiki.osdev.org/Programmable_Interval_Timer
- OSDev Serial Ports: https://wiki.osdev.org/Serial_Ports
- OSDev CMOS: https://wiki.osdev.org/CMOS
- OSDev RTC: https://wiki.osdev.org/RTC
- ACPI specification 6.6 (May 2025): https://uefi.org/specs/ACPI/6.6/ (PDF: https://uefi.org/sites/default/files/resources/ACPI_Spec_6.6.pdf)
- OSDev ACPI: https://wiki.osdev.org/ACPI
- OSDev FADT: https://wiki.osdev.org/FADT
- OSDev APIC: https://wiki.osdev.org/APIC
- OSDev IOAPIC: https://wiki.osdev.org/IOAPIC
- OSDev HPET: https://wiki.osdev.org/HPET
- Intel SDM landing page (current revision): https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html
- Linux x86-64 boot/head code (GDT reference): https://github.com/torvalds/linux/blob/master/arch/x86/boot/compressed/head_64.S
- rpmalloc: https://github.com/mjansson/rpmalloc
- mimalloc: https://github.com/microsoft/mimalloc

### Boot, firmware and Secure Boot

- UEFI specification 2.11 (December 2024): https://uefi.org/specs/UEFI/2.11/
- Microsoft PE format: https://learn.microsoft.com/en-us/windows/win32/debug/pe-format
- Microsoft Secure Boot certificate expiration: https://support.microsoft.com/en-us/servicing/os/secure-boot/2025/06/windows-secure-boot-certificate-expiration-and-ca-updates
- Microsoft KB5132953 bootloader updates: https://support.microsoft.com/en-us/servicing/os/secure-boot/2026/10/kb5132953-windows-production-ca-2011-expiration-bootloader-updates
- Unified Kernel Image specification: https://uapi-group.org/specifications/specs/unified_kernel_image
- systemd TPM2 PCR measurements: https://systemd.io/TPM2_PCR_MEASUREMENTS
- dm-verity: https://www.kernel.org/doc/html/latest/admin-guide/device-mapper/verity.html
- Android verified boot / dm-verity: https://source.android.com/docs/security/features/verifiedboot/dm-verity

### Input

- OSDev mouse input: https://wiki.osdev.org/Mouse_Input
- OSDev PS/2 mouse: https://wiki.osdev.org/PS/2_Mouse
- QEMU pckbd: https://github.com/qemu/qemu/blob/master/hw/input/pckbd.c
- QEMU PS/2: https://github.com/qemu/qemu/blob/master/hw/input/ps2.c

### Graphics, compositors and fonts

- wlroots: https://github.com/swaywm/wlroots
- wlroots Arch package metadata: https://archlinux.org/packages/extra/x86_64/wlroots0.20
- labwc issue on Mesa/LLVM dependency weights: https://github.com/labwc/labwc/issues/3449
- Wayland book high-level design: https://wayland-book.com/introduction/high-level-design.html
- Blend2D performance: https://blend2d.com/performance.html
- Parallel rasterization on CPU (Tiger benchmark): https://gasiulis.name/parallel-rasterization-on-cpu/
- tiny-skia: https://github.com/linebender/tiny-skia

### Audio

- Arch Linux professional audio notes: https://wiki.archlinux.org/title/Professional_audio
- JACK latency results: https://wiki.linuxaudio.org/wiki/jack_latency_results
- Microsoft low-latency HDA audio: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/low-latency-audio
- PipeWire latency documentation: https://docs.pipewire.org/page_latency.html

### Filesystems and networking

- littlefs: https://github.com/littlefs-project/littlefs
- Btrfs documentation (RAID56 warning): https://btrfs.readthedocs.io/en/latest/btrfs-man5.html
- bcachefs removal from Linux 6.18: https://lwn.net/Articles/1040120/ and https://www.phoronix.com/news/Bcachefs-Removed-Linux-6.18
- lwIP: https://lwip.nongnu.org/
- smoltcp: https://github.com/smoltcp-rs/smoltcp
- Servo: https://servo.org/

### Fonts

- `third_party/font8x8/font8x8_basic.h` and its README (Daniel Hepper, public
  domain) are in this repository.

### Licensing

- Open Software License 3.0 (OSI page): https://opensource.org/license/osl-3-0
- OSL-3.0 SPDX license text used for `LICENSE`:
  https://raw.githubusercontent.com/spdx/license-list-data/main/text/OSL-3.0.txt

---

## 15. Open questions

1. **Isolation vs the brief**: a single address space is fast and simple, but
   it cannot safely run untrusted third-party apps. Is Vela permanently a
   trusted-appliance OS, or will a later phase allow hardware-protected domains
   for untrusted code? This decision gates any app store or browser strategy.
2. **Browser scope**: native-only is honest but limits usefulness; a subset
   engine is possible but needs a defined compatibility target and security
   model.
3. **Real hardware display/input**: the HP ProBook 450 G9 target has a
   1920x1080 panel, a Synaptics I2C HID touchpad and Secure Boot enabled. How
   HP firmware exposes GOP, ACPI and the touchpad, and whether a native
   modeset is forced early, are the next facts to measure (see
   `HARDWARE-TARGET.md`).
4. **Toolchain evolution**: Hare is pre-1.0; pinning 0.26.3 protects the build,
   but upgrades and QBE backend quality for ARM64 need a policy.
5. **Verification**: how much of the SAS kernel will get tests, fuzzing or
   formal models, given no hardware isolation?
6. **Audio/network crypto**: choosing audited third-party crypto libraries
   without importing Linux runtime dependencies.
7. **Mobile route**: UEFI ARM64 laptops/boards first versus a phone-specific
   boot chain with device tree and proprietary firmware.
8. **Security key operations**: who owns the PK/KEK/db keys, HSM choice, and
   the transition off Microsoft's 2011 CAs and onto 2023 CAs or private
   enrollment.

---

Copyright (C) 2026 Vela OS contributors. Licensed under the Open Software License version 3.0 (OSL-3.0); SPDX-License-Identifier: OSL-3.0. This documentation is licensed under the same terms; see [`NOTICE`](../NOTICE).
