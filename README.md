# AsrCloner

**English** | [简体中文](README.zh-CN.md)

Free, open-source macOS bootable system cloner powered directly by macOS's built-in `/usr/sbin/asr` (Apple Software Restore), featuring a **shared Swift core engine + backward-compatible native macOS GUI + CLI tool**.

> **中文简介**：AsrCloner 是一款基于 macOS 原生 `/usr/sbin/asr` 的免费开源可启动系统克隆工具，提供原生图形界面、命令行工具、APFS 快照/差分、后台防休眠与 10 国语言支持（兼容 macOS 11+，支持 Apple Silicon 与 Intel）。👉 **[点击查看完整中文 README](README.zh-CN.md)** · **[中文用户手册](docs/USER_MANUAL.md)**

- **License**: MIT License ([LICENSE](LICENSE))
- **Bundle ID**: `com.folderv.asrcloner` (Privileged Helper Daemon: `com.folderv.asrcloner.helper`)
- **System Requirements**: macOS 11.0 (Big Sur) through macOS 26+ (Intel `x86_64` & Apple Silicon `arm64`)
- **10 Built-in Languages (+ Follow System)**: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Italiano, Nederlands — switch instantly in Settings without restarting
- **Zero Third-Party Dependencies**: Pure Swift + native Apple frameworks (Foundation, SwiftUI, AppKit, IOKit)

> 📖 For detailed setup instructions, Full Disk Access walkthroughs, boot testing, and troubleshooting, see the [User Manual (docs/USER_MANUAL.md)](docs/USER_MANUAL.md).

---

## Core Features

### 1. Four Cloning & Sync Modes
| Mode | Engine | Erases Target | Best For |
| :--- | :--- | :---: | :--- |
| **Bootable System Clone (`bootable`)** | `/usr/sbin/asr` (APFS Replication) | Yes | Block-replicates the entire macOS ROSV (System + Data) volume group plus Preboot & Recovery into a bootable emergency copy |
| **APFS Snapshot Restore (`snapshot`)** | `/usr/sbin/asr --toSnapshot` | Yes | Restores a specific source APFS snapshot consistently and keeps the matching snapshot UUID on target as a delta base |
| **APFS Snapshot Delta (`delta`)** | `/usr/sbin/asr --fromSnapshot --toSnapshot` | Yes (delta blocks only) | Transfers only block-level changes between two APFS snapshots for ultra-fast incremental updates |
| **Data Volume Sync (`sync`)** | `/usr/bin/rsync --partial` | No | Incrementally syncs user data or custom folders with resume support and exclusion patterns without erasing the destination |

### 2. Privilege-Separated Root Helper Daemon (`com.folderv.asrcloner.helper`)
- The GUI runs safely as a standard non-root user while an optional root `LaunchDaemon` executes `asr`, snapshot deletions, and system-level scheduled tasks without repeated password prompts;
- **Survives WindowServer Crashes & Logouts**: Cloning runs in a detached system-domain worker thread; if macOS logs out or the GUI restarts, reopening `AsrCloner.app` (or running `asrcloner helper attach`) automatically reattaches to live progress and logs;
- **Strict Local IPC Security**: Communicates over a root-owned Unix Domain Socket (`/Library/Application Support/AsrCloner/helper.sock`, `0660 root:admin`) with `getpeereid` admin UID validation and whitelisted structured RPC actions only (no arbitrary shell execution);
- One-click **Authorize / Uninstall** inside the GUI (or decline installation to use on-demand administrator prompts).

### 3. Full Safety & Runtime Protection
- **Silent Full Disk Access (FDA) Detection**: Probes TCC via low-level `open(2)` without triggering folder popups; blocks unsafe runs by default and offers one-click shortcuts to System Settings and Finder;
- **Preflight Safety Guards**: Hard-blocks overwriting the active boot disk (`/`), source/destination volume group collisions, reserved APFS roles (`Preboot`, `Recovery`, `VM`, `Update`), locked encrypted volumes, and insufficient capacity; requires typing `ERASE` (or the destination volume name) before erasing;
- **Dual Sleep Prevention**: Combines native **IOKit Power Assertions** (`PreventUserIdleSystemSleep`) and `/usr/bin/caffeinate -imsu` to prevent Mac and external drive idle sleep during long clones;
- **Power & Battery Awareness**: Warns when running on battery (especially `< 25%`) or macOS Low Power Mode, and sends a macOS notification upon completion;
- **100% Command Transparency**: Live preview of the exact `/usr/sbin/asr` or `/usr/bin/rsync` command with one-click copy and `--dry-run` simulation.

### 4. Menu Bar Resident, Live 4-Column Progress & Snapshot Management
- **Native Menu Bar Resident (`NSStatusBar`, macOS 11+ compatible)**: Displays live cloning percentage right in the menu bar; closing the main window hides it cleanly without interrupting active tasks, with optional Dock icon hiding and accidental-quit protection while cloning;
- **4-Column `asr --puppetstrings` Parser**: Streams `\r`/`\n` lines in real time, parses `PSTT` / `PINF` / `PSTP` / `XSTA` with weighted stage progress (`setup` 0–5%, `replicate` 5–95%, `verify` 95–99%, `finalize` 99–100%);
- **Volumes & Snapshots Inspector**: Automatically hides virtual Simulator/Cryptex disk images, performs a 5-point bootability check (`APFS` / `System` / `Data` / `Preboot` / `Recovery`), creates local `tmutil` snapshots, and deletes non-SSV snapshots safely.

---

## Project Structure

