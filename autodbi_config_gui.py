#!/usr/bin/env python3
from __future__ import annotations

import json
from pathlib import Path
import tkinter as tk
from tkinter import filedialog, messagebox


CONFIG_PATH = Path.cwd() / "autodbi.config.json"

DEFAULTS = {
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


def load_config() -> dict:
    if not CONFIG_PATH.exists():
        return dict(DEFAULTS)
    try:
        data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            merged = dict(DEFAULTS)
            merged.update(data)
            return merged
    except json.JSONDecodeError:
        pass
    return dict(DEFAULTS)


class App(tk.Tk):
    def __init__(self) -> None:
        super().__init__()
        self.title("autoDBI Config")
        self.geometry("820x700")
        self.resizable(True, True)
        self.config_data = load_config()

        self.entries: dict[str, tk.Entry] = {}
        self.bools: dict[str, tk.BooleanVar] = {}

        self._build_ui()
        self._load_values()

    def _build_ui(self) -> None:
        frame = tk.Frame(self)
        frame.pack(fill=tk.BOTH, expand=True, padx=12, pady=12)

        row = 0
        tk.Label(frame, text="Paths", font=("Segoe UI", 11, "bold")).grid(row=row, column=0, sticky="w", pady=(0, 6))
        row += 1

        self._add_path_row(frame, row, "incoming", "Incoming folder")
        row += 1
        self._add_path_row(frame, row, "installed", "Installed folder")
        row += 1
        self._add_text_row(frame, row, "switch_install", "Switch install path")
        row += 1

        tk.Label(frame, text="Transfer Settings", font=("Segoe UI", 11, "bold")).grid(row=row, column=0, sticky="w", pady=(12, 6))
        row += 1

        for key, label in [
            ("poll_seconds", "Poll seconds"),
            ("consume_timeout", "Consume timeout seconds"),
            ("install_verify_timeout_seconds", "Install verify timeout seconds"),
            ("small_package_fast_path_mb", "Small package fast-path MB"),
            ("small_package_fallback_wait_seconds", "Small package fallback wait seconds"),
            ("estimated_transfer_mbps", "Estimated transfer Mbps"),
            ("post_copy_buffer_seconds", "Post-copy buffer seconds"),
        ]:
            self._add_text_row(frame, row, key, label)
            row += 1

        tk.Label(frame, text="Modes", font=("Segoe UI", 11, "bold")).grid(row=row, column=0, sticky="w", pady=(12, 6))
        row += 1

        for key, label in [
            ("loop", "Loop mode"),
            ("no_wait_consume", "Skip consume wait"),
            ("manual_confirm_each_file", "Manual confirm each file"),
            ("use_mtp_observation", "Use MTP observation"),
            ("disable_explorer_progress_monitor", "Disable Explorer progress monitor"),
            ("no_recurse_packages", "Disable recursive package scan"),
            ("skip_install_verification", "Skip install verification"),
        ]:
            var = tk.BooleanVar()
            self.bools[key] = var
            tk.Checkbutton(frame, text=label, variable=var).grid(row=row, column=0, columnspan=3, sticky="w")
            row += 1

        btn_row = tk.Frame(frame)
        btn_row.grid(row=row, column=0, columnspan=3, sticky="we", pady=(18, 0))
        tk.Button(btn_row, text="Save Config", width=16, command=self.save).pack(side=tk.LEFT)
        tk.Button(btn_row, text="Reload", width=12, command=self.reload).pack(side=tk.LEFT, padx=(8, 0))
        tk.Button(btn_row, text="Exit", width=12, command=self.destroy).pack(side=tk.RIGHT)

        frame.grid_columnconfigure(1, weight=1)

    def _add_text_row(self, parent: tk.Widget, row: int, key: str, label: str) -> None:
        tk.Label(parent, text=label).grid(row=row, column=0, sticky="w", padx=(0, 8), pady=3)
        ent = tk.Entry(parent)
        ent.grid(row=row, column=1, sticky="we", pady=3)
        self.entries[key] = ent

    def _add_path_row(self, parent: tk.Widget, row: int, key: str, label: str) -> None:
        self._add_text_row(parent, row, key, label)
        tk.Button(parent, text="Browse", command=lambda k=key: self.browse(k)).grid(row=row, column=2, padx=(8, 0), pady=3)

    def _load_values(self) -> None:
        for key, ent in self.entries.items():
            ent.delete(0, tk.END)
            ent.insert(0, str(self.config_data.get(key, DEFAULTS.get(key, ""))))
        for key, var in self.bools.items():
            var.set(bool(self.config_data.get(key, DEFAULTS.get(key, False))))

    def _parse_number(self, key: str, value: str):
        if key in {"poll_seconds", "consume_timeout", "small_package_fallback_wait_seconds"}:
            return float(value)
        if key in {"install_verify_timeout_seconds", "small_package_fast_path_mb", "estimated_transfer_mbps", "post_copy_buffer_seconds"}:
            return int(float(value))
        return value

    def browse(self, key: str) -> None:
        initial = self.entries[key].get().strip() or str(Path.home())
        selected = filedialog.askdirectory(initialdir=initial)
        if selected:
            self.entries[key].delete(0, tk.END)
            self.entries[key].insert(0, selected)

    def save(self) -> None:
        out = dict(DEFAULTS)
        for key, ent in self.entries.items():
            text = ent.get().strip()
            try:
                out[key] = self._parse_number(key, text)
            except ValueError:
                messagebox.showerror("Invalid value", f"Invalid numeric value for '{key}': {text}")
                return
        for key, var in self.bools.items():
            out[key] = bool(var.get())
        CONFIG_PATH.write_text(json.dumps(out, indent=2), encoding="utf-8")
        messagebox.showinfo("Saved", f"Config saved to:\n{CONFIG_PATH}")

    def reload(self) -> None:
        self.config_data = load_config()
        self._load_values()


if __name__ == "__main__":
    app = App()
    app.mainloop()
