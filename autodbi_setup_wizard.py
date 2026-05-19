#!/usr/bin/env python3
"""
Interactive setup wizard for autoDBI.

Creates autodbi.config.json with user-specific paths and options.
"""

from __future__ import annotations

import json
import platform
from pathlib import Path
from typing import Any

try:
    import tkinter as tk
    from tkinter import filedialog
except Exception:
    tk = None
    filedialog = None


DEFAULTS: dict[str, Any] = {
    "incoming": r"F:\SWITCH GAMES\_.INCOMING._",
    "installed": r"F:\SWITCH GAMES\_.INSTALLED._",
    "switch_install": "AUTO_DETECTED_BY_WINDOWS_SCRIPT",
    "poll_seconds": 2.0,
    "consume_timeout": 600.0,
    "loop": False,
    "no_wait_consume": False,
    "manual_confirm_each_file": False,
    "use_mtp_observation": False,
    "disable_explorer_progress_monitor": False,
    "no_recurse_packages": False,
    "skip_install_verification": False,
    "install_verify_timeout_seconds": 180,
    "small_package_fast_path_mb": 32,
    "small_package_fallback_wait_seconds": 0.5,
    "estimated_transfer_mbps": 40,
    "post_copy_buffer_seconds": 20,
}


def load_existing_config() -> dict[str, Any]:
    path = Path.cwd() / "autodbi.config.json"
    if not path.exists():
        return dict(DEFAULTS)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            merged = dict(DEFAULTS)
            merged.update(data)
            return merged
    except (json.JSONDecodeError, OSError):
        pass
    return dict(DEFAULTS)


def prompt_text(label: str, default: str) -> str:
    value = input(f"{label} [{default}]: ").strip()
    return value or default


def browse_directory(initial: str | None = None) -> str | None:
    if tk is None or filedialog is None:
        print("Browse popup unavailable (tkinter not available).")
        return None
    root = tk.Tk()
    root.withdraw()
    root.attributes("-topmost", True)
    selected = filedialog.askdirectory(initialdir=initial or str(Path.home()))
    root.destroy()
    if not selected:
        return None
    return selected


def prompt_path_with_browse(label: str, default: str) -> str:
    while True:
        raw = input(f"{label} [{default}] (type 'b' to browse): ").strip()
        if not raw:
            return default
        if raw.lower() in {"b", "browse"}:
            selected = browse_directory(default)
            if selected:
                print(f"Selected: {selected}")
                return selected
            print("No folder selected, try again.")
            continue
        return raw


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


def pick_index(label: str, max_index: int) -> int:
    while True:
        raw = input(f"{label} [1-{max_index}]: ").strip()
        try:
            idx = int(raw)
        except ValueError:
            print("Please enter a number.")
            continue
        if 1 <= idx <= max_index:
            return idx
        print("Out of range.")


def list_windows_drive_roots() -> list[Path]:
    roots: list[Path] = []
    for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ":
        root = Path(f"{letter}:\\")
        if root.exists():
            roots.append(root)
    return roots


def detect_windows_game_layouts() -> list[tuple[Path, Path, Path]]:
    candidates: list[tuple[Path, Path, Path]] = []
    for drive in list_windows_drive_roots():
        try:
            for child in drive.iterdir():
                if not child.is_dir():
                    continue
                incoming = child / "_.INCOMING._"
                installed = child / "_.INSTALLED._"
                if incoming.exists() and installed.exists():
                    candidates.append((incoming, installed, child))
        except PermissionError:
            continue
    return candidates


def choose_paths_windows() -> tuple[str, str]:
    detected = detect_windows_game_layouts()
    if detected:
        print("Detected game roots:")
        for i, (incoming, installed, root) in enumerate(detected, start=1):
            print(f"  {i}. {root} | in: {incoming.name} | out: {installed.name}")
        print(f"  {len(detected)+1}. Browse incoming/installed in Explorer")
        print(f"  {len(detected)+2}. Custom path mode")

        choice = pick_index("Choose layout option", len(detected) + 2)
        if choice <= len(detected):
            incoming, installed, _ = detected[choice - 1]
            return str(incoming), str(installed)
        if choice == len(detected) + 1:
            incoming = prompt_path_with_browse("Incoming folder", r"F:\SWITCH GAMES\_.INCOMING._")
            installed = prompt_path_with_browse("Installed folder", r"F:\SWITCH GAMES\_.INSTALLED._")
            return incoming, installed

    print("Custom path mode:")
    drives = list_windows_drive_roots()
    if drives:
        print("Available drives:")
        for i, drive in enumerate(drives, start=1):
            print(f"  {i}. {drive}")
        print(f"  {len(drives)+1}. Browse base game folder in Explorer")
        print(f"  {len(drives)+2}. Enter full paths manually")
        choice = pick_index("Choose drive option", len(drives) + 2)
        if choice <= len(drives):
            selected = drives[choice - 1]
            base = prompt_text(
                "Base game folder on selected drive (example: SWITCH GAMES)",
                "SWITCH GAMES",
            )
            base_path = selected / base
            return str(base_path / "_.INCOMING._"), str(base_path / "_.INSTALLED._")
        if choice == len(drives) + 1:
            base = browse_directory(r"F:\\")
            if base:
                base_path = Path(base)
                return str(base_path / "_.INCOMING._"), str(base_path / "_.INSTALLED._")

    incoming = prompt_path_with_browse("Incoming folder", r"F:\SWITCH GAMES\_.INCOMING._")
    installed = prompt_path_with_browse("Installed folder", r"F:\SWITCH GAMES\_.INSTALLED._")
    return incoming, installed