```text
AsrCloner/
├── Package.swift                             # SwiftPM manifest (macOS 11.0+, zero external dependencies)
├── .github/workflows/release.yml             # GitHub Actions CI & Release (arm64, x86_64, universal DMG + CLI)
├── Sources/
│   ├── AsrClonerCore/                        # Shared core library (imported by GUI & CLI)
│   │   ├── Models.swift                      # Volumes, containers, snapshots, tasks, preflight & history models
│   │   ├── DiskDiscoveryService.swift        # diskutil plist parsing, ROSV grouping & bootability inspector
│   │   ├── ASRCommandBuilder.swift           # asr/rsync command builder & 4-column puppetstrings parser
│   │   ├── PermissionService.swift           # TCC Full Disk Access & system tool checks
│   │   ├── PowerAssertionService.swift       # IOKit sleep assertions & battery/AC/Low Power Mode inspection
│   │   ├── PreflightChecker.swift            # Safety, capacity, permission & power preflight engine
│   │   ├── PrivilegedHelperService.swift     # Root LaunchDaemon Unix Socket RPC server/client/installer
│   │   ├── CloneEngine.swift                 # Dry-run, direct root, daemon auto-routing & on-demand auth fallback
│   │   ├── TaskStore.swift                   # Persistent JSON storage for tasks & run history
│   │   ├── SchedulerService.swift            # launchd schedule plist generator & installer
│   │   ├── Localization.swift                # Instant live-switching i18n engine (10 languages + Auto)
│   │   ├── Translations.swift                # EN / ZH-Hans / JA / KO / FR / DE translation tables
│   │   └── TranslationsExtra.swift           # ZH-Hant / ES / IT / NL translation tables
│   ├── AsrClonerCLI/
│   │   └── main.swift                        # asrcloner CLI & helper-daemon entrypoint
│   └── AsrClonerApp/                         # Native SwiftUI + AppKit GUI (macOS 11.0+)
│       ├── AsrClonerApp.swift                # App lifecycle, window hide/reopen & quit guard
│       ├── AppState.swift                    # Observable state, daemon reattach & crash recovery
│       ├── StatusBarController.swift         # macOS 11+ NSStatusItem menu bar controller
│       ├── TaskEditorView.swift              # 3-card workflow, preflight, banners & live console
│       ├── PrivilegedHelperSheet.swift       # Root LaunchDaemon install / uninstall sheet
│       ├── VolumesSnapshotsView.swift        # APFS volume inspector, bootability check & snapshots
│       ├── HistoryView.swift                 # Run history & full log viewer
│       ├── SettingsView.swift                # Language switcher (10 langs), menu bar & permissions
│       └── CompatComponents.swift            # macOS 11+ compatible visual effect & UI components
├── Tests/AsrClonerCoreTests/                 # Unit tests (11 suites including 10-language key completeness)
├── scripts/
│   ├── build_app.sh                          # Release builder (arm64 / x86_64 / universal, .app, .dmg, CLI tar)
│   └── generate_icon.swift                   # Vector CoreGraphics macOS HIG AppIcon.icns generator
├── docs/USER_MANUAL.md                       # Comprehensive User Manual (Chinese)
└── LICENSE                                   # MIT License
```

---

## Quick Start

### 1. Build from Source

```bash
# Run unit tests
swift test

# Build for current host architecture (outputs dist/AsrCloner.app & dist/asrcloner)
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# Build Apple Silicon (arm64), Intel (x86_64), or Universal DMG + CLI tarball
./scripts/build_app.sh --arch arm64 --version 1.0.0 --dmg
./scripts/build_app.sh --arch x86_64 --version 1.0.0 --dmg
./scripts/build_app.sh --arch universal --version 1.0.0 --dmg
```

> **Note**: `AsrCloner.app` bundles `Contents/Helpers/asrcloner` inside itself and is completely self-contained.

### 2. Launch App & Optional Global CLI Install

```bash
# Launch the macOS GUI app
open dist/AsrCloner.app

# (Optional) Install CLI globally
sudo cp dist/asrcloner /usr/local/bin/asrcloner
```

### 3. CLI Quick Reference

```bash
# Check Full Disk Access, power status, sleep guard & Root Helper daemon
asrcloner permissions
asrcloner permissions --open-settings

# List APFS containers & macOS System+Data volume groups (--all includes helper volumes/images)
asrcloner list

# Verify bootability structure (APFS / System / Data / Preboot / Recovery)
asrcloner check-boot /

# List, create, or delete APFS snapshots
asrcloner snapshots /
asrcloner snapshots --create
sudo asrcloner snapshots disk2s1 --delete <snapshot-name-or-uuid>

# Safe Dry-Run preview (prints exact asr command without writing to disk)
asrcloner clone --source / --target /Volumes/BackupSSD --dry-run

# Perform a bootable system clone (requires sudo and interactive ERASE confirmation)
sudo asrcloner clone --source / --target /Volumes/BackupSSD

# Fast APFS snapshot delta update
sudo asrcloner clone --source / --target /Volumes/BackupSSD \
  --mode delta --from-snapshot <base_snap> --to-snapshot <new_snap>

# Manage the Root LaunchDaemon helper & reattach to background jobs
asrcloner helper status
asrcloner helper install
asrcloner helper attach
asrcloner helper uninstall

# Switch CLI output language (en, zh, zh-Hant, ja, ko, de, fr, es, it, nl, system)
asrcloner --lang en preflight --source / --target /Volumes/BackupSSD
```

---

## Disclaimer

`asr --erase` permanently overwrites the destination volume. Although AsrCloner enforces strict preflight safety checks, boot-disk hard blocks, and typed confirmation prompts, always double-check your destination volume and maintain independent backups of critical data.
