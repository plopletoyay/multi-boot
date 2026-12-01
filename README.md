# `multi-boot`

A safety-verified, one-shot CLI operating system and Linux kernel reboot switcher designed for UEFI systems.

Official repository:

https://github.com/plopletoyay/multi-boot

`multi-boot` discovers your installed operating systems and kernels across UEFI NVRAM, `systemd-boot`, GRUB2, rEFInd, Limine, Windows BCD hives, macOS (OpenCore/Clover/Apple), and Unix/BSD/ZFS installations, inspects their actual EFI binaries, PE/COFF headers, registry hives, and kernel headers to determine exact versions and flavors, verifies every partition, bootloader image, and `initramfs` file before touching firmware state, and configures a single-use (`BootNext` / `LoaderEntryOneShot` / `grub-reboot`) reboot target without altering your permanent `BootOrder`.

# `One-Shot UEFI & Multi-Bootloader OS / Kernel Switcher`

> **This project is not a bootloader replacement.**
>
> It is a pre-boot verification and one-shot boot orchestration layer that lets you reboot directly into Windows, macOS, Unix/BSD, or a specific Linux kernel flavor from your terminal with a single command.

---

# Table of Contents

- [Important Compatibility Notice & Warnings](#important-compatibility-notice--warnings)
- [What This Project Is (and Is Not)](#what-this-project-is-and-is-not)
- [Complete Capabilities & Feature Breakdown](#complete-capabilities--feature-breakdown)
  - [1. Core Switcher (`boot`)](#1-core-switcher-boot)
  - [2. Smart Installer & Security Provisioner (`install.sh`)](#2-smart-installer--security-provisioner-installsh)
- [Technical Architecture](#technical-architecture)
- [Deep-Dive Workflow: How It Works Internally](#deep-dive-workflow-how-it-works-internally)
  - [Phase 1 — Target Discovery & Deduplication](#phase-1--target-discovery--deduplication)
  - [Phase 2 — Binary Metadata & Version Extraction](#phase-2--binary-metadata--version-extraction)
  - [Phase 3 — Query Normalization & Exact-Match Resolution](#phase-3--query-normalization--exact-match-resolution)
  - [Phase 4 — Multi-Stage Pre-Flight Safety Verification](#phase-4--multi-stage-pre-flight-safety-verification)
  - [Phase 5 — One-Shot NVRAM Programming & Reboot Execution](#phase-5--one-shot-nvram-programming--reboot-execution)
- [Installation & Lifecycle Management](#installation--lifecycle-management)
- [Usage Guide & Real-World Examples](#usage-guide--real-world-examples)
- [Troubleshooting & Installer Rejection Guide](#troubleshooting--installer-rejection-guide)
- [Security Model & Privilege Boundaries](#security-model--privilege-boundaries)
- [Project Structure](#project-structure)
- [Design Philosophy](#design-philosophy)
- [License & Author](#license--author)

---

# Important Compatibility Notice & Warnings

## Primary Platform: Arch Linux with UEFI & Direct EFISTUB / Multi-Bootloader Setups

`multi-boot` is engineered, calibrated, and verified primarily for **Arch Linux UEFI systems** (originally built around Direct EFISTUB and now expanded in v3.0.0 to support Unified Kernel Images, `systemd-boot`, GRUB2, rEFInd, Limine, Windows BCD, macOS OpenCore/Clover, and Unix/BSD targets).

## Cross-Distro Status (Experimental / Untested)

`install.sh` includes package manager detection for Debian/Ubuntu (`apt-get`), Arch Linux (`pacman`), Fedora/RHEL (`dnf` / `rpm-ostree` / legacy `yum`), openSUSE (`zypper`), Void (`xbps-install`), Alpine (`apk`), Gentoo (`emerge`), Solus (`eopkg`), Clear Linux (`swupd`), NixOS (`nix-env`), and Slackware (`slackpkg`). `multi-boot` is designed to work across UEFI Linux distributions running Direct EFISTUB, UKIs, `systemd-boot`, GRUB2, rEFInd, or Limine.

> **Important Note on Other Distributions:**
>
> Cross-distribution support outside Arch Linux is **experimental and has NOT been comprehensively tested across all distro configurations**. While v3.0.0 removes the legacy Direct-EFISTUB-only installer rejection and adds GRUB2, `systemd-boot`, rEFInd, and Limine backends, non-Arch environments and immutable systems should still be tested carefully (starting with `boot -t` and `boot -n` dry-runs) at your own discretion.

## Critical Operational Warnings

Even though `multi-boot` enforces strict pre-flight checks before triggering a reboot, it directly interacts with **UEFI NVRAM variables**, **ESP BCD clones** (when splitting multi-Windows entries), and **system power state**:

- **UEFI Mode Required:** Legacy BIOS / CSM installations are completely unsupported. `/sys/firmware/efi` must be mounted and writable.
- **NVRAM Write Operations:** Setting a one-shot boot target writes to the UEFI `BootNext` variable via `efibootmgr` (and `LoaderEntryOneShot` via `bootctl` for `systemd-boot` entries, or `grub-reboot` for GRUB2 entries). Although `BootNext` is automatically cleared by compliant UEFI firmware on the next boot, buggy motherboard firmware implementations can occasionally behave unexpectedly.
- **Force Mode (`boot -f`) Destroys Unsaved Work:** Passing `-f` / `--force` sends `SIGTERM` followed shortly by `SIGKILL` to open user GUI/application processes (while protecting your terminal ancestry, active shells, Wayland/X11 compositors, and display managers) before executing `systemctl reboot` (with `loginctl reboot` / `reboot` fallbacks). Always save your work before using `-f`.
- **Direct ESP Block Reads:** When your EFI System Partition (ESP) is not mounted, `multi-boot` uses `mtools` (`mcopy`/`mdir`) through `/usr/local/libexec/multiboot-efi-read` to inspect EFI binaries and `initramfs` images directly on the FAT32 partition.

---

# What This Project Is (and Is Not)

`multi-boot` bridges the gap between Linux CLI workflows and firmware-level multi-boot selection:

| Role | Description |
| :--- | :--- |
| **`One-Shot Boot Orchestrator`** | Sets UEFI `BootNext` (plus `LoaderEntryOneShot` for `systemd-boot` or `grub-reboot` for GRUB2) for a single reboot without touching permanent `BootOrder`. |
| **`Pre-Reboot Safety Validator`** | Verifies NVRAM active flags, GPT/MBR `PARTUUID`, filesystem types, EFI images, and `initramfs` paths before rebooting. |
| **`Binary & Registry Inspector`** | Parses PE/COFF headers, Linux kernel `HdrS`/zImage/UKI `.linux` sections, Windows `BCD` + `SOFTWARE` registry hives (`regf`), and macOS `SystemVersion.plist`. |
| **`Ambiguity Guard`** | Uses strict exact-match precedence (with optional fuzzy lookup in scanner helpers) so `boot linux` never accidentally triggers `linux zen` or `linux tkg`. |
| **`Non-Destructive CLI Utility`** | Tracks all installed system files and user shell configuration snippets in manifests for clean removal and rollback. |

### What `multi-boot` Is NOT

- It is **not** a bootloader (it does not replace EFISTUB, `systemd-boot`, GRUB2, rEFInd, Limine, OpenCore, or Clover).
- It does **not** rewrite your permanent UEFI `BootOrder` (even when `boot -s` or automatic Windows BCD isolation creates an isolated `BootXXXX` entry, `BootOrder` is restored immediately). After booting into your chosen OS/kernel once, the next subsequent reboot returns to your default firmware boot priority.
- It does **not** modify partition tables, kernel images, `/loader/entries/*.conf`, or your primary Windows `BCD` hive (multi-Windows splitting clones and patches an isolated copy inside `iso-<8hex>/`).

---

# Complete Capabilities & Feature Breakdown

## 1. Core Switcher (`boot`)

### Target Cap & Deterministic Inventory (`MAX_TARGETS=64`, configurable `1..4096`)
- Scans and indexes up to **64 boot targets by default** across all detected operating systems and bootloaders (configurable from `1` to `4096` via `--max-targets <N>` or `BOOT_MAX_TARGETS`).
- Classifies firmware managers (`systemd-boot`, `GRUB`, `rEFInd`, `Limine`) and non-OS utilities (`UEFI Firmware Settings`, `UEFI Shell`, `Memtest86+`) cleanly while linking manager UEFI IDs to their discovered boot entries.

### Strict Exact-Match Query Engine
- Prevents substring collisions: running `boot linux` or `boot -t linux` will **never** silently guess between `linux zen` and `linux tkg`.
- When multiple entries share a query (such as `linux zen` and `linux tkg`), `boot` reports an explicit ambiguity error listing the matching candidates and their Boot IDs (`Boot0000`, `Boot0001`).
- Supports resolving targets by:
  - **UEFI Boot ID / Target ID:** `0000`, `Boot0000`, `0004`, `Boot0004`, `arch-linux.conf`, `{BCD-GUID}`, `0004:{BCD-GUID}`
  - **Table Index Number:** `1`, `2`, `3`, ...
  - **Exact OS/Kernel Name, Label, or Display Title:** `Windows 11 24H2 (26100.3476)`, `Arch Linux (linux-zen)`, `macOS Sequoia 15.3`
  - **Version / Flavor / Shorthand Aliases:** `win11`, `win10`, `windows`, `mac`, `macos`, `osx`, `bsd`, `unix`, `zen`, `tkg`, `lts`, `cachyos`
  - **Unique Partial Substring Match:** Resolves only when the substring uniquely matches a single target; otherwise aborts with an ambiguity error.

### Binary Windows Version, Registry Hive & Isolated BCD Support
- Parses the Windows **`BCD` registry hive (`regf`)** directly (`lib/binary_helper.py bcd-parse`) from mounted or unmounted ESPs to enumerate every Windows OS Loader `{GUID}`, `DefaultObject`, and `DisplayOrder`.
- Inspects Windows OS NTFS partitions (`System32/config/SOFTWARE` registry hive, `System32/ntoskrnl.exe`, and `System32/winload.efi`) via mounted filesystem, **`ntfscat`**, or temporary read-only mount (`ntfs3` / `ntfs-3g`), and falls back to `bootmgfw.efi` `ProductVersion` / `FileVersion` metadata (UTF-16LE and ASCII).
- Maps Windows NT versions, editions, and builds accurately (`DisplayVersion` such as `22H2`–`25H2` and `UBR`):
  - `10.0.22000+` $\rightarrow$ `windows 11` (and `windows server 2025` for Server builds `>= 26000`)
  - `10.0.<22000` $\rightarrow$ `windows 10` (and `windows server 2016/2019/2022` for Server builds)
  - `6.3.x` $\rightarrow$ `windows 8.1` (`server 2012 r2`)
  - `6.2.x` $\rightarrow$ `windows 8` (`server 2012`)
  - `6.1.x` $\rightarrow$ `windows 7` (`server 2008 r2`)
  - `6.0.x` $\rightarrow$ `windows vista` (`server 2008`)
  - `5.1.x` / `5.2.x` $\rightarrow$ `windows xp` (`server 2003`)
- **Multi-Windows BCD Splitting (`boot -s` / `--split-windows`):** When multiple Windows entries share one ESP `BCD` store, `boot -s` (or automatic isolation when booting a non-default BCD entry) clones `bootmgfw.efi` (+ `boot.stl`) into an isolated `iso-<8hex>/` folder, patches the cloned `BCD` default GUID cleanly, verifies the patched hive, and creates a dedicated UEFI entry without modifying `BootOrder` or the original `BCD`.
- **Zero-Guess Fallback:** If OS metadata cannot be read, falls back gracefully to `Windows` or the BCD description rather than guessing an incorrect edition.

### Binary Linux Kernel, UKI & Root OS Inspection
- Parses DOS `MZ` and `PE/COFF` section tables inside EFI executables, including Unified Kernel Images (UKI) with `.osrel`, `.cmdline`, `.uname`, `.linux`, and `.rsrc` sections.
- Supports extracting kernel releases from `.uname`, x86 `HdrS` (`0x53726448`) setup headers, gzip-compressed kernels, xz/lzma-compressed kernels, EFI `zimg` payloads, ARM64 kernels, `Linux version X.Y.Z` banners, and filename patterns (`7.3.4-273-tkg-bore`).
- Inspects root filesystems (`UUID=`, `PARTUUID=`, `LABEL=`, `PARTLABEL=`, `/dev/*`) including Btrfs `subvol=` parsing, LUKS encryption indicators (`cryptdevice=`, `rd.luks.uuid=`, `luks.uuid=`), fast `debugfs` `os-release` reads on `ext2/ext3/ext4`, and safe read-only temporary mounts (`nosuid,nodev,noexec`).
- Normalizes 35+ Linux distributions (`arch`, `cachyos`, `endeavouros`, `manjaro`, `garuda`, `artix`, `steamos`, `ubuntu`, `pop`, `linuxmint`, `elementary`, `zorin`, `kali`, `mx`, `parrot`, `proxmox`, `debian`, `fedora`, `nobara`, `bazzite`, `rocky`, `almalinux`, `centos`, `rhel`, `opensuse-*`, `nixos`, `gentoo`, `alpine`, `void`, `slackware`, `solus`, `clear-linux-os`, `chimera`, `guix`).

### Comprehensive Linux Kernel Flavor Classification
Automatically detects and classifies standard, distribution, and custom-compiled Linux kernel flavors from loader filenames, kernel version strings, command lines, and NVRAM labels:
- `zen` (`linux-zen`)
- `tkg` (`linux-tkg`, including `tkg-bore`, `tkg-pds`, etc.)
- `cachyos` (including `cachyos-bore`, `cachyos-lto`, `cachyos-eevdf`)
- `xanmod` (`linux-xanmod`)
- `liquorix` (`linux-liquorix` / `lqx`)
- `hardened` (`linux-hardened`)
- `bore` (`linux-bore`)
- `lts` (`linux-lts`)
- `mainline` (`linux-mainline`)
- `rt` (`rt-lts`, `realtime`, `-rt`)
- `fallback`, `rescue`, `recovery`, `emergency`, `single`, `live` (`archiso` / `casper`), `debug`, and `standard`

### OpenCore, Clover & macOS Detection
- Recognizes Apple `boot.efi`, `OpenCore` (`OpenCore.efi`), and `Clover` (`CLOVERX64.efi`) entries in NVRAM and mounted ESPs.
- Parses OpenCore `config.plist` (including `Misc -> Entries`, `PlatformInfo -> Generic -> SystemProductName`, `NVRAM -> Add -> boot-args`, `Timeout`) and Clover `config.plist` via Python `plistlib`.
- Reads `SystemVersion.plist` / `SystemVersionCompat.plist` on mounted or read-only-mounted HFS+/APFS/Preboot/Recovery partitions.
- Maps macOS release names accurately (`Tahoe` [26], `Sequoia` [15], `Sonoma` [14], `Ventura` [13], `Monterey` [12], `Big Sur` [11], `Catalina` [10.15] down to `Tiger` [10.4]) and detects `desktop`, `recovery`, and `installer` flavors.

### GRUB2, rEFInd, Limine & Unix / BSD / ZFS Detection
- **GRUB2:** Parses `/boot/grub/grub.cfg`, `/boot/grub2/grub.cfg`, and ESP `grub.cfg` configs (including nested `submenu` hierarchies and `grubenv` `saved_entry` / `next_entry`) and programs one-shot boot via `grub-reboot` / `grub2-reboot`.
- **rEFInd:** Parses `EFI/refind/refind.conf` (and `include` directives up to depth 4, skipping `submenuentry` blocks and `disabled` entries).
- **Limine:** Parses `limine.conf` and `limine.cfg` across `/boot` and ESPs (supporting both v7 `/` and v8+ `:` stanza formats, `guid(...)`, `uuid(...)`, and URI paths).
- **Unix / BSD & ZFS:** Detects **FreeBSD**, **GhostBSD**, **NomadBSD**, **MidnightBSD**, **HardenedBSD**, **OPNsense**, **pfSense**, **TrueNAS CORE**, **OpenBSD**, **NetBSD**, **DragonFly BSD**, **illumos** (**OpenIndiana**, **OmniOS**, **Tribblix**), **Oracle Solaris**, **Haiku OS**, **Redox OS**, **Plan 9 / 9front**, **QNX Neutrino**, and **MINIX 3** via ESP EFI binary inspection, GPT/MBR partition types, mounted root metadata, UEFI NVRAM, and `zpool` / `zfs` `bootfs`.

### `systemd-boot` One-Shot Specification Compliance
- Implements the official `systemd` / [Boot Loader Specification (freedesktop.org)](https://uapi-group.org/specifications/specs/boot_loader_specification/) one-shot boot sequence:
  1. Sets the one-shot loader entry (`LoaderEntryOneShot`) via `bootctl set-oneshot <entry_id>`.
  2. Sets UEFI `BootNext` via `efibootmgr -n <sdboot_manager_id>` when a `systemd-boot` firmware manager entry is present.
- Parses `/loader/loader.conf` (including `@saved` and wildcard `default` patterns), `/loader/entries/*.conf` (including multi-line `options` and multiple `initrd` directives), and `/EFI/Linux/*.efi` / `*.uki` auto-discovered UKIs.

### Mounted & Unmounted ESP Inspection (`mtools`)
- Automatically searches mounted ESP paths (`/efi`, `/boot/efi`, `/boot`, and any `vfat`/`fat`/`msdos` mountpoint reported by `findmnt` or `/proc/mounts`) using memoized case-insensitive FAT path traversal (`resolve_case_insensitive_file_into`).
- If the ESP is **not mounted** or unreadable by the user, falls back to `/usr/local/libexec/multiboot-efi-read` (using `mtools` `mdir` / `mcopy`) or direct `mtools` / safe temporary read-only mounts (`mount_readonly_temp_into`).

### UTF-16LE Hex & Raw UEFI Option Decoding
- Cleanly separates EFI loader paths from appended UTF-16LE hex-encoded kernel command-line arguments in `efibootmgr -v` output (`lib/binary_helper.py efivar-decode`).
- Hides raw hexadecimal option blobs and optionally masks sensitive parameters (`rd.luks.key`, `password`, `passwd`, `secret`, `token`, `apikey`, `api_key`) when `--redact` is passed.
- Extracts every `initrd=` parameter from decoded NVRAM options or `.conf` entries (`initrd` lines) and verifies that every single microcode (`intel-ucode.img`, `amd-ucode.img`) and `initramfs` image actually exists and is non-empty on the ESP.

### Running Kernel Protection
- Compares the target kernel against the currently active OS session using `BootCurrent` (UEFI NVRAM), `LoaderEntrySelected` (`systemd-boot`), `uname -r`, and `/proc/cmdline` (distinguishing `fallback`, `rescue`, `recovery`, and `emergency` variants).
- Prevents accidental reboots into the exact kernel you are already running (unless overridden with `--allow-same`):
  ```text
  You are already running Arch Linux (7.3.5-zen1-1-zen).
  ```

### Operational Modes, Flags & Dynamic Tab Completion
- **Interactive Mode (`boot`):** When invoked without arguments on a terminal, lists targets and prompts for interactive numeric selection (`[1-N]`).
- **Normal Mode (`boot <target>`):** Runs full pre-flight verification, prompts for confirmation (unless `-y`/`--yes`), sets one-shot boot, and triggers reboot (unless `-n`/`--dry-run` or `--no-reboot`).
- **Force Mode (`boot -f <target>`):** Runs full pre-flight verification, asks for confirmation, gracefully terminates (`SIGTERM`) then force-closes (`SIGKILL`) open user desktop applications while sparing the terminal ancestry, active shells, compositors, and display managers, sets one-shot boot, and triggers reboot.
- **Test / Verification Mode (`boot -t <target>` / `boot --check <target>`):** Runs verification checks (UEFI mode, NVRAM active state, `PARTUUID`, filesystem, EFI binary, all `initrd` files, and `sudo` permissions) without touching NVRAM or rebooting.
- **Split Windows Mode (`boot -s` / `--split-windows`):** Splits merged Windows BCD entries into isolated `iso-<8hex>/` folders with dedicated UEFI NVRAM entries.
- **List Mode (`boot -l` / `--list`):** Prints a detailed diagnostic breakdown of all detected targets, active/default/current badges, NVRAM IDs, loader paths, `PARTUUID` + filesystem types, BCD GUIDs, and decoded kernel options.
- **JSON Mode (`boot -j` / `--json`):** Emits full machine-readable JSON metadata for all detected targets.
- **Help & Version Modes (`boot -h` / `--help`, `boot -V` / `--version`):** Displays compact installed target summary + commands, or `boot 3.0.0`.
- **Dry-Run & Behavior Flags (`-n`/`--dry-run`, `-y`/`--yes`, `--no-reboot`, `--allow-same`, `--redact`, `--rescan`, `--color`/`--no-color`, `--max-targets <N>`):** Full control over NVRAM writes, confirmation prompts, redaction, colors, and target cap.
- **Completion Mode (`boot --complete` / `--completions`):** Outputs deduplicated target names, versioned disambiguators, unique flavor/Windows aliases, Boot IDs, and numeric indices for shell tab-completion.

---

## 2. Smart Installer & Security Provisioner (`install.sh`)

### 7-Option Interactive TUI Menu & CLI Flags
Running `./install.sh` presents a guided terminal management interface (and also supports `--install`, `--status`, `--repair`, `--sync-shells`, `--deps`, `--remove`, `-y`/`--yes`, `-h`/`--help`):
1. **`1) Install / Update`** — Validates UEFI runtime and source tree, installs missing dependencies, deploys `/usr/local/bin/boot` and `/usr/local/lib/multi-boot/`, builds `/usr/local/libexec/multiboot-efi-read`, configures `visudo`-validated `/etc/sudoers.d/multiboot`, and injects user & system-wide shell completions (with automatic rollback on failure).
2. **`2) Status & Diagnostics`** — Displays installation state (`Installed` / `Incomplete` / `Not installed`), distro/PM, UEFI & Secure Boot state, detected bootloaders, library modules (`9` files), helper & `sudoers` health, dependencies, shell integrations, and `boot -h` output.
3. **`3) Repair Installation`** — Re-validates prerequisites, regenerates `/usr/local/bin/boot`, `/usr/local/lib/multi-boot/*`, `/usr/local/libexec/multiboot-efi-read`, `/etc/sudoers.d/multiboot` (via `visudo`), and restores missing shell completions.
4. **`4) Sync Shell Completions`** — Re-applies Multi Boot integration across all detected user and system-wide shells without reinstalling core binaries.
5. **`5) Check / Install Dependencies`** — Audits required (`efibootmgr`, `mtools`, `python3`, `sudo`, `util-linux`) and optional (`ntfscat`, `debugfs`) tools and installs missing required packages.
6. **`6) Uninstall / Remove Completely`** — Cleans any isolated Windows BCD artifacts (`clean-win-isolated`), removes system binaries, helper, `sudoers` rule, and installer-added shell hooks using `/var/lib/multiboot/system-files.manifest` and `~/.local/share/multiboot/installed-directives` with zero leftover files.
7. **`7) Exit`** — Exits cleanly without making changes.

### Multi-Distro Package Manager Support
Automatically detects the host package manager to ensure **`efibootmgr`**, **`mtools`**, **`python3`**, **`sudo`**, and **`util-linux`** (`lsblk`/`blkid`/`findmnt`) are present (plus detects optional **`ntfscat`** [`ntfs-3g`] and **`debugfs`** [`e2fsprogs`]):
- `pacman` (Arch Linux / derivatives)
- `apt-get` (Debian / Ubuntu / Mint / Pop!_OS / Kali / etc.)
- `dnf` / `rpm-ostree` / `yum` (Fedora / RHEL / Rocky / AlmaLinux / Nobara / Bazzite)
- `zypper` (openSUSE / SLES)
- `xbps-install` (Void Linux)
- `apk` (Alpine Linux)
- `emerge` (Gentoo)
- `eopkg` (Solus)
- `swupd` (Clear Linux OS)
- `nix-env` (NixOS)
- `slackpkg` (Slackware)

### UEFI Pre-Flight, Source Integrity & Legacy Gatekeeper Evolution
Before deploying files, `install.sh` performs strict pre-flight checks:
1. Confirms `/sys/firmware/efi` exists (true UEFI boot).
2. Validates `boot` and all 9 library modules (`8` `.sh` files via `bash -n` + `binary_helper.py` via Python AST parse, LF line endings, and `--complete` support).
3. Verifies that required system binaries reside on trusted root-owned paths (`is_trusted_root_binary` checks every path component up to `/` for UID `0` ownership and non-world-writable permissions).
4. Audits detected bootloaders and OS families via `boot --json`.
*(Note: In v1.x/v2.x, `install.sh` enforced a Direct-EFISTUB-only gatekeeper that rejected GRUB, rEFInd, `shim`, `systemd-boot`, and `systemd-stub` UKIs. In v3.0.0, all of those UEFI bootloaders are natively supported.)*

### Hardened EFI & Privileged Helper (`/usr/local/libexec/multiboot-efi-read`)
- Installed as `root:root` with mode `0755` and uses only verified root-owned binaries (`mcopy`, `mdir`, `lsblk`, `blkid`, `findmnt`, `efibootmgr`, `bootctl`, `grub-reboot`).
- Supports read-only ESP inspection (`exists`, `read`, `read-file`) and constrained boot-management operations (`set-oneshot`, `clear-oneshot`, `set-grub-oneshot`, `create-uefi-entry`, `remove-uefi-entry`, `clean-win-isolated`).
- Strictly validates GPT 36-character UUID syntax, rejects non-ESP/virtual block devices (`/dev/loop*`, `/dev/ram*`, `/dev/zram*`, `/dev/nbd*`), confirms the partition is authorized in UEFI NVRAM or mounted at `/efi` / `/boot/efi` / `/boot`, verifies FAT32 ESP `PARTTYPE` (`c12a7328-f81f-11d2-ba4b-00a0c93ec93b`), rejects `..` traversal, and enforces safe output directory ownership for `read-file`.

### `visudo`-Validated Two-Tier `sudoers` Policy (`/etc/sudoers.d/multiboot`)
- **`NOPASSWD` (Read-Only Inspection Only):** Restricted exclusively to `/usr/local/libexec/multiboot-efi-read exists/read/read-file`, `efibootmgr -v`, `ntfscat`, and `debugfs -R`.
- **Password-Authenticated `sudo` (State-Mutating Operations):** Strictly scoped to explicit commands for setting `BootNext` / NVRAM entries (`efibootmgr -n/-N/-c/-o/-b -B`), `bootctl set-oneshot`, `grub-reboot`, `binary_helper.py bcd-patch`, `systemctl reboot`, `loginctl reboot`, `reboot`, and privileged helper write subcommands.
- Validated with `visudo -cf` (with automatic backup and rollback) before activation at `/etc/sudoers.d/multiboot` (`0440`).

### Multi-Shell Integration & Manifest-Tracked Uninstallation
- Automatically configures completions and `PATH` hooks across **13 shell families**: **Bash**, **Zsh**, **Fish**, **Nushell**, **Elvish**, **Xonsh**, **PowerShell (`pwsh`)**, **Tcsh/Csh**, **Ksh/Mksh**, **Oils (`osh`/`ysh`)**, **Ion**, **Murex**, and **POSIX sh** (plus system-wide `/etc/profile.d` and vendor completion directories).
- Records every installed system artifact in `/var/lib/multiboot/system-files.manifest` and every user shell modification/backup in `~/.local/share/multiboot/installed-directives` so `Uninstall` removes **only** files and lines added by `install.sh` without harming your existing dotfiles.

---

# Technical Architecture

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                          User Terminal / Shell                          │
│     (Bash / Zsh / Fish / Nu / Elvish / Xonsh / Pwsh / Tcsh / POSIX)     │
└────────────────────────────────────┬────────────────────────────────────┘
                                     │
                                     ▼
┌─────────────────────────────────────────────────────────────────────────┐
│               /usr/local/bin/boot + /usr/local/lib/multi-boot/          │
│  ┌───────────────────────────────────────────────────────────────────┐  │
│  │ 1. Scanners (scanners.sh): UEFI NVRAM, systemd-boot, GRUB2,       │  │
│  │    rEFInd, Limine, Windows BCD, macOS OpenCore/Clover, Unix/ZFS   │  │
│  │ 2. Inspectors (binary_helper.py & *_detect.sh): PE/COFF, HdrS,    │  │
│  │    UKI, Regf BCD/SOFTWARE hives, Plist, Kernel gzip/xz/zimg       │  │
│  │ 3. Query Resolver (boot_actions.sh): ID / Index / Name / Fuzzy    │  │
│  │ 4. Pre-Flight Validator: UEFI / NVRAM / PARTUUID / EFI / initrd   │  │
│  └───────────────────────────────────────────────────────────────────┘  │
└──────────────┬───────────────────────────────────────────┬──────────────┘
               │ (Read-Only ESP / FS Probe)                │ (One-Shot Set & Reboot)
               ▼                                           ▼
┌──────────────────────────────┐            ┌─────────────────────────────┐
│ /usr/local/libexec/          │            │ /etc/sudoers.d/multiboot    │
│ multiboot-efi-read (root)    │            │ (visudo-verified policy)    │
│  └─► mtools (mdir / mcopy)   │            │  ├─► NOPASSWD: read probes  │
│      ntfscat / debugfs -R    │            │  └─► Auth: efibootmgr -n,   │
│      on authorized ESPs      │            │      bootctl, grub-reboot,  │
│                              │            │      bcd-patch, reboot      │
└──────────────────────────────┘            └──────────────┬──────────────┘
                                                           │
                                                           ▼
                                            ┌─────────────────────────────┐
                                            │   UEFI NVRAM (BootNext)     │
                                            │   & Firmware Reboot         │
                                            └─────────────────────────────┘
```

---

# Deep-Dive Workflow: How It Works Internally

## Phase 1 — Target Discovery & Deduplication

1. **UEFI NVRAM Scan (`scan_efi_nvram_entries`):**
   - Queries `efibootmgr -v` and reads `BootCurrent`, `BootNext`, `BootOrder`, plus every `BootXXXX` entry.
   - Splits the device path (`HD(...,GPT,<PARTUUID>,...)` or `MBR`) and `File(...)` loader path from trailing optional data.
   - Records active firmware manager IDs (`SDBOOT_MANAGER_ID`, `GRUB_MANAGER_ID`, `REFIND_MANAGER_ID`, `LIMINE_MANAGER_ID`) so sub-entries can chain `BootNext` cleanly when needed.
   - Dispatches Windows, macOS, Linux, Unix/BSD, firmware settings, and diagnostic entries to their specialized detectors while registering targets up to `MAX_TARGETS` (default `64`, max `4096`).
2. **Bootloader Config & Partition Scans:**
   - **`systemd-boot` (`scan_systemd_boot_entries`):** Scans mounted ESPs for `/loader/loader.conf`, `/loader/entries/*.conf`, and `/EFI/Linux/*.efi` / `*.uki` UKIs.
   - **GRUB2 (`scan_grub_entries`):** Parses `grub.cfg` and `grubenv` across `/boot` and ESP paths via `binary_helper.py grub-parse`.
   - **rEFInd & Limine (`scan_refind_entries`, `scan_limine_entries`):** Parses `refind.conf` (including `include`) and `limine.conf` / `limine.cfg`.
   - **Fallback ESP & Unix/ZFS Scans:** Scans unregistered Windows/macOS ESP loaders plus Unix/BSD/ZFS systems (`unix_detect_scan` + `unix_detect_esp_loaders`), deduplicating entries via `TARGET_ID_INDEX` and `TARGET_LOADER_INDEX`.

## Phase 2 — Binary Metadata & Version Extraction

- **For Windows (`windows_detect.sh` + `binary_helper.py`):**
  - Parses `BCD` (`regf` hive) to enumerate OS Loader GUIDs and partitions.
  - Reads `System32/config/SOFTWARE` (`ProductName`, `DisplayVersion`, `CurrentBuildNumber`, `UBR`, `EditionID`, `InstallationType`) and `ntoskrnl.exe` / `winload.efi` / `bootmgfw.efi` via mounted NTFS, `ntfscat`, or temporary read-only mount.
- **For Linux (`linux_detect.sh` + `binary_helper.py`):**
  - Inspects UKI PE sections (`.osrel`, `.cmdline`, `.uname`, `.linux`), compressed kernels (`gzip`, `xz`/`lzma`, EFI `zimg`), x86 `HdrS` (`0x48647253`) setup headers, ARM64 kernels, and root `/etc/os-release` (including `debugfs`, Btrfs subvolumes, and LUKS detection).
- **For macOS & Unix/BSD (`macos_detect.sh`, `unix_detect.sh`):**
  - Parses OpenCore/Clover `config.plist`, Apple `SystemVersion.plist`, PE/ELF signatures (`--inspect-efi`), GPT/MBR partition types, mounted Unix roots, and ZFS `bootfs`.

## Phase 3 — Query Normalization & Exact-Match Resolution

When you run `boot <query>`, `action_resolve_target` trims input and evaluates candidates in strict priority tiers:
1. **Exact Target ID / Boot ID / Numeric Table Index** (`0000`, `Boot0000`, `0004:{guid}`, `arch-linux.conf`, `1`..`N`)
2. **Exact Name / Label / Display Title** (`Arch Linux (linux-zen)`, `Windows 11 24H2 (26100.3476)`)
3. **Exact Version / Flavor / Shorthand Alias** (`win11`, `win10`, `windows`, `mac`, `macos`, `bsd`, `unix`, `zen`, `tkg`, `7.3.5-zen1-1-zen`)
4. **Unique Substring Match** (matching `name`, `label`, `title`, `version`, `distro`, or `flavor`)

If any tier matches more than one entry (`matches > 1`), execution aborts immediately with an ambiguity error (`render_ambiguity_error`) rather than guessing. (`scanners_find_target_index` also provides `binary_helper.py fuzzy-match` scoring for helper queries.)

## Phase 4 — Multi-Stage Pre-Flight Safety Verification

Before setting one-shot boot or rebooting, `action_verify_target` validates:
1. **UEFI Runtime:** `/sys/firmware/efi` directory exists (skipped only in `--dry-run`).
2. **Backend & Tooling Readiness:** Required backend IDs (`BootXXXX`, `sdboot`, `grub`, `bcd`, `opencore`, `clover`, `refind`, `limine`, `unix`) and commands (`efibootmgr`, `bootctl`, `grub-reboot`) are valid and available.
3. **Partition Existence:** Target `PARTUUID` resolves to an active block device in `/dev/disk/by-partuuid/` or via `blkid`.
4. **Loader Binary Presence:** The `.efi` or kernel image exists and has size $> 0$ bytes (via mount, `multiboot-efi-read exists`, or `mdir`).
5. **Initramfs Integrity:** Every `initrd=` path referenced in decoded kernel options or `.conf` entries exists and is non-empty on the ESP.
6. **Privilege Readiness:** Checks `EUID == 0` or valid `sudo` credentials (skipped in `--dry-run`).

## Phase 5 — One-Shot NVRAM Programming & Reboot Execution

1. **Running Kernel Guard:** `action_guard_already_running` compares the target against the currently running OS (`BootCurrent`, `LoaderEntrySelected`, `uname -r`, `/proc/cmdline`). Unless `--allow-same` is set, it exits cleanly with a notice instead of rebooting into the same OS/kernel.
2. **Confirmation Prompt:** Displays the resolved target name, version, and Boot ID, requiring explicit `y` or `yes` confirmation (unless `-y` / `--yes` is passed).
3. **One-Shot Boot Write (`action_set_next_boot`):**
   - **UEFI / OpenCore / Clover / rEFInd / Limine / Unix:** Sets `efibootmgr -n <HEX_ID>`.
   - **Windows BCD:** Sets `efibootmgr -n <HEX_ID>`, or if multiple Windows entries share an ESP and the target is not the BCD default, automatically isolates/clones the BCD entry into `iso-<8hex>/` and points `BootNext` to it (restoring `BootOrder` if a new entry was registered).
   - **`systemd-boot`:** Runs `bootctl set-oneshot <ENTRY_ID>` (plus `efibootmgr -n <SDBOOT_MANAGER_ID>` when available).
   - **GRUB2:** Runs `grub-reboot <ENTRY_ID>` (plus `efibootmgr -n <GRUB_MANAGER_ID>` when available).
4. **Reboot Execution (`action_close_desktop_apps` + `action_trigger_reboot`):**
   - If `-f` was specified, closes open user GUI applications gracefully (`SIGTERM`, then `SIGKILL` after UID re-verification) while protecting your terminal ancestry, shells, compositors, and display managers.
   - Syncs filesystems and triggers `systemctl reboot` (with `loginctl reboot` and `reboot` fallbacks), unless `-n`/`--dry-run` or `--no-reboot` was specified.

---

# Installation & Lifecycle Management

## Prerequisites

- **Arch Linux** (recommended) or UEFI Linux distribution booted in **UEFI mode**
- `bash` 4.3+, `sudo`, and standard core utilities
- Required packages (auto-installed by `install.sh` if missing):
  - `efibootmgr`
  - `mtools`
  - `python3`
  - `sudo`
  - `util-linux`
- Optional enhanced probing tools:
  - `ntfs-3g` (`ntfscat` — unmounted Windows NTFS registry/kernel inspection)
  - `e2fsprogs` (`debugfs` — fast ext2/ext3/ext4 `/etc/os-release` probing)

## Quick Installation

```bash
git clone https://github.com/plopletoyay/multi-boot.git
cd multi-boot
chmod +x boot install.sh
./install.sh
```

Select option **`1) Install / Update`** from the interactive menu (or run `./install.sh --install`).

## Interactive Installer Menu (`./install.sh`)

```text
Multi Boot Setup & Management
Status      : Not installed
User        : <user> (uid=1000)
Distro / PM : Arch Linux (pacman)
Bootloaders : UEFI/EFISTUB, Windows BCD (3 target(s))
Shells      : Bash, Zsh, Fish

1) Install / Update (auto-checks dependencies & configures shells)
2) Status & Diagnostics
3) Repair Installation
4) Sync Shell Completions
5) Check / Install Dependencies
6) Uninstall / Remove Completely
7) Exit
```

- **`1) Install / Update` (`--install`):** Validates UEFI runtime and all 11 source files, installs missing dependencies, deploys `/usr/local/bin/boot` + `/usr/local/lib/multi-boot/*` + `/usr/local/libexec/multiboot-efi-read`, configures `/etc/sudoers.d/multiboot` via `visudo`, and enables user + system-wide shell completions.
- **`2) Status & Diagnostics` (`--status`):** Checks installation completeness, distro/PM, UEFI & Secure Boot state, detected bootloaders, all 9 library modules, helper & `sudoers` health, dependencies, shell integrations, and displays `boot -h`.
- **`3) Repair Installation` (`--repair`):** Re-validates files, overwrites `/usr/local/bin/boot`, `/usr/local/lib/multi-boot/*`, and `/usr/local/libexec/multiboot-efi-read` with clean copies, re-validates `/etc/sudoers.d/multiboot`, and repairs shell hooks.
- **`4) Sync Shell Completions` (`--sync-shells`):** Re-synchronizes user and system-wide shell completions for all detected shells.
- **`5) Check / Install Dependencies` (`--deps`):** Audits required and optional tools and installs missing required packages via your distro's package manager.
- **`6) Uninstall / Remove Completely` (`--remove`):** Cleans isolated Windows BCD entries (`clean-win-isolated`), removes system binaries, libraries, helper, `sudoers`, and strips only installer-added shell directives using `/var/lib/multiboot/system-files.manifest` and `~/.local/share/multiboot/installed-directives`.

---

# Usage Guide & Real-World Examples

## Command Reference

| Command | Description |
| :--- | :--- |
| `boot` | Launch interactive numeric target selector (when run on a TTY without arguments) |
| `boot <OS_NAME>` | Verify target, confirm `(y/n)`, set one-shot boot, and reboot gracefully |
| `boot -f <OS_NAME>` | Verify target, confirm `(y/n)`, close open desktop apps, set one-shot boot, and reboot |
| `boot -t <OS_NAME>` | Pre-flight verification (`--test` / `--check`: UEFI, NVRAM, `PARTUUID`, image, `initramfs`, `sudo`) |
| `boot -s` | Split merged Windows BCD entries (`--split-windows`) into isolated ESP/NVRAM entries |
| `boot -l` | Display detailed table (`--list`) of all detected boot targets, loader paths, devices, and options |
| `boot -j` | Output detected boot targets and runtime state in structured JSON format (`--json`) |
| `boot -h` | Display compact list of installed OS/kernels (`N/64`) and primary command summary (`--help`) |
| `boot -n <OS_NAME>` | Dry-run mode (`--dry-run`): simulate without NVRAM writes or reboot (implies `--no-reboot`) |
| `boot -y <OS_NAME>` | Skip interactive confirmation prompt (`--yes`) |
| `boot --no-reboot <OS_NAME>` | Program the next boot target without rebooting immediately |
| `boot --allow-same <OS_NAME>` | Bypass the currently-running OS/kernel guard |
| `boot --redact` | Mask sensitive kernel parameters (`password=***`, `rd.luks.key=***`, etc.) in output |
| `boot --rescan` | Force a fresh boot target scan |
| `boot --color` / `--no-color` | Force enable or disable ANSI colored terminal output |
| `boot --max-targets <N>` | Override maximum detected targets (`1..4096`, default `64`) |
| `boot --complete` | Emit tab-completion candidates (`--completions`) |
| `boot -V` | Display version (`boot 3.0.0`, `--version`) |

## Example 1 — Listing Available Targets (`boot -h` and `boot -l`)

```text
[polpletoyay@archlinux ~]$ boot -h
INSTALLED OS AND KERNELS (3/64)
  linux zen 7.3.5-zen1-1-zen [CURRENT] (Boot0000 | UEFI)
  linux tkg 7.3.4-273-tkg-bore (Boot0001 | UEFI)
  windows 11 10.0.28000.380 (Boot0004 | BCD)

COMMANDS
  boot <OS_NAME>         Reboot once into the selected OS or kernel
  boot -f <OS_NAME>      Close open apps immediately and force reboot
  boot -t <OS_NAME>      Verify boot image, partition, and sudo permissions
  boot -s                Split merged Windows BCD entries into isolated entries
  boot -l                Show detailed boot target table and paths
  boot -h                Show installed targets and available commands
```

```text
[polpletoyay@archlinux ~]$ boot -l
DETECTED BOOT TARGETS (3/64)

  [1] linux zen 7.3.5-zen1-1-zen  [ACTIVE] [CURRENT]
      Entry   : Boot0000 (UEFI NVRAM) - Arch Linux (linux-zen)
      Loader  : /EFI/Linux/arch-linux-zen.efi
      Device  : PARTUUID=fe124bba-2553-4935-b4fc-dff33a965b9f (vfat)

  [2] linux tkg 7.3.4-273-tkg-bore  [ACTIVE]
      Entry   : Boot0001 (UEFI NVRAM) - Arch Linux TKG-BORE
      Loader  : /EFI/Linux/vmlinuz-linux73-tkg-bore
      Device  : PARTUUID=fe124bba-2553-4935-b4fc-dff33a965b9f (vfat)
      Options : root=UUID=706840b3-9119-4305-b689-725ae64c7b38 rw initrd=\intel-ucode.img initrd=\initramfs-linux73-tkg-bore.img quiet loglevel=0 rd.udev.log_level=0 systemd.show_status=false nowatchdog nvidia-drm.modeset=1 nvidia-drm.fbdev=1

  [3] Windows 11 24H2 (26100.3476)  [ACTIVE]
      Entry   : Boot0004:{9dea862c-5cdd-4e70-acc1-f32b344d4795} (Windows BCD) - Windows Boot Manager
      Loader  : /EFI/Microsoft/Boot/bootmgfw.efi
      Device  : PARTUUID=fe124bba-2553-4935-b4fc-dff33a965b9f (vfat)
      BCD ID  : {9dea862c-5cdd-4e70-acc1-f32b344d4795}
```

## Example 2 — Pre-Flight Dry-Run Verification (`boot -t`)

```text
[polpletoyay@archlinux ~]$ boot -t windows 11
Success: 'Windows Boot Manager' (Windows 11 24H2 (26100.3476)) passed UEFI, NVRAM, PARTUUID, boot image, and privilege checks.

[polpletoyay@archlinux ~]$ boot -t linux tkg
Success: 'Arch Linux TKG-BORE' (linux tkg 7.3.4-273-tkg-bore) passed UEFI, NVRAM, PARTUUID, boot image, initramfs, and privilege checks.

[polpletoyay@archlinux ~]$ boot -t linux zen
Success: 'Arch Linux (linux-zen)' (linux zen 7.3.5-zen1-1-zen) passed UEFI, NVRAM, PARTUUID, boot image, and privilege checks.
```

## Example 3 — Ambiguity Protection & Running Kernel Guard

```text
[polpletoyay@archlinux ~]$ boot -t linux
Failed: More than one entry matches 'linux': linux zen (Boot0000), linux tkg (Boot0001). Specify the full name, kernel version, or boot entry ID.

[polpletoyay@archlinux ~]$ boot linux zen
You are already running linux zen (7.3.5-zen1-1-zen).
```

## Example 4 — One-Shot Reboot into Windows 11 or Another Kernel

```text
[polpletoyay@archlinux ~]$ boot windows 11
Boot into Windows 11 (26100.3476) [Boot0004:{9dea862c-5cdd-4e70-acc1-f32b344d4795}]? (y/n): y
```

---

# Troubleshooting & Installer Rejection Guide

## 1. Legacy Direct-EFISTUB Gatekeeper Note & Direct EFISTUB Setup (`GRUB`, `rEFInd`, `shim`, `systemd-boot`, or `systemd-stub` UKI)

- **Symptom (Legacy v1.x/v2.x):** Older versions of `install.sh` refused installation when the current boot entry was managed by GRUB, rEFInd, `shim`, `systemd-boot`, or a `systemd-stub` UKI instead of Direct EFISTUB.
- **v3.0.0 Behavior:** `multi-boot` v3.0.0 natively supports Direct EFISTUB, UKIs, `systemd-boot`, GRUB2, rEFInd, and Limine as long as the system is booted in UEFI mode (`/sys/firmware/efi`).
- **Creating a Direct EFISTUB Entry (Recommended for Arch Linux):** If you prefer Direct EFISTUB over an intermediate bootloader, you can create a direct NVRAM entry using `efibootmgr`:
  ```bash
  sudo efibootmgr --create \
    --disk /dev/nvme0n1 --part 1 \
    --label "Arch Linux" \
    --loader '\vmlinuz-linux' \
    --unicode 'root=PARTUUID=XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX rw initrd=\initramfs-linux.img'
  ```
  Reboot into that NVRAM entry so `BootCurrent` points to it, then run `./install.sh` (`1` or `3`).

## 2. `UEFI runtime variables are unavailable (/sys/firmware/efi not found).`

- **Cause:** The system booted via Legacy BIOS / CSM, or `efivarfs` is not mounted.
- **Solution:** Reboot into your motherboard firmware settings, disable CSM / Legacy Boot, ensure UEFI mode is active, and verify `/sys/firmware/efi` exists.

## 3. `Target partition PARTUUID=... was not found on this system.`

- **Cause:** An orphaned NVRAM or bootloader entry points to a drive or partition UUID that was formatted, recreated, or disconnected.
- **Solution:** Run `boot -l` to inspect the stale `PARTUUID`, remove or update the NVRAM entry via `efibootmgr -b <ID> -B`, and recreate it with the current ESP `PARTUUID` (`blkid`).

## 4. `Initramfs image not found or empty: '...'`

- **Cause:** The `initrd=` path stored in your UEFI NVRAM options or `/loader/entries/*.conf` does not match the actual filename on the ESP (for example, after switching kernels or forgetting to copy microcode/initramfs images to the ESP).
- **Solution:** Run `boot -l` to view the exact `Options` string, verify the file exists on your ESP, and update the NVRAM entry or `.conf` file if the filename changed.

## 5. `sudo` / `sudoers` Permissions Are Incomplete or Rejected

- **Cause:** `/etc/sudoers.d/multiboot` is missing, has incorrect permissions, `NOPASSWD` read rules are absent, or system binary paths changed after an update.
- **Solution:** Run `./install.sh` and select **`3) Repair Installation`** (or `./install.sh --repair`) to regenerate and `visudo`-verify `/etc/sudoers.d/multiboot`.

## 6. `The macOS / Windows / Unix partition could not be inspected`

- **Cause:** Linux kernels may lack native APFS/UFS/BeFS read drivers or Windows NTFS may be dirty/hibernated (Fast Startup) when `ntfscat` is not installed.
- **Solution:** Install `ntfs-3g` (`ntfscat`) for unmounted Windows metadata reads, disable Windows Fast Startup if needed, or mount the macOS Preboot/System volume read-only (e.g., via `apfs-fuse`) before running `boot -t macos`. Ensure OpenCore/Clover resides on a FAT32 EFI System Partition.

---

# Security Model & Privilege Boundaries

`multi-boot` is built around the principle of least privilege:

1. **Zero Full-Root Execution:** The `boot` CLI runs entirely as your unprivileged user account. It never asks you to run `sudo boot`.
2. **Command-Restricted Helper (`/usr/local/libexec/multiboot-efi-read`):**
   - Installed `root:root` (`0755`) using verified root-owned binary paths (`is_trusted_root_binary`).
   - Supports read-only ESP queries (`exists`, `read`, `read-file`) and strictly validated boot operations (`set-oneshot`, `clear-oneshot`, `set-grub-oneshot`, `create-uefi-entry`, `remove-uefi-entry`, `clean-win-isolated`).
   - Enforces strict GPT UUID regex (`^[0-9a-f]{8}-...$`), rejects virtual/loop devices, confirms authorized ESP `PARTTYPE` (`c12a7328-f81f-11d2-ba4b-00a0c93ec93b`) via NVRAM or `/efi`/`/boot/efi`/`/boot` mountpoint, blocks `..` directory traversal, and runs `mtools` with `MTOOLS_SKIP_CHECK=1`.
3. **Granular Two-Tier `sudoers` Policy (`/etc/sudoers.d/multiboot`):**
   - Grants `NOPASSWD` **only** for read-only inspection (`multiboot-efi-read exists/read/read-file`, `efibootmgr -v`, `ntfscat`, `debugfs -R`).
   - Requires password-authenticated `sudo` for explicit state-mutating commands (`efibootmgr -n/-N/-c/-o/-b -B`, `bootctl set-oneshot`, `grub-reboot`, `binary_helper.py bcd-patch`, `systemctl reboot`, `loginctl reboot`, `reboot`, and privileged helper write subcommands).
   - Validated with `visudo -cf` (with rollback on error) before deployment at `0440`.
4. **Manifest-Tracked Configuration Hygiene & Path Validation:**
   - Every system file is recorded in `/var/lib/multiboot/system-files.manifest`, and every user dotfile/completion modification is guarded by `validate_safe_user_path` (preventing symlink attacks) and tracked in `~/.local/share/multiboot/installed-directives` so `Uninstall` never alters pre-existing user files.

---

# Project Structure

```text
multi-boot/
├── boot                                   # Main CLI switcher & argument parser
├── install.sh                             # 7-option interactive installer, auditor, sync & repair tool
├── README.md                              # Documentation
└── lib/
    ├── core.sh                            # Path/tool resolution, temp lifecycle, mount & ESP utilities
    ├── binary_helper.py                   # Stdlib-only PE/COFF, UKI, regf BCD/SOFTWARE, GRUB/rEFInd/Limine/Plist parser
    ├── scanners.sh                        # Unified scanner (NVRAM, systemd-boot, GRUB2, rEFInd, Limine, Windows, macOS, Unix)
    ├── windows_detect.sh                  # Windows BCD/SOFTWARE hive inspection & isolated BCD cloning
    ├── macos_detect.sh                    # OpenCore/Clover config.plist & SystemVersion.plist detector
    ├── linux_detect.sh                    # Linux UKI, kernel header, flavor, Btrfs/LUKS & os-release detector
    ├── unix_detect.sh                     # BSD, illumos, Solaris, Haiku, Plan 9 & ZFS boot detector
    ├── ui_render.sh                       # Help, list, JSON, completions, prompts & ambiguity UI renderer
    └── boot_actions.sh                    # Target resolver, pre-flight verifier, one-shot setter, app closer & reboot

# Installed System & User Artifacts
/usr/local/bin/boot                        # Executable CLI command
/usr/local/lib/multi-boot/                 # Installed library modules (8 shell files + binary_helper.py)
/usr/local/libexec/multiboot-efi-read      # Privilege-separated ESP & boot helper
/etc/sudoers.d/multiboot                   # visudo-validated two-tier sudoers policy
/var/lib/multiboot/system-files.manifest   # System-wide installation manifest
/etc/profile.d/multiboot.{sh,csh}          # System-wide PATH & tcsh hooks
~/.local/share/multiboot/installed-directives # User dotfile & backup state manifest
~/.cache/multiboot/                        # User cache directory (removed on uninstall)
```

---

# Design Philosophy

`multi-boot` follows two core principles:

```text
Verify everything before touching NVRAM. Never alter permanent BootOrder.
```

Rebooting into another OS or experimental kernel should be fast, deterministic, and safe—without manually editing boot entries, mounting hidden EFI partitions, or risking an unbootable `BootOrder`.

---

# License & Author

Licensed under the **GNU General Public License v3.0**.

SPDX identifier:

```text
GNU General Public License v3.0
```

Created by **`plopletoyay`**

> *"Keep It Simple, Stupid."*
