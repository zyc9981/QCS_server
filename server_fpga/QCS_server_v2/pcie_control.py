#!/usr/bin/env python3
"""Control QCS_server_v2 over the server XDMA user BAR (PCIe, no UART)."""
import argparse
import hashlib
from fractions import Fraction
import fcntl
import json
import os
from pathlib import Path
import re
import struct
import sys
import time


QCLK_ID = 0x51434C4B
QCS_EXTENSION_ID = 0x51435332
PATTERN_COMMIT = 0x50415431
PHASE_COMMIT = 0x50493131
TX_DRIVER_ID = 0x53574E47
TX_DRIVER_COMMIT = 0x53574731
BAR_SIZE = 4096
U24_PROFILE_DEFAULT = (Path(__file__).resolve().parent / "profiles" /
                       "HTG930_server_v2_U24-HTGU24-Registers.txt")
U24_IDENTITY = {0xFE: 0x0F, 0x02: 0x41, 0x03: 0x53, 0x04: 0x00, 0x05: 0x03}


def parse_u24_profile(profile_path):
    """Parse and sanity-check a ClockBuilder Pro Si5341 Rev D profile."""
    path = Path(profile_path)
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig")
    for required in ("Part: Si5341", "Design ID: HTGU24", "Device Revision: D"):
        if required not in text:
            raise ValueError(f"Profile metadata is missing {required!r}")

    events = []
    for line_number, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped.lower() == "address,data":
            delay = re.fullmatch(r"#\s*Delay\s+(\d+)\s+msec", stripped, re.IGNORECASE)
            if delay:
                events.append(("delay", int(delay.group(1)) / 1000.0, line_number))
            continue
        match = re.fullmatch(r"(0x[0-9a-fA-F]+)\s*,\s*(0x[0-9a-fA-F]+)", stripped)
        if not match:
            raise ValueError(f"Invalid profile row {line_number}: {stripped}")
        address, value = int(match.group(1), 16), int(match.group(2), 16)
        if not 0 <= address <= 0x0BFF or not 0 <= value <= 0xFF:
            raise ValueError(f"Out-of-range profile row {line_number}: {stripped}")
        events.append(("write", address, value, line_number))

    writes = [event for event in events if event[0] == "write"]
    if not writes or writes[0][1:3] != (0x0B24, 0xC0):
        raise ValueError("Profile must start with the Si5341 Rev D preamble")
    if len(writes) < 4 or writes[1][1:3] != (0x0B25, 0x00):
        raise ValueError("Profile has an invalid Si5341 preamble")
    first_config_index = next((i for i, event in enumerate(events)
                               if event[0] == "write" and event[1:3] == (0x0006, 0x00)), None)
    preamble_end_index = next((i for i, event in enumerate(events)
                               if event[0] == "write" and event[1:3] == (0x0B25, 0x00)), None)
    if first_config_index is None or preamble_end_index is None or preamble_end_index >= first_config_index:
        raise ValueError("Profile has an invalid preamble/configuration order")
    settling = sum(event[1] for event in events[preamble_end_index + 1:first_config_index]
                   if event[0] == "delay")
    if settling < 0.300:
        raise ValueError("Profile requires at least 300 ms settling after its preamble")
    if writes[-2][1:3] != (0x0B24, 0xC3) or writes[-1][1:3] != (0x0B25, 0x02):
        raise ValueError("Profile is missing the expected Si5341 postamble")
    return {
        "path": str(path.resolve()),
        "sha256": hashlib.sha256(raw).hexdigest(),
        "events": events,
        "write_count": len(writes),
        "delay_count": sum(event[0] == "delay" for event in events),
    }


