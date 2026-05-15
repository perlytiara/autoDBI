# autoDBI

Queue-based game package transfer helper for DBI workflows.

> Legal notice: use this project only for content you are legally allowed to install (for example, your own backups/homebrew).

## What this does

- Processes game folders from `incoming` to `installed`
- Transfers files sequentially (base -> update -> remaining files)
- Provides progress logs and queue status
- Supports user-specific folder names and paths via setup wizard
- Includes Windows-focused MTP automation and a cross-platform local-path fallback

## Platform support

- `Windows`: primary and recommended path (`switch_dbi_mtp_transfer.ps1`) for DBI MTP workflows
- `macOS`: experimental fallback (`switch_transfer_manager.py`) only when you have a usable mount path to the Switch install destination
- `Linux`: same as macOS fallback path (local mount required)

macOS and Linux do **not** have guaranteed DBI MTP compatibility out of the box. You may need third-party MTP tooling or drivers and your setup may still vary by OS version.

## Quick start

### 1) Clone repo

```bash
git clone https://github.com/perlytiara/autoDBI.git
cd autoDBI
```

### 2) Run setup wizard

```bash
python autodbi_setup_wizard.py
```

This creates `autodbi.config.json` with your paths and transfer behavior.

### 3) Run transfer

- Windows (DBI MTP focused):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\run_windows_from_config.ps1"
```

- macOS/Linux (local mount fallback):

```bash
python3 ./switch_transfer_manager.py --config ./autodbi.config.json
```

## Folder layout expectations

You can use your own folder names. The scripts only need paths from config.

Typical source layout:

```text
<hdd-root>/
  _.INCOMING._/
    Game A/
      Game A [base].nsp
      Game A [update].nsp
      Game A [dlc1].nsp
  _.INSTALLED._/
```

Behavior:

- Script reads each game folder in `incoming`
- Orders files as base -> update -> remaining
- Transfers one file at a time
- Moves completed game folder to `installed`

## Wizard config keys

The wizard writes:

- `incoming`
- `installed`
- `switch_install`
- `poll_seconds`
- `consume_timeout`
- `loop`
- `no_wait_consume`
- `manual_confirm_each_file`
- `use_mtp_observation`
- `disable_explorer_progress_monitor`
- `estimated_transfer_mbps`
- `post_copy_buffer_seconds`

You can edit `autodbi.config.json` manually any time.

## Scripts

- `switch_dbi_mtp_transfer.ps1`: Windows DBI/MTP transfer script
- `run_windows_from_config.ps1`: wrapper to run Windows script from JSON config
- `switch_transfer_manager.py`: cross-platform local-path transfer manager
- `run_macos_from_config.sh`: helper wrapper for macOS/Linux
- `autodbi_setup_wizard.py`: interactive setup wizard

## Workflow diagram

```mermaid
flowchart LR
    A[HDD Incoming Folder] --> B[autoDBI Queue]
    B --> C[Switch DBI Install]
    C --> D[HDD Installed Folder]
```

## Troubleshooting

- If Windows MTP is unstable, enable `manual_confirm_each_file` in config.
- If Explorer progress windows are not detectable, set `disable_explorer_progress_monitor` to `true`.
- If consume/delete detection is unreliable, set `no_wait_consume` to `true` and use manual confirmation.
- Run dry mode first when testing path changes:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\switch_dbi_mtp_transfer.ps1" -DryRun
```

## Contributing

- PRs are welcome.
- If you improve macOS MTP support, please document tested hardware, drivers, and exact OS version in your PR.
