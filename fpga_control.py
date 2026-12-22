#!/usr/bin/env python3
"""Tk control panel for the QCS_server_v2 FPGA image."""
from __future__ import annotations

import fcntl
import json
from pathlib import Path
import queue
import subprocess
import sys
import threading
import tempfile
import time
import tkinter as tk
from tkinter import messagebox, ttk


ROOT = Path(__file__).resolve().parent
PACKAGE = ROOT / "server_fpga" / "QCS_server_v2"
PCIE_CLIENT = PACKAGE / "pcie_control.py"
PULSE_TCL = PACKAGE / "scripts" / "pulse_control.tcl"
PROBES = PACKAGE / "artifacts" / "QCS_server_v2.ltx"
DEFAULT_VIVADO = "/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado"
DEFAULT_HW_SERVER = "TCP:localhost:3121"
DEFAULT_TARGET = "*210249AE83E1*"
XDMA_DEVICE = "/dev/xdma0_user"
PULSE_MULTIPLIERS = (1, 2, 3, 4, 5, 6, 8, 10, 12)
SERIAL_BITS_PER_REFERENCE = 120


def decode_pulse_status(value: int) -> dict:
    if value >> 96 != 0x50554C31 or (value >> 64) & 0xFFFFFFFF != SERIAL_BITS_PER_REFERENCE:
        raise RuntimeError("Pulse VIO signature or serializer ratio does not match QCS_server_v2")
    multiplier = (value >> 56) & 0xFF
    width = (value >> 48) & 0xFF
    period = (value >> 40) & 0xFF
    if multiplier not in PULSE_MULTIPLIERS:
        raise RuntimeError(f"Unexpected applied pump multiplier: {multiplier}")
    return {
        "multiplier": multiplier,
        "width_bits": width,
        "period_bits": period,
        "frequency_hz": 10_000_000 * multiplier,
        "pulse_width_ns": 100.0 * width / SERIAL_BITS_PER_REFERENCE,
        "error_code": (value >> 32) & 0xFF,
        "ack": (value >> 7) & 1,
        "enabled": bool(value & (1 << 6)),
        "running": bool(value & (1 << 5)),
        "ready": bool(value & (1 << 2)),
        "reference_valid": bool(value & (1 << 1)),
        "mmcm_locked": bool(value & 1),
    }


def _run_pcie(args: list[str], timeout: float = 12.0) -> dict:
    completed = subprocess.run(
        [sys.executable, str(PCIE_CLIENT), "--device", XDMA_DEVICE, *args],
        cwd=ROOT, capture_output=True, text=True, timeout=timeout,
    )
    if completed.returncode:
        raise RuntimeError((completed.stderr or completed.stdout).strip())
    try:
        return json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"Unexpected PCIe tool output: {completed.stdout.strip()}") from exc


def _run_jtag(operation: str, multiplier: int, width: int, enable: int,
              timeout: float = 100.0) -> tuple[dict, dict]:
    if not PROBES.is_file():
        raise FileNotFoundError(f"Matching v2 probes file not found: {PROBES}")
    lock_path = Path.home() / ".cache" / "qcs" / "qsfp" / "control.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("a+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("JTAG is busy; close the running controller or other pulse-control process") from None
        with tempfile.TemporaryDirectory(prefix="qcs_fpga_gui_") as temp_dir:
            completed = subprocess.run(
                [DEFAULT_VIVADO, "-mode", "batch", "-nolog", "-nojournal", "-source", str(PULSE_TCL),
                 "-tclargs", str(PROBES), DEFAULT_HW_SERVER, DEFAULT_TARGET, operation,
                 str(multiplier), str(width), str(enable)],
                cwd=temp_dir, capture_output=True, text=True, timeout=timeout,
            )
    output = completed.stdout + completed.stderr
    if completed.returncode:
        raise RuntimeError(output.strip()[-5000:] or f"Vivado exited with code {completed.returncode}")
    pulse_hex = next((line.split("=", 1)[1].strip() for line in output.splitlines()
                      if line.startswith("QCS_PULSE_STATUS=")), None)
    if pulse_hex is None:
        raise RuntimeError(f"Vivado did not return a pulse status snapshot:\n{output[-3000:]}")
    gty = {}
    for line in output.splitlines():
        if line.startswith("QCS_GTY_STATUS="):
            name, _, value = line.split("=", 1)[1].partition("|")
            gty[name] = value
    return decode_pulse_status(int(pulse_hex, 16)), gty


