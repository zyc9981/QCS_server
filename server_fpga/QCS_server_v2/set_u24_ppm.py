"""Set U24 N1 relative to an explicitly supplied, reviewed baseline."""
import argparse
from fractions import Fraction
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'python'))
from uart_transport import UartTransport

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--port', required=True)
parser.add_argument('--baud', type=int, default=921600)
parser.add_argument('--nominal-numerator', required=True, type=lambda value: int(value, 0),
                    help='44-bit N1 baseline from the reviewed server clock profile')
parser.add_argument('--ppm', required=True, type=Fraction)
args = parser.parse_args()
if not 0 < args.nominal_numerator < 1 << 44 or abs(args.ppm) > 200:
    parser.error('baseline must be a positive 44-bit integer and |ppm| <= 200')
target = Fraction(args.nominal_numerator, 1) / (1 + args.ppm / 1_000_000)
numerator = (2 * target.numerator + target.denominator) // (2 * target.denominator)
if not 0 < numerator < 1 << 44:
    parser.error('calculated N1 numerator is out of range')
uart = UartTransport(args.port, baudrate=args.baud)
try:
    current = [uart.read(addr) for addr in range(0x30D, 0x313)]
    payload = list(numerator.to_bytes(6, 'little'))
    payload[5] = (current[5] & 0xF0) | (payload[5] & 0x0F)
    result = uart.write_n1_and_update(payload)
    observed = [uart.read(addr) for addr in range(0x30D, 0x313)]
    if observed != payload:
        raise IOError('N1 readback mismatch; hardware setting requires inspection')
    result.update(requested_ppm=float(args.ppm), numerator=numerator,
                  previous_bytes=current, readback_verified=True)
    print(json.dumps(result, indent=2))
finally:
    uart.close()
