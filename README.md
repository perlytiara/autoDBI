<p align="center">
  <img src="docs/assets/banner.png" alt="autoDBI banner" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/logo.png" alt="autoDBI logo" width="128" />
</p>

<h1 align="center">autoDBI</h1>

<p align="center">
  <strong>Queue-based Nintendo Switch game transfers for DBI MTP — on autopilot.</strong>
</p>

<p align="center">
  <a href="https://github.com/perlytiara/autoDBI/blob/main/LICENSE">MIT License</a>
  ·
  <a href="#quick-start">Quick start</a>
  ·
  <a href="#how-it-works">How it works</a>
  ·
  <a href="#commands">Commands</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-Windows%20(primary)-0078D6?style=for-the-badge" alt="Windows primary" />
  <img src="https://img.shields.io/badge/platform-macOS%20%2F%20Linux%20(fallback)-555?style=for-the-badge" alt="macOS Linux fallback" />
  <img src="https://img.shields.io/badge/runtime-PowerShell%20%2B%20Python-3776AB?style=for-the-badge" alt="PowerShell and Python" />
  <img src="https://img.shields.io/badge/DBI-MTP%20install-76B900?style=for-the-badge" alt="DBI MTP" />
</p>

> **Legal notice:** Use autoDBI only for content you are legally allowed to install (your own backups, homebrew you own, etc.). This project does not distribute games or keys.

---

## What is autoDBI?

**autoDBI** watches your HDD **incoming** queue, sends packages to your Switch over **DBI MTP** in the right order (base → update → DLC), tracks real copy progress from Windows Explorer, verifies installs against your Switch catalog, and moves finished games to **installed** — without spamming duplicate folders or re-sending content you already have.

If you manage dozens of `.nsp` / `.xci` files across nested DLC folders, autoDBI is the boring automation layer that keeps transfers predictable.

<p align="center">
  <img src="docs/assets/workflow.png" alt="Transfer workflow illustration" width="90%" />
</p>

---

## Table of contents