class FpgaControlApp:
    def __init__(self, root: tk.Tk):
        self.root = root
        root.title("QCS FPGA Control — server v2")
        root.minsize(760, 610)
        root.geometry("900x760")

        self.results: queue.Queue = queue.Queue()
        self.jtag_pending: list[tuple[str, object]] = []
        self.pcie_busy = False
        self.jtag_busy = False
        self.closing = False
        self.pulse_state: dict | None = None
        self.last_pcie_status: dict | None = None

        self.rate_var = tk.StringVar(value="5")
        self.width_var = tk.StringVar(value="1")
        self.n0_var = tk.StringVar(value="1")
        self.n1_var = tk.StringVar(value="1")
        self.phase_var = tk.StringVar(value="0")
        self.diffctrl_var = tk.StringVar(value="24")
        self.maincursor_var = tk.StringVar(value="80")
        self.pcie_path_var = tk.StringVar(value=f"PCIe · {XDMA_DEVICE} · checking…")
        self.jtag_path_var = tk.StringVar(value=f"JTAG · {DEFAULT_HW_SERVER} · checking…")
        self.pcie_status_var = tk.StringVar(value="Waiting for status")
        self.pattern_status_var = tk.StringVar(value="No pattern command sent this session")
        self.phase_status_var = tk.StringVar(value="No phase command sent this session")
        self.tx_driver_status_var = tk.StringVar(value="Startup controls: TXDIFFCTRL 24 / TXMAINCURSOR 80; unchanged until applied")
        self.gty_status_var = tk.StringVar(value="GTY status not read yet")
        self.pump_status_var = tk.StringVar(value="Pump status not read yet")
        self.rate_summary_var = tk.StringVar()

        self._build_ui()
        self._update_pulse_summary()
        self.rate_var.trace_add("write", self._update_pulse_summary)
        self.width_var.trace_add("write", self._update_pulse_summary)
        self.root.protocol("WM_DELETE_WINDOW", self._close)
        self.root.after(120, self._drain_results)

    def _build_ui(self):
        body = ttk.Frame(self.root, padding=12)
        body.pack(fill="both", expand=True)

        paths = ttk.LabelFrame(body, text="Control paths (read-only)", padding=8)
        paths.pack(fill="x", pady=(0, 8))
        ttk.Label(paths, textvariable=self.pcie_path_var).pack(anchor="w")
        ttk.Label(paths, textvariable=self.jtag_path_var).pack(anchor="w")

        pump = ttk.LabelFrame(body, text="Pump pulse output · J17", padding=10)
        pump.pack(fill="x", pady=(0, 8))
        row = ttk.Frame(pump)
        row.pack(fill="x")
        self._labeled_widget(row, "Repetition multiplier", ttk.Combobox(
            row, textvariable=self.rate_var, values=[str(x) for x in PULSE_MULTIPLIERS],
            state="readonly", width=12), 0)
        width_entry = ttk.Entry(row, textvariable=self.width_var, width=14)
        self._labeled_widget(row, "Pulse width (bits)", width_entry, 1)
        ttk.Label(pump, textvariable=self.rate_summary_var).pack(anchor="w", pady=(6, 2))
        buttons = ttk.Frame(pump)
        buttons.pack(fill="x", pady=(5, 0))
        ttk.Button(buttons, text="Apply rate + width", command=self._apply_pulse_keep_state).pack(side="left", padx=(0, 6))
        ttk.Button(buttons, text="Enable output", command=lambda: self._set_pulse(True)).pack(side="left", padx=6)
        ttk.Button(buttons, text="Disable output", command=lambda: self._set_pulse(False)).pack(side="left", padx=6)
        ttk.Label(pump, textvariable=self.pump_status_var, wraplength=820).pack(anchor="w", pady=(7, 0))
        ttk.Label(pump, text="Changing pulse settings can briefly pause the output; updates are not phase-continuous.",
                  foreground="#555", wraplength=820).pack(anchor="w", pady=(3, 0))

        tx = ttk.LabelFrame(body, text="Raw GTY TX · J7", padding=10)
        tx.pack(fill="x", pady=(0, 8))
        row = ttk.Frame(tx)
        row.pack(fill="x")
        self._labeled_widget(row, "N₀ / low bits", ttk.Entry(row, textvariable=self.n0_var, width=14), 0)
        self._labeled_widget(row, "N₁ / high bits", ttk.Entry(row, textvariable=self.n1_var, width=14), 1)
        ttk.Button(row, text="Apply pattern", command=self._apply_pattern).grid(row=1, column=2, sticky="w", padx=(0, 8), pady=(3, 0))
        ttk.Label(tx, text="The FPGA repeats N₀ zeros followed by N₁ ones; 1,1 → 0101…, 2,2 → 00110011…").pack(anchor="w", pady=(3, 0))
        ttk.Label(tx, textvariable=self.pattern_status_var, wraplength=820).pack(anchor="w", pady=(5, 0))
        driver_row = ttk.Frame(tx)
        driver_row.pack(fill="x", pady=(8, 0))
        self._labeled_widget(driver_row, "TXDIFFCTRL (0–31)", ttk.Entry(
            driver_row, textvariable=self.diffctrl_var, width=14), 0)
        self._labeled_widget(driver_row, "TXMAINCURSOR (52–80, step 4)", ttk.Entry(
            driver_row, textvariable=self.maincursor_var, width=14), 1)
        ttk.Button(driver_row, text="Apply TX drive", command=self._apply_tx_driver).grid(
            row=1, column=2, sticky="w", padx=(0, 8), pady=(3, 0))
        ttk.Label(tx, text="Acknowledgement means values reached the GTY TX control inputs; it does not measure electrical swing.",
                  foreground="#555", wraplength=820).pack(anchor="w", pady=(4, 0))
        ttk.Label(tx, textvariable=self.tx_driver_status_var, wraplength=820).pack(anchor="w", pady=(4, 0))

        phase = ttk.LabelFrame(body, text="TX PIPPM absolute phase code", padding=10)
        phase.pack(fill="x", pady=(0, 8))
        row = ttk.Frame(phase)
        row.pack(fill="x")
        self._labeled_widget(row, "Code (0–127)", ttk.Entry(row, textvariable=self.phase_var, width=14), 0)
        ttk.Button(row, text="Apply phase code", command=self._apply_phase).grid(row=1, column=1, sticky="w", padx=(0, 8), pady=(3, 0))
        ttk.Label(phase, text="Acknowledgement verifies the GTY PI register readback; it does not measure optical phase.").pack(anchor="w", pady=(3, 0))
        ttk.Label(phase, textvariable=self.phase_status_var, wraplength=820).pack(anchor="w", pady=(5, 0))

        status = ttk.LabelFrame(body, text="Read-only status", padding=10)
        status.pack(fill="x", pady=(0, 8))
        ttk.Label(status, text="PCIe: ").grid(row=0, column=0, sticky="nw")
        ttk.Label(status, textvariable=self.pcie_status_var, wraplength=760).grid(row=0, column=1, sticky="w")
        ttk.Label(status, text="GTY: ").grid(row=1, column=0, sticky="nw")
        ttk.Label(status, textvariable=self.gty_status_var, wraplength=760).grid(row=1, column=1, sticky="w")
        ttk.Label(status, text="Pump: ").grid(row=2, column=0, sticky="nw")
        ttk.Label(status, textvariable=self.pump_status_var, wraplength=760).grid(row=2, column=1, sticky="w")
        ttk.Button(status, text="Refresh status", command=self._request_status).grid(row=3, column=1, sticky="w", pady=(6, 0))

        log_frame = ttk.LabelFrame(body, text="Activity", padding=6)
        log_frame.pack(fill="both", expand=True)
        self.log = tk.Text(log_frame, height=7, wrap="word", state="disabled")
        scroll = ttk.Scrollbar(log_frame, orient="vertical", command=self.log.yview)
        self.log.configure(yscrollcommand=scroll.set)
        self.log.pack(side="left", fill="both", expand=True)
        scroll.pack(side="right", fill="y")
        self._log("Ready. Opening the GUI does not change FPGA settings.")

    @staticmethod
    def _labeled_widget(parent, label, widget, column, expand=False):
        ttk.Label(parent, text=label).grid(row=0, column=column, sticky="w", padx=(0, 12))
        widget.grid(row=1, column=column, sticky="ew" if expand else "w",
                    padx=(0, 12), pady=(3, 0))
        parent.columnconfigure(column, weight=1 if expand else 0)

    def _log(self, message):
        self.log.configure(state="normal")
        self.log.insert("end", f"{time.strftime('%H:%M:%S')}  {message}\n")
        self.log.see("end")
        self.log.configure(state="disabled")

    def _submit(self, channel: str, label: str, function, quiet=False):
        busy_name = "pcie_busy" if channel == "pcie" else "jtag_busy"
        if getattr(self, busy_name):
            if channel == "jtag" and not quiet:
                self.jtag_pending.append((label, function))
                self._log(f"{label}: queued behind the active JTAG operation")
            else:
                self._log(f"{label}: busy; request not queued")
            return
        setattr(self, busy_name, True)
        if not quiet:
            self._log(f"{label}: started")

        def run():
            try:
                result = function()
                self.results.put((channel, label, result, None))
            except Exception as exc:  # display hardware/tool failures in the GUI
                self.results.put((channel, label, None, str(exc)))

        threading.Thread(target=run, daemon=True).start()

    def _request_status(self):
        if self.closing:
            return
        if not self.pcie_busy:
            self._submit("pcie", "PCIe status", lambda: _run_pcie(["status"]), quiet=True)
        if not self.jtag_busy:
            self._submit("jtag", "JTAG status", lambda: self._run_jtag("status", 5, 1, 0), quiet=True)

    def _start_next_jtag(self):
        if self.closing or self.jtag_busy or not self.jtag_pending:
            return
        label, function = self.jtag_pending.pop(0)
        self._submit("jtag", label, function)

    def _run_jtag(self, operation, multiplier, width, enable=0):
        return _run_jtag(operation, multiplier, width, int(bool(enable)))

    def _drain_results(self):
        if self.closing:
            return
        while True:
            try:
                channel, label, result, error = self.results.get_nowait()
            except queue.Empty:
                break
            setattr(self, "pcie_busy" if channel == "pcie" else "jtag_busy", False)
            if error:
                self._log(f"{label}: ERROR: {error}")
                if channel == "pcie":
                    self.pcie_path_var.set(f"PCIe · {XDMA_DEVICE} · unavailable")
                    self.pcie_status_var.set(error)
                else:
                    self.jtag_path_var.set(f"JTAG · {DEFAULT_HW_SERVER} · unavailable")
                    self.pump_status_var.set(error)
                    self._start_next_jtag()
                continue
            if channel == "pcie":
                if label == "PCIe status":
                    self.last_pcie_status = result
                    self.pcie_path_var.set(f"PCIe · {XDMA_DEVICE} · connected ({result.get('bridge_id')}, {result.get('extension_id')})")
                    self.pcie_status_var.set(
                        f"Pattern status {result.get('pattern_status')} · phase command {result.get('phase_command_status')} · PI status {result.get('phase_status')}"
                    )
                    driver = result.get("tx_driver_status", {})
                    self.tx_driver_status_var.set(
                        f"TX ready={driver.get('tx_ready', '?')} · applied="
                        f"TXDIFFCTRL {driver.get('txdiffctrl', '?')} / "
                        f"TXMAINCURSOR {driver.get('txmaincursor', '?')} · "
                        f"valid={driver.get('applied_valid', '?')}"
                    )
                elif label.startswith("Apply pattern "):
                    self.pattern_status_var.set(f"Acknowledged: {label.removeprefix('Apply pattern ')} · status {result.get('status')}")
                elif label.startswith("Apply PIPPM code "):
                    self.phase_status_var.set(
                        f"Acknowledged: {label.removeprefix('Apply PIPPM code ')} · register verified={result.get('register_verified')} · status {result.get('status')}"
                    )
                elif label.startswith("Apply TX drive "):
                    self.tx_driver_status_var.set(
                        f"Acknowledged: TXDIFFCTRL {result.get('txdiffctrl')} / "
                        f"TXMAINCURSOR {result.get('txmaincursor')} · "
                        f"electrical swing measured={result.get('electrical_swing_verified')}"
                    )
            else:
                pulse, gty = result
                self.pulse_state = pulse
                self.jtag_path_var.set(f"JTAG · {DEFAULT_HW_SERVER} · connected ({DEFAULT_TARGET})")
                self.pump_status_var.set(
                    f"{pulse['frequency_hz']/1e6:g} MHz · {pulse['width_bits']} bit / {pulse['pulse_width_ns']:.3f} ns · "
                    f"output={'ON' if pulse['enabled'] else 'OFF'} · running={pulse['running']} · "
                    f"ready={pulse['ready']} · 10 MHz ref={pulse['reference_valid']} · MMCM lock={pulse['mmcm_locked']} · "
                    f"ack={pulse['ack']} · error={pulse['error_code']}"
                )
                self.gty_status_var.set(self._format_gty_status(gty))
            if label != "PCIe status" and label != "JTAG status":
                self._log(f"{label}: acknowledged; {result}")
            if channel == "jtag":
                self._start_next_jtag()
        self.root.after(120, self._drain_results)

    @staticmethod
    def _format_gty_status(values):
        if not values:
            return "No GTY VIO values returned"
        lock = values.get("qpll1_lock_sync", "?")
        ref_active = values.get("refclk1_active", "?")
        freq_raw = values.get("refclk1_frequency_hz")
        try:
            frequency = int(freq_raw, 16) if freq_raw is not None else None
        except ValueError:
            frequency = None
        tx_clk = values.get("tx_userclk2_active", "?")
        tx_done = values.get("tx_done_sync", "?")
        freq_text = f"{frequency/1e6:.6f} MHz" if frequency is not None else f"frequency raw={freq_raw}"
        return f"QPLL1 lock={lock} · ref active={ref_active} · ref={freq_text} · TX user clock active={tx_clk} · TX reset done={tx_done}"

    def _parse_pulse_values(self):
        try:
            multiplier = int(self.rate_var.get())
            width = int(self.width_var.get())
        except ValueError as exc:
            raise ValueError("Enter integer values for pump multiplier and pulse width") from exc
        if multiplier not in PULSE_MULTIPLIERS:
            raise ValueError(f"Pump multiplier must be one of {PULSE_MULTIPLIERS}")
        period = SERIAL_BITS_PER_REFERENCE // multiplier
        if not 1 <= width < period:
            raise ValueError(f"Pulse width must be 1..{period - 1} bits at this multiplier")
        return multiplier, width

    def _update_pulse_summary(self, *_args):
        try:
            multiplier = int(self.rate_var.get())
            width = int(self.width_var.get())
            period = SERIAL_BITS_PER_REFERENCE // multiplier
            if not 1 <= width < period:
                raise ValueError
            self.rate_summary_var.set(
                f"Nominal rate: {10*multiplier:g} MHz · pulse width: {100*width/SERIAL_BITS_PER_REFERENCE:.3f} ns · "
                f"valid width: 1–{period-1} bits"
            )
        except (ValueError, ZeroDivisionError):
            self.rate_summary_var.set("Enter a supported multiplier and a pulse width valid for its period.")

    def _apply_pattern(self):
        try:
            n0, n1 = int(self.n0_var.get()), int(self.n1_var.get())
            if not 1 <= n0 <= 65535 or not 1 <= n1 <= 65535:
                raise ValueError("N₀ and N₁ must each be in 1..65535")
        except ValueError as exc:
            messagebox.showerror("Invalid pattern", str(exc), parent=self.root)
            return
        self._submit("pcie", f"Apply pattern {n0}/{n1}",
                     lambda: _run_pcie(["pattern", str(n0), str(n1)]))

    def _apply_phase(self):
        try:
            code = int(self.phase_var.get())
            if not 0 <= code <= 127:
                raise ValueError("PIPPM code must be in 0..127")
        except ValueError as exc:
            messagebox.showerror("Invalid phase code", str(exc), parent=self.root)
            return
        self._submit("pcie", f"Apply PIPPM code {code}",
                     lambda: _run_pcie(["phase", str(code)]))

    def _apply_tx_driver(self):
        try:
            diffctrl = int(self.diffctrl_var.get())
            maincursor = int(self.maincursor_var.get())
            if not 0 <= diffctrl <= 31:
                raise ValueError("TXDIFFCTRL must be in 0..31")
            if not 52 <= maincursor <= 80 or maincursor % 4:
                raise ValueError("TXMAINCURSOR must be 52, 56, ..., 80")
        except ValueError as exc:
            messagebox.showerror("Invalid TX drive setting", str(exc), parent=self.root)
            return
        self._submit(
            "pcie", f"Apply TX drive {diffctrl}/{maincursor}",
            lambda: _run_pcie(["tx-driver", str(diffctrl), str(maincursor)]),
        )

    def _apply_pulse_keep_state(self):
        try:
            multiplier, width = self._parse_pulse_values()
        except ValueError as exc:
            messagebox.showerror("Invalid pump settings", str(exc), parent=self.root)
            return
        self._submit("jtag", f"Apply pump {multiplier}× / {width} bit, preserve output state",
                     lambda: self._run_jtag("apply", multiplier, width))

    def _set_pulse(self, enable):
        try:
            multiplier, width = self._parse_pulse_values()
        except ValueError as exc:
            messagebox.showerror("Invalid pump settings", str(exc), parent=self.root)
            return
        operation = "enable" if enable else "disable"
        self._submit("jtag", f"{operation.title()} pump output at {multiplier}× / {width} bit",
                     lambda: self._run_jtag(operation, multiplier, width, int(enable)))

    def _close(self):
        self.closing = True
        self.root.destroy()


def main():
    root = tk.Tk()
    app = FpgaControlApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
