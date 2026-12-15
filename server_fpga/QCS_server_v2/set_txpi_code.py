"""Set the absolute TX phase interpolator code on a test04 node."""
import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / "python"))
from uart_transport import UartTransport


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True, help="USB UART port, e.g. /dev/ttyUSB0 or COM3")
    parser.add_argument("--baud", type=int, default=921600)
    parser.add_argument("code", type=int, choices=range(128), metavar="CODE")
    args = parser.parse_args()
    uart = None
    try:
        uart = UartTransport(args.port, baudrate=args.baud)
        print(json.dumps(uart.set_phase_code(args.code)))
    except Exception as exc:
        parser.exit(1, f"TX PI command failed: {exc}\n")
    finally:
        if uart is not None:
            uart.close()


if __name__ == "__main__":
    main()
