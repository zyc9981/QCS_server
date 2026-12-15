"""Set the J7 zero/one pattern through the CP2103 UART."""
import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'python'))
from uart_transport import UartTransport

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--port', required=True)
parser.add_argument('--baud', type=int, default=921600)
parser.add_argument('n_low', type=int)
parser.add_argument('n_high', type=int)
args = parser.parse_args()
uart = UartTransport(args.port, baudrate=args.baud)
try:
    print(json.dumps(uart.set_raw_pattern(args.n_low, args.n_high)))
finally:
    uart.close()
