#!/usr/bin/env python3
"""
Interactive setup wizard for autoDBI.

Creates autodbi.config.json with user-specific paths and options.
"""

from __future__ import annotations

import json
import platform
from pathlib import Path


def prompt_text(label: str, default: str) -> str:
    value = input(f"{label} [{default}]: ").strip()
    return value or default


def prompt_bool(label: str, default: bool) -> bool:
    default_text = "Y/n" if default else "y/N"
    value = input(f"{label} ({default_text}): ").strip().lower()
    if not value:
        return default
    return value in {"y", "yes", "true", "1"}


def prompt_float(label: str, default: float) -> float:
    while True:
        value = input(f"{label} [{default}]: ").strip()
        if not value:
            return default
        try:
            return float(value)
        except ValueError:
            print("Please enter a valid number.")


def prompt_int(label: str, default: int) -> int:
    while True:
        value = input(f"{label} [{default}]: ").strip()
        if not value:
            return default
        try:
            return int(value)
        except ValueError:
            print("Please enter a valid integer.")


def main() -> int:
    print("=== autoDBI Setup Wizard ===")
    print("Use this only with legal backups/homebrew you are allowed to install.")
    print("")

    is_windows = platform.system().lower().startswith("win")
    default_incoming = r"E:\SWITCH GAMES\_.INCOMING._" if is_windows else "/Volumes/SWITCH_GAMES/_.INCOMING._"
    default_installed = r"E:\SWITCH GAMES\_.INSTALLED._" if is_windows else "/Volumes/SWITCH_GAMES/_.INSTALLED._"
    default_switch = (
        r"E:\SwitchInstallMount"
        if is_windows
        else "/Volumes/SWITCH_MTP/SD Card install"
    )

    incoming = prompt_text("Incoming folder", default_incoming)
    installed = prompt_text("Installed folder", default_installed)
    switch_install = prompt_text("Switch install destination path", default_switch)
    poll_seconds = prompt_float("Poll seconds", 2.0)
    consume_timeout = prompt_float("Consume timeout seconds", 600.0)
    loop_mode = prompt_bool("Loop mode (watch incoming continuously)", False)
    no_wait_consume = prompt_bool("Skip consume wait", False)

    # Windows-only settings for MTP script.
    manual_confirm_each_file = prompt_bool("Windows: manual confirm each file", False)
    use_mtp_observation = prompt_bool("Windows: use MTP item observation", False)
    explorer_monitor = prompt_bool("Windows: monitor Explorer copy progress", True)
    estimated_mbps = prompt_int("Windows: estimated transfer Mbps (fallback)", 40)
    post_copy_buffer = prompt_int("Windows: post-copy buffer seconds (fallback)", 20)

    config = {
        "incoming": incoming,
        "installed": installed,
        "switch_install": switch_install,
        "poll_seconds": poll_seconds,
        "consume_timeout": consume_timeout,
        "loop": loop_mode,
        "no_wait_consume": no_wait_consume,
        "manual_confirm_each_file": manual_confirm_each_file,
        "use_mtp_observation": use_mtp_observation,
        "disable_explorer_progress_monitor": not explorer_monitor,
        "estimated_transfer_mbps": estimated_mbps,
        "post_copy_buffer_seconds": post_copy_buffer,
    }

    output_path = Path.cwd() / "autodbi.config.json"
    output_path.write_text(json.dumps(config, indent=2), encoding="utf-8")

    print("")
    print(f"Config saved: {output_path}")
    print("")
    print("Suggested commands:")
    print("  Windows (DBI MTP script):")
    print(
        "    powershell -NoProfile -ExecutionPolicy Bypass "
        '-File ".\\switch_dbi_mtp_transfer.ps1" '
        '-IncomingRoot "<incoming>" -InstalledRoot "<installed>"'
    )
    print("  Cross-platform local-path script:")
    print('    python ".\\switch_transfer_manager.py" --config "./autodbi.config.json"')
    print("")
    print("Edit autodbi.config.json any time to fine-tune settings.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
