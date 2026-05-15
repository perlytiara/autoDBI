#!/usr/bin/env python3
"""
Sequential Switch transfer manager for DBI-style workflows.

Use this only for content you are legally allowed to transfer.
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
import time
from pathlib import Path
from typing import Iterable, List, Sequence


GAME_EXTENSIONS = {".nsp", ".nsz", ".xci", ".xcz"}
BASE_MARKERS = ("base", "[base]", "(base)", " v0", "_v0", "-v0")
UPDATE_MARKERS = ("update", "[update]", "(update)", "patch", "upd", "[upd]", "(upd)")


def log(message: str) -> None:
    print(message, flush=True)


def wait_for_path(path: Path, label: str, poll_seconds: float) -> None:
    while not path.exists():
        log(f"[wait] {label} not found at: {path}")
        time.sleep(poll_seconds)
    log(f"[ok] {label} detected: {path}")


def format_bytes(num: float) -> str:
    units = ("B", "KB", "MB", "GB", "TB")
    value = float(num)
    for unit in units:
        if value < 1024 or unit == units[-1]:
            return f"{value:.1f} {unit}"
        value /= 1024
    return f"{num:.1f} B"


def is_game_file(path: Path) -> bool:
    return path.is_file() and path.suffix.lower() in GAME_EXTENSIONS


def classify_files(files: Sequence[Path]) -> List[Path]:
    if not files:
        return []

    base_candidates: List[Path] = []
    update_candidates: List[Path] = []
    dlc_candidates: List[Path] = []

    for file_path in files:
        name = file_path.name.lower()
        if any(marker in name for marker in UPDATE_MARKERS):
            update_candidates.append(file_path)
        elif any(marker in name for marker in BASE_MARKERS):
            base_candidates.append(file_path)
        else:
            dlc_candidates.append(file_path)

    if not base_candidates:
        # Fallback: base is usually the largest package.
        largest = max(files, key=lambda p: p.stat().st_size)
        base_candidates = [largest]
        if largest in update_candidates:
            update_candidates.remove(largest)
        if largest in dlc_candidates:
            dlc_candidates.remove(largest)

    base_file = max(base_candidates, key=lambda p: p.stat().st_size)
    update_file = max(update_candidates, key=lambda p: p.stat().st_size) if update_candidates else None

    ordered: List[Path] = [base_file]
    if update_file and update_file != base_file:
        ordered.append(update_file)

    remaining = [p for p in files if p not in ordered]
    remaining_sorted = sorted(remaining, key=lambda p: p.name.lower())
    ordered.extend(remaining_sorted)

    return ordered


def copy_with_progress(src: Path, dst: Path, chunk_size: int = 8 * 1024 * 1024) -> None:
    total = src.stat().st_size
    copied = 0
    start = time.time()

    with src.open("rb") as rf, dst.open("wb") as wf:
        while True:
            chunk = rf.read(chunk_size)
            if not chunk:
                break
            wf.write(chunk)
            copied += len(chunk)
            percent = (copied / total) * 100 if total else 100.0
            elapsed = max(time.time() - start, 0.001)
            speed = copied / elapsed
            print(
                f"\r    {percent:6.2f}%  {format_bytes(copied)} / {format_bytes(total)}"
                f"  ({format_bytes(speed)}/s)",
                end="",
                flush=True,
            )
    print("")

    dst_size = dst.stat().st_size
    if dst_size != total:
        raise RuntimeError(f"Size mismatch after copy: {src.name} ({dst_size} != {total})")


def wait_for_switch_consume(dest_file: Path, timeout_seconds: float, poll_seconds: float) -> bool:
    started = time.time()
    while time.time() - started < timeout_seconds:
        if not dest_file.exists():
            return True
        time.sleep(poll_seconds)
    return not dest_file.exists()


def find_game_dirs(incoming_root: Path) -> List[Path]:
    return sorted([p for p in incoming_root.iterdir() if p.is_dir()], key=lambda p: p.name.lower())


def find_game_files(game_dir: Path) -> List[Path]:
    return sorted([p for p in game_dir.iterdir() if is_game_file(p)], key=lambda p: p.name.lower())


def ensure_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)


def move_to_installed(game_dir: Path, installed_root: Path, dry_run: bool) -> None:
    ensure_dir(installed_root)
    target = installed_root / game_dir.name
    if target.exists():
        timestamp = int(time.time())
        target = installed_root / f"{game_dir.name}__{timestamp}"

    if dry_run:
        log(f"[dry-run] would move '{game_dir}' -> '{target}'")
        return

    shutil.move(str(game_dir), str(target))
    log(f"[done] moved folder to installed: {target}")


def process_game_folder(
    game_dir: Path,
    switch_install_dir: Path,
    installed_root: Path,
    poll_seconds: float,
    wait_consume: bool,
    consume_timeout: float,
    dry_run: bool,
) -> None:
    files = find_game_files(game_dir)
    if not files:
        log(f"[skip] no game packages in: {game_dir}")
        move_to_installed(game_dir, installed_root, dry_run)
        return

    plan = classify_files(files)

    log(f"[plan] {game_dir.name}")
    for i, file_path in enumerate(plan, start=1):
        log(f"  {i}. {file_path.name} ({format_bytes(file_path.stat().st_size)})")

    for i, src_file in enumerate(plan, start=1):
        wait_for_path(switch_install_dir, "Switch install path", poll_seconds)
        dst_file = switch_install_dir / src_file.name

        if dry_run:
            log(f"[dry-run] would transfer {i}/{len(plan)}: {src_file.name} -> {dst_file}")
            continue

        log(f"[copy] {i}/{len(plan)} {src_file.name}")
        copy_with_progress(src_file, dst_file)
        log(f"[ok] copied: {src_file.name}")

        if wait_consume:
            log("[wait] waiting for DBI/device to consume the transferred file...")
            consumed = wait_for_switch_consume(
                dest_file=dst_file,
                timeout_seconds=consume_timeout,
                poll_seconds=poll_seconds,
            )
            if consumed:
                log("[ok] file consumed by device")
            else:
                log(
                    "[warn] consume timeout reached; file still exists on destination."
                    " Continuing anyway."
                )

    move_to_installed(game_dir, installed_root, dry_run)


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Sequential transfer manager: incoming game folders are processed one-by-one, "
            "files are ordered base->update->DLC, and completed folders move to installed."
        )
    )
    parser.add_argument(
        "--config",
        help="Optional JSON config file generated by setup wizard.",
    )
    parser.add_argument(
        "--incoming",
        required=False,
        help="Path to source incoming folder (contains one subfolder per game).",
    )
    parser.add_argument(
        "--installed",
        required=False,
        help="Path to source installed folder (completed game folders are moved here).",
    )
    parser.add_argument(
        "--switch-install",
        required=False,
        help="Path on connected Switch MTP mount where DBI watches for installs.",
    )
    parser.add_argument(
        "--poll-seconds",
        type=float,
        default=None,
        help="Polling interval for device/path checks. Default: 2.0",
    )
    parser.add_argument(
        "--consume-timeout",
        type=float,
        default=None,
        help="Seconds to wait for destination file to disappear after copy. Default: 600",
    )
    parser.add_argument(
        "--no-wait-consume",
        action="store_true",
        help="Do not wait for destination file to be consumed/deleted before next file.",
    )
    parser.add_argument(
        "--loop",
        action="store_true",
        help="Keep monitoring incoming for new game folders after queue completes.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show plan without copying/moving files.",
    )
    return parser.parse_args(list(argv))


def load_config(path: str | None) -> dict:
    if not path:
        return {}
    config_path = Path(path).expanduser()
    if not config_path.exists():
        raise FileNotFoundError(f"Config not found: {config_path}")
    with config_path.open("r", encoding="utf-8") as rf:
        data = json.load(rf)
    if not isinstance(data, dict):
        raise ValueError("Config JSON must be an object.")
    return data


def resolve_setting(cli_value, config: dict, key: str, required: bool = False):
    value = cli_value if cli_value is not None else config.get(key)
    if required and (value is None or value == ""):
        raise ValueError(f"Missing required setting: {key}. Provide CLI arg or --config.")
    return value


def main(argv: Iterable[str]) -> int:
    args = parse_args(argv)
    config = load_config(args.config)

    incoming_setting = resolve_setting(args.incoming, config, "incoming", required=True)
    installed_setting = resolve_setting(args.installed, config, "installed", required=True)
    switch_setting = resolve_setting(args.switch_install, config, "switch_install", required=True)

    poll_seconds = float(resolve_setting(args.poll_seconds, config, "poll_seconds") or 2.0)
    consume_timeout = float(resolve_setting(args.consume_timeout, config, "consume_timeout") or 600.0)
    loop_mode = bool(args.loop or bool(config.get("loop", False)))
    wait_consume = not (args.no_wait_consume or bool(config.get("no_wait_consume", False)))

    incoming_root = Path(incoming_setting).expanduser()
    installed_root = Path(installed_setting).expanduser()
    switch_install_dir = Path(switch_setting).expanduser()

    wait_for_path(incoming_root, "incoming folder", poll_seconds)
    wait_for_path(installed_root, "installed folder", poll_seconds)
    wait_for_path(switch_install_dir, "Switch install path", poll_seconds)

    log("[start] transfer manager started")
    log(f"  incoming: {incoming_root}")
    log(f"  installed: {installed_root}")
    log(f"  switch install: {switch_install_dir}")
    log(f"  wait consume: {wait_consume}")
    log(f"  loop mode: {loop_mode}")
    log(f"  dry-run: {args.dry_run}")

    try:
        while True:
            game_dirs = find_game_dirs(incoming_root)
            if not game_dirs:
                if loop_mode:
                    log("[idle] no game folders in incoming; waiting...")
                    time.sleep(poll_seconds)
                    continue
                log("[done] queue complete")
                return 0

            total = len(game_dirs)
            for idx, game_dir in enumerate(game_dirs, start=1):
                log("")
                log(f"[game] {idx}/{total} -> {game_dir.name}")
                process_game_folder(
                    game_dir=game_dir,
                    switch_install_dir=switch_install_dir,
                    installed_root=installed_root,
                    poll_seconds=poll_seconds,
                    wait_consume=wait_consume,
                    consume_timeout=consume_timeout,
                    dry_run=args.dry_run,
                )

            if not loop_mode:
                log("[done] queue complete")
                return 0

    except KeyboardInterrupt:
        log("\n[stop] interrupted by user")
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
