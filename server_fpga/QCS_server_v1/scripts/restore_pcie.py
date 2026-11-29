"""Re-enumerate only the server FPGA after volatile JTAG programming."""
import argparse
import json
import mmap
import os
from pathlib import Path
import struct
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()
    device = Path('/sys/bus/pci/devices/0000:ab:00.0')
    if device.joinpath('vendor').read_text().strip() != '0x10ee' or \
            device.joinpath('device').read_text().strip() != '0x9031':
        raise RuntimeError('Expected server FPGA 10ee:9031 at 0000:ab:00.0')
    upstream_rescan = device.resolve().parent/'rescan'
    if not upstream_rescan.is_file():
        raise RuntimeError('Upstream bridge rescan attribute is missing')
    nodes = list(Path('/dev').glob('xdma0_*'))
    if nodes:
        users = subprocess.run(['fuser', *map(str, nodes)], capture_output=True, text=True)
        if users.returncode == 0:
            raise RuntimeError('Close active XDMA clients first: '+users.stdout.strip())
    if args.dry_run:
        print(json.dumps({'device': str(device), 'remove': str(device/'remove'),
                          'rescan': str(upstream_rescan), 'hardware_writes': False}, indent=2))
        return
    if os.geteuid() != 0:
        raise SystemExit('Run this recovery script with sudo; PCIe sysfs writes require root.')
    device.joinpath('remove').write_text('1\n')
    upstream_rescan.write_text('1\n')
    deadline = time.monotonic()+15
    while time.monotonic() < deadline:
        if device.joinpath('driver').is_symlink() and Path('/dev/xdma0_user').exists():
            break
        time.sleep(.2)
    else:
        raise RuntimeError('FPGA/XDMA did not return after rescan')
    if device.joinpath('driver').resolve().name != 'xdma':
        raise RuntimeError('Server FPGA did not bind to XDMA')
    fd = os.open('/dev/xdma0_user', os.O_RDONLY | os.O_SYNC)
    try:
        with mmap.mmap(fd, 4096, flags=mmap.MAP_SHARED, prot=mmap.PROT_READ) as memory:
            identity = struct.unpack_from('<I', memory, 0)[0]
    finally:
        os.close(fd)
    if identity != 0x51434C4B:
        raise RuntimeError(f'Unexpected clock bridge identity after rescan: 0x{identity:08X}')
    print(json.dumps({'restored': True, 'device': device.name, 'driver': 'xdma',
                      'clock_bridge_identity': f'0x{identity:08X}'}, indent=2))


if __name__ == '__main__':
    main()
