"""Runtime pulse settings for the SERVER FPGA QCS_server_v1 image."""
import argparse
import fcntl
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
PACKAGE = ROOT / 'server_fpga' / 'QCS_server_v1'
SERIAL_BITS_PER_REFERENCE = 120
MULTIPLIERS = (1, 2, 3, 4, 5, 6, 8, 10, 12)


def pulse_parameters(rep_multiplier=5, pulse_bits=1):
    """Validate the implemented integer ratios; durations are nominal targets."""
    if isinstance(rep_multiplier, bool) or rep_multiplier not in MULTIPLIERS:
        raise ValueError(f'rep_multiplier must be one of {MULTIPLIERS}')
    if isinstance(pulse_bits, bool) or int(pulse_bits) != pulse_bits:
        raise ValueError('pulse_bits must be an integer')
    period = SERIAL_BITS_PER_REFERENCE // int(rep_multiplier)
    if not 1 <= pulse_bits < period:
        raise ValueError(f'pulse_bits must be from 1 to {period-1}')
    return dict(rep_multiplier=int(rep_multiplier), pulse_bits=int(pulse_bits),
                period_bits=period, nominal_rep_hz=10_000_000*int(rep_multiplier),
                nominal_bit_ns=100/SERIAL_BITS_PER_REFERENCE,
                nominal_pulse_ns=100/SERIAL_BITS_PER_REFERENCE*int(pulse_bits))


def decode_status(value):
    value = int(value)
    if value >> 96 != 0x50554C31 or (value >> 64) & 0xffffffff != SERIAL_BITS_PER_REFERENCE:
        raise RuntimeError('Not the QCS_server_v1 pulse interface')
    multiplier = (value >> 56) & 255
    width = (value >> 48) & 255
    if multiplier in MULTIPLIERS and 1 <= width < SERIAL_BITS_PER_REFERENCE//multiplier:
        result = pulse_parameters(multiplier, width)
    else:
        # Before the first valid reference/serializer clock, applied registers
        # have not yet crossed back to the always-running management domain.
        result = dict(rep_multiplier=multiplier, pulse_bits=width,
                      nominal_rep_hz=None, nominal_pulse_ns=None,
                      nominal_bit_ns=100/SERIAL_BITS_PER_REFERENCE)
    result.update(enabled=bool(value & 64), running=bool(value & 32),
                  ready=bool(value & 4), reference_10mhz_valid=bool(value & 2),
                  mmcm_locked=bool(value & 1), request_ack=(value >> 7) & 1,
                  error_code=(value >> 32) & 255,
                  applied_period_bits=(value >> 40) & 255)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=('status', 'set'))
    parser.add_argument('--rep-multiplier', type=int, default=5)
    parser.add_argument('--pulse-bits', type=int, default=1)
    power = parser.add_mutually_exclusive_group()
    power.add_argument('--enable', action='store_true')
    power.add_argument('--disable', action='store_true')
    parser.add_argument('--probes', type=Path, default=PACKAGE/'artifacts/QCS_server_v1.ltx')
    parser.add_argument('--vivado', default='/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado')
    parser.add_argument('--hw-server', default='TCP:localhost:3121')
    parser.add_argument('--target', default='*210249AE83E1*')
    args = parser.parse_args()
    if args.operation == 'set' and not (args.enable or args.disable):
        parser.error('set requires --enable or --disable')
    try:
        pulse_parameters(args.rep_multiplier, args.pulse_bits)
        if not args.probes.is_file():
            raise FileNotFoundError(args.probes)
        log_dir = Path.home()/'.cache/qcs/qsfp'
        log_dir.mkdir(parents=True, exist_ok=True)
        with (log_dir/'control.lock').open('a+') as lease:
            try:
                fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError('The running controller owns JTAG; use its QSFPModeControl.configure_pulses() method') from None
            with tempfile.TemporaryDirectory(prefix='qcs_pulse_') as directory:
                output = subprocess.run([
                    args.vivado, '-mode', 'batch', '-nolog', '-nojournal', '-source',
                    str(PACKAGE/'scripts/pulse_control.tcl'), '-tclargs', str(args.probes.resolve()),
                    args.hw_server, args.target, args.operation, str(args.rep_multiplier),
                    str(args.pulse_bits), str(int(args.enable))],
                    cwd=directory, text=True, stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT, timeout=90)
        for line in output.stdout.splitlines():
            if line.startswith('QCS_PULSE_STATUS=') and output.returncode == 0:
                print(json.dumps(decode_status(int(line.split('=', 1)[1], 16)), indent=2))
                return 0
        raise RuntimeError(output.stdout[-5000:])
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
        parser.exit(1, f'ERROR: {exc}\n')


if __name__ == '__main__':
    raise SystemExit(main())
