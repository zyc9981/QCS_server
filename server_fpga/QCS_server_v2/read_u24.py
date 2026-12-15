"""Read the current U24 N1 divider and output setup over UART."""
import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / 'python'))
from uart_transport import UartTransport

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--port', required=True)
parser.add_argument('--baud', type=int, default=921600)
args = parser.parse_args()
addresses = list(range(0x30D, 0x317)) + [0x10D, 0x110, 0x13A, 0x13D]
uart = UartTransport(args.port, baudrate=args.baud)
try:
    print(json.dumps({f'0x{addr:04X}': f'0x{uart.read(addr):02X}'
                      for addr in addresses}, indent=2))
finally:
    uart.close()