def choose_paths_non_windows() -> tuple[str, str]:
    incoming = prompt_path_with_browse("Incoming folder", "/Volumes/SWITCH_GAMES/_.INCOMING._")
    installed = prompt_path_with_browse("Installed folder", "/Volumes/SWITCH_GAMES/_.INSTALLED._")
    return incoming, installed


def main() -> int:
    print("=== autoDBI Setup Wizard ===")
    print("Use this only with legal backups/homebrew you are allowed to install.")
    print("")

    is_windows = platform.system().lower().startswith("win")
    defaults = load_existing_config()

    if is_windows:
        incoming, installed = choose_paths_windows()
        switch_install = "AUTO_DETECTED_BY_WINDOWS_SCRIPT"
        print("")
        print("Switch install path set to AUTO_DETECTED_BY_WINDOWS_SCRIPT.")
        print("Windows MTP script auto-detects Switch and SD Card install folder.")
    else:
        incoming, installed = choose_paths_non_windows()
        switch_install = prompt_path_with_browse(
            "Switch install destination path",
            str(defaults.get("switch_install") or "/Volumes/SWITCH_MTP/SD Card install"),
        )

    poll_seconds = prompt_float("Poll seconds", float(defaults["poll_seconds"]))
    consume_timeout = prompt_float("Consume timeout seconds", float(defaults["consume_timeout"]))
    loop_mode = prompt_bool("Loop mode (watch incoming continuously)", bool(defaults["loop"]))
    no_wait_consume = prompt_bool("Skip consume wait", bool(defaults["no_wait_consume"]))

    manual_confirm_each_file = prompt_bool(
        "Windows: manual confirm each file", bool(defaults["manual_confirm_each_file"])
    )
    use_mtp_observation = prompt_bool(
        "Windows: use MTP item observation", bool(defaults["use_mtp_observation"])
    )
    explorer_monitor = prompt_bool(
        "Windows: monitor Explorer copy progress", not bool(defaults["disable_explorer_progress_monitor"])
    )
    recurse_packages = prompt_bool(
        "Windows: scan game folders recursively for NSP/XCI", not bool(defaults["no_recurse_packages"])
    )
    install_verify = prompt_bool(
        "Windows: verify Installed games before moving folder", not bool(defaults["skip_install_verification"])
    )
    install_verify_timeout = prompt_int(
        "Windows: install verify timeout seconds", int(defaults["install_verify_timeout_seconds"])
    )
    small_mb = prompt_int(
        "Windows: small package fast-path MB", int(defaults["small_package_fast_path_mb"])
    )
    small_wait = prompt_float(
        "Windows: small package fallback wait seconds", float(defaults["small_package_fallback_wait_seconds"])
    )
    estimated_mbps = prompt_int("Windows: estimated transfer Mbps (fallback)", int(defaults["estimated_transfer_mbps"]))
    post_copy_buffer = prompt_int(
        "Windows: post-copy buffer seconds (fallback)", int(defaults["post_copy_buffer_seconds"])
    )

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
        "no_recurse_packages": not recurse_packages,
        "skip_install_verification": not install_verify,
        "install_verify_timeout_seconds": install_verify_timeout,
        "small_package_fast_path_mb": small_mb,
        "small_package_fallback_wait_seconds": small_wait,
        "estimated_transfer_mbps": estimated_mbps,
        "post_copy_buffer_seconds": post_copy_buffer,
    }

    output_path = Path.cwd() / "autodbi.config.json"
    output_path.write_text(json.dumps(config, indent=2), encoding="utf-8")

    print("")
    print(f"Config saved: {output_path}")
    print("")
    print("Suggested commands:")
    print("  Windows (recommended):")
    print('    powershell -NoProfile -ExecutionPolicy Bypass -File ".\\run_windows_from_config.ps1"')
    print("  Cross-platform local-path script:")
    print('    python ".\\switch_transfer_manager.py" --config "./autodbi.config.json"')
    print("")
    print("Edit autodbi.config.json any time to fine-tune settings.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