class PcieControl:
    def __init__(self, device):
        self.fd = os.open(device, os.O_RDWR | os.O_SYNC)
        try:
            fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except Exception:
            os.close(self.fd)
            raise
        if self.read32(0) != QCLK_ID:
            self.close()
            raise RuntimeError("XDMA BAR does not contain the expected QCLK bridge ID")
        if self.read32(0x34) != QCS_EXTENSION_ID:
            self.close()
            raise RuntimeError("FPGA image lacks the QCS2 PCIe pattern/PI control extension")

    def close(self):
        if getattr(self, "fd", None) is not None:
            os.close(self.fd)
            self.fd = None

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        self.close()

    def read32(self, offset):
        if offset & 3 or not 0 <= offset <= BAR_SIZE - 4:
            raise ValueError("MMIO offset must be a 32-bit aligned BAR offset")
        data = os.pread(self.fd, 4, offset)
        if len(data) != 4:
            raise IOError(f"Short XDMA BAR read at offset 0x{offset:x}")
        return struct.unpack("<I", data)[0]

    def write32(self, offset, value):
        if offset & 3 or not 0 <= offset <= BAR_SIZE - 4:
            raise ValueError("MMIO offset must be a 32-bit aligned BAR offset")
        written = os.pwrite(self.fd, struct.pack("<I", value & 0xFFFFFFFF), offset)
        if written != 4:
            raise IOError(f"Short XDMA BAR write at offset 0x{offset:x}")

    def wait_until(self, predicate, timeout, description):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(0.001)
        raise TimeoutError(f"Timed out waiting for {description}; inspect hardware before retrying")

    def set_pattern(self, n_low, n_high, timeout=3.0):
        if not 1 <= n_low <= 0xFFFF or not 1 <= n_high <= 0xFFFF:
            raise ValueError("N_LOW and N_HIGH must each be in 1..65535")
        old = self.read32(0x24)
        if old & 0x1000:
            raise RuntimeError("A pattern command is already pending; do not submit another")
        self.write32(0x18, n_low)
        self.write32(0x1C, n_high)
        self.write32(0x20, PATTERN_COMMIT)
        self.wait_until(lambda: not (self.read32(0x24) & 0x1000), timeout,
                        "pattern command completion")
        status = self.read32(0x24)
        if status & 0x2000:
            raise RuntimeError("FPGA rejected the pattern command")
        return {"n_low": n_low, "n_high": n_high, "status": f"0x{status:08x}",
                "applied": True, "completion_means": "pattern update acknowledged in TX user-clock domain"}

    def set_phase(self, code, timeout=2.0):
        if not 0 <= code <= 127:
            raise ValueError("Absolute TX PI code must be in 0..127")
        if self.read32(0x2C) & 1:
            raise RuntimeError("A TX PI command is already pending; do not submit another")
        self.write32(0x28, code)
        self.write32(0x2C, PHASE_COMMIT)
        self.wait_until(lambda: not (self.read32(0x2C) & 1), timeout,
                        "TX PI command completion")
        status = self.read32(0x30)
        applied = (status >> 5) & 0x7F
        if status & 0x4 or not (status & 0x10) or applied != code:
            raise RuntimeError(f"TX PI update was not verified by DRP readback (status=0x{status:03x})")
        return {"absolute_code": code, "status": f"0x{status:03x}",
                "register_verified": True,
                "completion_means": "GTY DRP register readback matched; no optical phase measurement"}

    @staticmethod
    def decode_tx_driver_status(status):
        packed = (status >> 4) & 0xFFF
        return {
            "busy": bool(status & 0x1),
            "rejected": bool(status & 0x2),
            "ack": (status >> 2) & 1,
            "tx_ready": bool(status & 0x8),
            "applied_valid": bool(status & (1 << 16)),
            "txdiffctrl": packed & 0x1F,
            "txmaincursor": (packed >> 5) & 0x7F,
            "raw": f"0x{status:08x}",
        }

    def set_tx_driver(self, diffctrl, maincursor, timeout=3.0):
        """Set TXDIFFCTRL/TXMAINCURSOR through the PCIe BAR mailbox.

        Completion confirms that the values reached the GTY control inputs in
        TXUSRCLK2. It is not a measurement of electrical swing or eye quality.
        """
        diffctrl, maincursor = int(diffctrl), int(maincursor)
        if not 0 <= diffctrl <= 31:
            raise ValueError("TXDIFFCTRL must be in 0..31")
        if not 52 <= maincursor <= 80 or maincursor % 4:
            raise ValueError("TXMAINCURSOR must be 52, 56, ..., 80")
        if self.read32(0x38) != TX_DRIVER_ID:
            raise RuntimeError("FPGA image lacks the PCIe TX driver control extension; load the updated QCS_server_v2 image")
        initial = self.decode_tx_driver_status(self.read32(0x40))
        if initial["busy"]:
            raise RuntimeError("A TX driver update is already pending; inspect status before retrying")
        if not initial["tx_ready"]:
            raise RuntimeError("GTY TX is not ready; no driver command was submitted")
        config = (maincursor << 5) | diffctrl
        self.write32(0x3C, config)
        self.write32(0x40, TX_DRIVER_COMMIT)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            status = self.decode_tx_driver_status(self.read32(0x40))
            if status["rejected"]:
                raise RuntimeError(f"FPGA rejected TX driver update (status={status['raw']})")
            if not status["busy"] and status["ack"] != initial["ack"]:
                if (not status["applied_valid"] or status["txdiffctrl"] != diffctrl
                        or status["txmaincursor"] != maincursor):
                    raise RuntimeError(f"TX driver acknowledgement/readback mismatch (status={status['raw']})")
                return {
                    "txdiffctrl": diffctrl,
                    "txmaincursor": maincursor,
                    "status": status,
                    "applied_to_gtwizard_inputs": True,
                    "electrical_swing_verified": False,
                    "completion_means": "GTY TX-domain input acknowledgement; no electrical swing measurement",
                }
            time.sleep(0.001)
        raise TimeoutError("Timed out waiting for TX driver acknowledgement; inspect status before retrying")

    @staticmethod
    def _i2c_payload(address, register, mux, read, value=0):
        page, pointer = divmod(address, 256)
        if not 0 <= page <= 31:
            raise ValueError("U24 register page must be in 0..31")
        payload = (mux << 16) | (0x75 << 8) | pointer | (1 << 30) | (page << 25)
        if read:
            payload |= 1 << 24
        else:
            payload |= (1 << 15) | ((value & 0xFF) << 32)
        return payload

    def _u24_command(self, payload, timeout=2.0):
        status = self.read32(0x04)
        if status & 0x8:
            raise RuntimeError("U24 I2C lock fault; check the selected board management route")
        if not (status & 0x2):
            self.write32(0x08, 1)
            self.wait_until(lambda: bool(self.read32(0x04) & 0x2) or
                            bool(self.read32(0x04) & 0x8), timeout, "U24 I2C lock")
            status = self.read32(0x04)
            if status & 0x8:
                raise RuntimeError("U24 I2C lock was refused by the FPGA route check")
        done_before = self.read32(0x04) >> 16
        self.write32(0x0C, payload & 0x7FFFFFFF)
        self.write32(0x10, (payload >> 32) & 0xFF)
        self.write32(0x14, 0xC10C)
        completed = False
        try:
            self.wait_until(lambda: (self.read32(0x04) >> 16) != done_before,
                            timeout, "U24 I2C transaction completion")
            completed = True
        except TimeoutError:
            # Outcome may be uncertain. Do not resend the transaction.
            raise
        finally:
            # Release host ownership only after a definite transaction
            # completion. On timeout, preserve the lock to avoid a second
            # I2C master racing an outcome that is still uncertain.
            if completed:
                self.write32(0x08, 0)
        result = self.read32(0x04)
        if not (result & 0x4):
            error = (result >> 4) & 0xF
            raise IOError(f"U24 I2C transaction failed (bridge error {error})")
        return (result >> 8) & 0xFF

    def u24_read(self, address, mux=2):
        if not 0 <= address <= 0x0BFF:
            raise ValueError("U24 register address must be in 0..0x0BFF")
        return self._u24_command(self._i2c_payload(address, 0, mux, read=True))

    def u24_write(self, address, value, mux=2):
        if not 0 <= address <= 0x0BFF or not 0 <= value <= 255:
            raise ValueError("Invalid U24 register address or byte value")
        self._u24_command(self._i2c_payload(address, 0, mux, read=False, value=value))

    def u24_load_profile(self, profile):
        """Apply a validated U24 profile; stop on any uncertain I2C result."""
        identity = {address: self.u24_read(address, mux=2) for address in U24_IDENTITY}
        if identity != U24_IDENTITY:
            formatted = {f"0x{address:02x}": f"0x{value:02x}"
                         for address, value in identity.items()}
            raise RuntimeError(f"U24 Si5341 identity check failed: {formatted}")

        completed = 0
        start = time.monotonic()
        for event in profile["events"]:
            if event[0] == "delay":
                time.sleep(event[1])
                continue
            _, address, value, line_number = event
            try:
                self.u24_write(address, value, mux=2)
            except Exception as exc:
                raise RuntimeError(
                    f"U24 profile stopped after {completed}/{profile['write_count']} "
                    f"acknowledged writes at row {line_number} "
                    f"(0x{address:04x}=0x{value:02x}); inspect hardware before resuming: {exc}"
                ) from exc
            completed += 1
            if completed % 25 == 0 or completed == profile["write_count"]:
                print(f"U24 profile writes acknowledged: {completed}/{profile['write_count']}",
                      file=sys.stderr, flush=True)
        return {
            "chip": "U24",
            "i2c_address_7bit": "0x75",
            "mux_mask": "0x02",
            "profile": profile["path"],
            "profile_sha256": profile["sha256"],
            "writes_acknowledged": completed,
            "settling_delays": profile["delay_count"],
            "elapsed_seconds": time.monotonic() - start,
            "readback_verified": False,
            "completion_means": "FPGA acknowledged each I2C write; no output-frequency measurement",
        }

    def u24_set_n1_ppm(self, nominal, ppm):
        if not 0 < nominal < 1 << 44 or abs(ppm) > 200:
            raise ValueError("N1 baseline must be positive 44-bit; |ppm| must be <= 200")
        target = Fraction(nominal, 1) / (1 + Fraction(str(ppm)) / 1_000_000)
        numerator = (2 * target.numerator + target.denominator) // (2 * target.denominator)
        old = [self.u24_read(a) for a in range(0x30D, 0x313)]
        data = list(numerator.to_bytes(6, "little"))
        data[5] = (old[5] & 0xF0) | (data[5] & 0x0F)
        for address, byte in zip(range(0x30D, 0x313), data):
            self.u24_write(address, byte)
        observed = [self.u24_read(a) for a in range(0x30D, 0x313)]
        if observed != data:
            raise IOError("N1 register readback mismatch; no update command was sent")
        self.u24_write(0x317, 1)
        return {"requested_ppm": float(ppm), "numerator": numerator,
                "previous_bytes": old, "applied_bytes": observed,
                "readback_verified": True,
                "completion_means": "U24 I2C register writes/readback completed; no frequency measurement"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", default="/dev/xdma0_user", help="XDMA user BAR device")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status")
    pattern = commands.add_parser("pattern")
    pattern.add_argument("n_low", type=int)
    pattern.add_argument("n_high", type=int)
    phase = commands.add_parser("phase")
    phase.add_argument("code", type=int)
    driver = commands.add_parser("tx-driver", help="set GTY TXDIFFCTRL and TXMAINCURSOR over PCIe")
    driver.add_argument("diffctrl", type=int, help="TXDIFFCTRL value, 0..31")
    driver.add_argument("maincursor", type=int, help="TXMAINCURSOR value: 52, 56, 60, 64, 68, 72, 76, or 80")
    read = commands.add_parser("u24-read")
    read.add_argument("address", type=lambda x: int(x, 0))
    set_ppm = commands.add_parser("u24-set-ppm")
    set_ppm.add_argument("--nominal-numerator", required=True, type=lambda x: int(x, 0))
    set_ppm.add_argument("--ppm", required=True, type=Fraction)
    profile = commands.add_parser("load-profile", help="load the packaged server U24 Si5341 profile")
    profile.add_argument("profile", nargs="?", type=Path, default=U24_PROFILE_DEFAULT,
                         help="ClockBuilder Pro register file (defaults to the packaged server U24 profile)")
    profile.add_argument("--dry-run", action="store_true",
                         help="validate and summarize the profile without opening PCIe or writing hardware")
    args = parser.parse_args()
    try:
        parsed_profile = None
        if args.command == "load-profile":
            parsed_profile = parse_u24_profile(args.profile)
            if args.dry_run:
                print(json.dumps({
                    "mode": "dry-run",
                    "chip": "U24",
                    "i2c_address_7bit": "0x75",
                    "mux_mask": "0x02",
                    "profile": parsed_profile["path"],
                    "profile_sha256": parsed_profile["sha256"],
                    "register_writes": parsed_profile["write_count"],
                    "settling_delays": parsed_profile["delay_count"],
                    "hardware_access": False,
                }, indent=2))
                return
        with PcieControl(args.device) as ctl:
            if args.command == "status":
                result = {"bridge_id": f"0x{ctl.read32(0):08x}",
                          "extension_id": f"0x{ctl.read32(0x34):08x}",
                          "u24_status": f"0x{ctl.read32(0x04):08x}",
                          "pattern_status": f"0x{ctl.read32(0x24):08x}",
                          "phase_command_status": f"0x{ctl.read32(0x2C):08x}",
                          "phase_status": f"0x{ctl.read32(0x30):03x}",
                          "tx_driver_id": f"0x{ctl.read32(0x38):08x}",
                          "tx_driver_status": ctl.decode_tx_driver_status(ctl.read32(0x40))}
            elif args.command == "pattern":
                result = ctl.set_pattern(args.n_low, args.n_high)
            elif args.command == "phase":
                result = ctl.set_phase(args.code)
            elif args.command == "tx-driver":
                result = ctl.set_tx_driver(args.diffctrl, args.maincursor)
            elif args.command == "u24-read":
                result = {"address": f"0x{args.address:03x}",
                          "value": f"0x{ctl.u24_read(args.address):02x}"}
            elif args.command == "load-profile":
                result = ctl.u24_load_profile(parsed_profile)
            else:
                result = ctl.u24_set_n1_ppm(args.nominal_numerator, args.ppm)
            print(json.dumps(result, indent=2))
    except Exception as exc:
        parser.exit(1, f"PCIe control failed: {exc}\n")


if __name__ == "__main__":
    main()