- [Features](#features)
- [How it works](#how-it-works)
- [Prerequisites](#prerequisites)
- [Quick start](#quick-start)
- [Folder layout](#folder-layout)
- [Configuration](#configuration)
- [Commands](#commands)
- [Verification and requeue](#verification-and-requeue)
- [Platform notes](#platform-notes)
- [Troubleshooting](#troubleshooting)
- [Project structure](#project-structure)
- [Contributing](#contributing)

---

## Features

| Feature | What you get |
| --- | --- |
| **Smart install order** | Base first, then update, then remaining packages (DLC, language packs, etc.) |
| **Recursive package scan** | Finds DLC buried in subfolders (e.g. season pass folders) |
| **CSV verification** | Pulls `InstalledApplications.csv` from Switch and compares **title IDs** |
| **Requeue missing only** | Copies only missing package files back to incoming — not whole game trees |
| **Skip already installed** | Skips packages whose title ID is already on the Switch before queueing |
| **Explorer progress monitor** | Reads Windows copy dialog % and ETA instead of guessing |
| **Small-file fast path** | Tiny DLC (under 32 MB default) uses a 0.5s fallback — no 20s “window not found” waits |
| **Clean installed folders** | Merges into existing game folders instead of `GameName__timestamp` duplicates |
| **Setup wizard + GUI** | Terminal wizard (`b` = browse) or Tkinter config editor |
| **Dry run** | Test paths and ordering without copying anything |

---

## How it works

autoDBI is a **state machine around your folders and DBI**, not a custom Switch protocol. On Windows it uses the same MTP path Explorer uses when you drag files to **SD Card install**.

### End-to-end flow

```mermaid
flowchart TB
    subgraph HDD["Your HDD"]
        IN["_.INCOMING._<br/>game folders + packages"]
        INST["_.INSTALLED._<br/>completed games"]
        ISS["_.issues._ optional"]
    end

    subgraph autoDBI["autoDBI"]
        SCAN["Scan packages<br/>extract title IDs"]
        ORDER["Order: base → update → rest"]
        VERIFY["Verify vs InstalledApplications.csv"]
        REQUEUE["Requeue missing packages only"]
        QUEUE["Process queue sequentially"]
        MON["Monitor Explorer copy window"]
    end

    subgraph Switch["Switch via DBI MTP"]
        MTP["SD Card install"]
        CSV["InstalledApplications.csv"]
    end

    IN --> SCAN
    SCAN --> VERIFY
    CSV --> VERIFY
    VERIFY -->|missing| REQUEUE
    REQUEUE --> IN
    VERIFY --> ORDER
    ORDER --> QUEUE
    QUEUE -->|CopyHere MTP| MTP
    MON --> QUEUE
    QUEUE -->|success| INST
    QUEUE -->|failure| ISS
```

### Per-game pipeline

1. **Discover** — Each subfolder under `incoming` is one game job. All `.nsp` / `.xci` files are collected (recursive unless disabled).
2. **Classify** — Filename heuristics pick base (`[v0]`, `[base]`, largest file) and update (`[update]`, `[upd]`, version tags). Everything else is “remaining”.
3. **Verify (optional)** — Title IDs (16 hex chars in filenames) are checked against a cached **InstalledApplications.csv** from the Switch.
4. **Transfer** — One file at a time via Shell `CopyHere` to the DBI install folder (silent flags, no overwrite prompts).
5. **Wait intelligently** — For large files, poll the Explorer **Operation Status** window for % and time remaining. Small files use a short fallback timer.
6. **Confirm on Switch** — Optionally wait for DBI to consume/delete the staged file (configurable).
7. **Finalize** — Move or merge the game folder into `installed`. If the same game name already exists, files are **merged**, not duplicated with timestamps.

<p align="center">
  <img src="docs/assets/folders.png" alt="Incoming, queue, and installed folders" width="85%" />
</p>

### Title ID matching

Packages are matched using Nintendo **title IDs** embedded in filenames, for example:

```text
Borderlands 3 [0100F230145B6000][v0].nsp          → base
Borderlands 3 [0100F230145B6800][v65536].nsp      → update
Borderlands 3 [01009970122E500C][DLC].nsp         → DLC
```

Verification builds a set of installed IDs from CSV and skips or requeues only what is actually missing — so you do not re-send a 60 GB base when only a 50 MB DLC is absent.

<p align="center">
  <img src="docs/assets/verify.png" alt="Verification against Switch catalog" width="80%" />
</p>

---

## Prerequisites

| Requirement | Notes |
| --- | --- |
| **Windows 10/11** | Primary platform; MTP + Explorer automation |
| **Nintendo Switch** | With **DBI** and MTP / “SD Card install” exposed |
| **USB connection** | Switch connected; device visible as `Switch*` in Explorer |
| **Python 3.8+** | For setup wizard and config GUI |
| **PowerShell 5.1+** | For the transfer script |
| **HDD layout** | At minimum `incoming` and `installed` roots (names are yours) |

**macOS / Linux:** `switch_transfer_manager.py` works only if you have a **local mount path** to the install destination. DBI MTP is not guaranteed; treat as experimental.

---

## Quick start

### 1. Clone

```bash
git clone https://github.com/perlytiara/autoDBI.git
cd autoDBI
```

### 2. Configure paths

**Terminal wizard** (recommended first run):

```bash
python autodbi_setup_wizard.py
```

- Auto-detects common `_.INCOMING._` / `_.INSTALLED._` paths on Windows
- Type **`b`** at path prompts to open a folder picker

**GUI editor** (same `autodbi.config.json`):

```bash
python autodbi_config_gui.py
```

<p align="center">
  <img src="docs/assets/settings-ui.png" alt="Config GUI mockup" width="75%" />
  <br />
  <em>Config GUI — edit paths, timeouts, and behavior toggles with Browse buttons.</em>
</p>

Copy the example if you prefer manual edit:

```bash
copy autodbi.config.example.json autodbi.config.json
```

### 3. Connect Switch

1. Launch **DBI** on the Switch
2. Enable **MTP** / connect so **SD Card install** appears in Windows Explorer
3. Leave the Switch awake during transfers

### 4. Run

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1"
```

Default run: **verify Switch catalog → archive complete incoming games → requeue missing packages → process queue**.

<p align="center">
  <img src="docs/assets/terminal-preview.png" alt="Terminal progress mockup" width="80%" />
  <br />
  <em>Live logs: queue position, copy progress, verify results, and per-file status.</em>
</p>

---

## Folder layout

You choose folder names; only config paths matter. A typical layout:

```text
F:\SWITCH GAMES\
├── _.INCOMING._\          ← drop / requeue game folders here
│   ├── The Legend of Zelda BOTW\
│   │   ├── ... [base].nsp
│   │   ├── ... [update].nsp
│   │   └── DLC\
│   │       └── ... [dlc].nsp
│   └── Super Smash Bros. Ultimate\
│       └── Fighters\
│           └── ...(many small DLC).nsp
├── _.INSTALLED._\         ← autoDBI moves completed games here
└── _.issues._\            ← optional manual quarantine
```

**Ordering inside each game folder**

1. Base (`[v0]`, `[base]`, or largest archive)
2. Update (`[update]`, `[upd]`, high version number)
3. All other files (DLC, extras) — still one-at-a-time to the Switch

---

## Configuration

`autodbi.config.json` is created by the wizard and is **gitignored** (machine-specific).

| Key | Purpose | Default (example) |
| --- | --- | --- |
| `incoming` | Queue root | `E:\...\_.INCOMING._` |
| `installed` | Completed games root | `E:\...\_.INSTALLED._` |
| `switch_install` | MTP install path or `AUTO_DETECTED_BY_WINDOWS_SCRIPT` | auto |
| `poll_seconds` | Loop poll interval | `2` |
| `consume_timeout` | Max wait for DBI to consume file | `600` |
| `loop` | Keep watching incoming after idle | `false` |
| `no_wait_consume` | Do not wait for consume detection | `false` |
| `manual_confirm_each_file` | Press Enter between files | `false` |
| `use_mtp_observation` | Extra MTP polling | `false` |
| `disable_explorer_progress_monitor` | Disable copy-window polling | `false` |
| `no_recurse_packages` | Only top-level files per game folder | `false` |
| `skip_install_verification` | Skip CSV / title ID checks | `false` |
| `install_verify_timeout_seconds` | CSV pull / verify timeout | `180` |
| `small_package_fast_path_mb` | Files under this size use fast wait | `32` |
| `small_package_fallback_wait_seconds` | Wait when no progress window | `0.5` |
| `estimated_transfer_mbps` | Fallback ETA hint | `40` |
| `post_copy_buffer_seconds` | Cooldown after copy completes | `20` |
| `disable_auto_requeue_on_default` | Default run skips auto-requeue | `false` |
| `defer_install_verification` | Skip per-game polling; verify once at the end via CSV | `true` |
| `defer_verify_settle_seconds` | Wait before final CSV refresh so DBI can drain | `15` |
| `copy_stall_timeout_seconds` | Abort Explorer wait if no progress for this long | `600` |
| `filesystem_retry_count` | Retries for `device not ready` / transient IO errors | `6` |
| `filesystem_retry_delay_seconds` | Wait between filesystem retries | `5` |

See [`autodbi.config.example.json`](autodbi.config.example.json) for the full template.

---

## Commands

All modes go through `run_windows_from_config.ps1` unless you invoke the PowerShell script directly.

| Command | Behavior |
| --- | --- |
| **Default** | Verify Switch CSV → move fully-installed incoming games to installed → requeue missing → transfer remaining |
| **Verify only** | Pull CSV, report missing title IDs, no transfers |
| **Requeue missing** | Copy missing packages to incoming only |
| **Dry run** | Log actions without copying |

```powershell
# Default: verify, requeue missing, transfer
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1"

# Verify entire library
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1" -VerifyOnly

# Verify one game by folder name
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1" -VerifyOnly -VerifyGames "Borderlands 3"

# Requeue missing packages only (no transfer)
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1" -RequeueMissing

# Dry run
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1" -DryRun
```

**macOS / Linux (local path fallback):**

```bash
./run_macos_from_config.sh
# or
python3 ./switch_transfer_manager.py --config ./autodbi.config.json
```

---

## Verification and requeue

Before transferring, autoDBI can refresh **`InstalledApplications.csv`** from the Switch (via MTP) into a local cache, then compare every package’s title ID.

| Situation | Behavior |
| --- | --- |
| Title ID **on Switch** | Package skipped for install |
| Title ID **missing** | Listed in verify report; optional requeue copies **only that file** into incoming |
| Base already installed, DLC missing | Only DLC files requeued — not the full game folder |
| Duplicate `GameName__timestamp` in installed | Merge logic prefers canonical folder names |

Example verify output (conceptual):

```text
[verify] Borderlands 3 — missing: 01009970122E500C (Director's Cut DLC)
[verify] Super Smash Bros. Ultimate — missing: 12 fighter DLC IDs
[requeue] copied 1 file → incoming\Borderlands 3\
```

---

## Platform notes

| OS | Script | MTP / DBI |
| --- | --- | --- |
| **Windows** | `switch_dbi_mtp_transfer.ps1` | Fully supported (Shell COM + Explorer monitor) |
| **macOS** | `switch_transfer_manager.py` | Needs mounted path; DBI MTP varies |
| **Linux** | `switch_transfer_manager.py` | Same as macOS |

If you improve macOS MTP support, document tested OS version, cable, and tools in your PR.

---

## Troubleshooting

| Problem | Try this |
| --- | --- |
| Per-game verify takes 30–100s+ | Deferred verify is on by default — verifies all games once at the end via CSV. Disable with `defer_install_verification: false` only if you want the old per-game polling |
| Copy hangs after `[copy]` | Ensure Explorer copy dialog is not blocked; or set `disable_explorer_progress_monitor` to `true` |
| `[warn] copy appears stalled` | DBI's MTP buffer is full from prior items, or USB HDD spun down. Wait, or restart DBI and rerun (it will requeue only missing packages) |
| `Get-ChildItem : The device is not ready` | USB HDD is asleep / unmounted. Script now retries automatically; if it still fails, disable USB selective suspend (`powercfg /change disk-timeout-ac 0`) or use a powered USB hub |
| MTP path not found | Reconnect USB, reopen DBI MTP, confirm `Switch*` and `*SD Card install*` in Explorer |
| Full game re-sent when only DLC missing | Run `-VerifyOnly` first; ensure CSV is current; check title IDs in filenames |
| `GameName__timestamp` folders | Update to latest script (merge on install); manually merge duplicates once |
| Tiny DLC very slow | Lower `small_package_fast_path_mb` or `small_package_fallback_wait_seconds` |
| Consume detection unreliable | `no_wait_consume: true` or `manual_confirm_each_file: true` |
| CSV replace popup | Fixed in recent builds — unique temp folder per pull |

**Safe path test:**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1" -DryRun
```

---

## Project structure

```text
autoDBI/
├── docs/assets/              # README images (banner, workflow, UI art)
├── switch_dbi_mtp_transfer.ps1   # Windows MTP transfer engine
├── run_windows_from_config.ps1   # Config loader + mode switches
├── switch_transfer_manager.py    # macOS/Linux local-path manager
├── run_macos_from_config.sh
├── autodbi_setup_wizard.py
├── autodbi_config_gui.py
├── autodbi.config.example.json
└── LICENSE
```

---

## Contributing

Pull requests welcome — especially:

- macOS/Linux MTP documentation and tested setups
- Clearer progress UI / log compaction
- Edge cases for multi-part archives and unusual naming

Please keep commits focused and include repro steps for transfer bugs.

---

## License

[MIT](LICENSE) — Copyright (c) perlytiara and contributors.

---

<p align="center">
  <img src="docs/assets/logo.png" alt="autoDBI" width="64" />
  <br />
  <strong>Drop games in incoming. Let autoDBI handle the rest.</strong>
</p>
