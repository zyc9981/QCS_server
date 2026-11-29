# QCS_server_v1: server clock plus configurable pulse output

This is a Linux **server** FPGA build for the HTG-930 / VU9P. It derives from
the commissioned `hh_u24_out9_j17_timetagger` integrated design. It retains
the controller, PCIe/XDMA, Aurora/QSFP, Si5341 control, passive frequency
monitor and existing J17 pin-1 clock forwarding. The source snapshot and
build copy live here; the commissioned project's files are not edited.

See [RESULTS.md](RESULTS.md) for the completed build, timing, simulation and
remaining bench checks.
See [DEPLOYMENT.md](DEPLOYMENT.md) for the successful server load and live readback.

## Outputs and settings

| Connection | Function |
| --- | --- |
| J17 pin 1 (BB16), pin 2 GND | Existing forwarded U24 OUT9 clock |
| J17 pin 15 (BC19), pin 16 GND | New configurable pulse output |

BC19 is a serializer-capable **HP bank-66** pin. Schematic sheet 16 shows
its VCCO connected to `VADJ_FMC_C`, the same adjustable rail used by bank 67.
The implemented electrical settings are LVCMOS18, 8 mA, FAST slew. J17 has
10 kOhm pull-ups and no dedicated 50 Ohm line driver. Digital implementation
timing does not establish the waveform at a terminated instrument input;
check with a suitable high-impedance probe or use an appropriate external
buffer/level adapter.

The new branch uses a separate MMCM: nominal 10 MHz input, 1200 MHz VCO,
600 MHz DDR clock, 150 MHz parallel word clock, and **1.2 Gbit/s** serialization.
One pulse bit is nominally **5/6 ns = 0.833333 ns**. This grid permits more
exact integer reference multiples than 1.25 Gbit/s would.

| `rep_multiplier` | Nominal repetition rate | Bits per period |
| --- | --- | --- |
| 1 | 10 MHz | 120 |
| 2 | 20 MHz | 60 |
| 3 | 30 MHz | 40 |
| 4 | 40 MHz | 30 |
| 5 (default) | 50 MHz | 24 |
| 6 | 60 MHz | 20 |
| 8 | 80 MHz | 15 |
| 10 | 100 MHz | 12 |
| 12 | 120 MHz | 10 |

`pulse_bits` must be an integer from 1 to `bits_per_period - 1`. At 50 MHz,
1 bit gives 0.833 ns high; 2 bits give 1.667 ns; 3 bits give 2.5 ns.
The serializer emits continuous bits across all eight-bit word boundaries;
it does not round each pulse or period to a whole word. Unsupported
multipliers are rejected instead of approximated with timing jitter.
Actual frequency and bit duration follow the Si5341 reference's adjustment.

The pulse output starts **disabled**, with multiplier 5 and width 1 selected.
The passive meter must confirm a 10 MHz OUT9 within +/-1000 ppm and the new
MMCM must lock before pulses can be enabled. This takes about two seconds
after a newly loaded image. At the startup 20 MHz Si5341 plan, or on loss of
reference, the new MMCM remains in reset and the pulse output is low.
This guard reads the existing meter; it does not initialize or tune Si5341.
Configuration changes pause the pulse stream for eight parallel words;
updates are not phase continuous and may interrupt a pulse in progress.

## Runtime control

From the `QCS_server` directory, with QCS_server_v1 already loaded:

```bash
python server_pulse_control.py status
python server_pulse_control.py set --rep-multiplier 5 --pulse-bits 1 --enable
python server_pulse_control.py set --rep-multiplier 5 --pulse-bits 2 --enable
python server_pulse_control.py set --rep-multiplier 5 --pulse-bits 1 --disable
```

The standalone tool attaches to server cable `210249AE83E1` and only
accesses the new pulse VIO. It never programs the FPGA, tunes Si5341 or
changes QSFP settings. `--target`, `--hw-server`, `--vivado`, and `--probes`
override the connection defaults. The command exits after readback; the
selected output continues until reconfigured, reference loss, or FPGA reset.

`python_controller` now selects this package's `QCS_server_v1.ltx` by default.
Start it normally after loading the image:

```bash
python python_controller.py
```

`QSFP_PROBES_FILE` can override that default for an intentionally selected
alternative image. The existing `QSFPModeControl` object also exposes:

```python
control.configure_pulses(rep_multiplier=5, pulse_bits=1, enabled=True)
control.pulse_status()
control.configure_pulses(rep_multiplier=5, pulse_bits=1, enabled=False)
```

Use the controller's existing object when it owns JTAG; the standalone tool
uses the same ownership lock and refuses concurrent access. These methods
are an API, not additional GUI widgets. Pulse command errors do not invoke
the QSFP transmitter's emergency-off action. Existing QSFP operations retain
their original error handling.

## Build and programming

Vivado 2025.2 with a VU9P synthesis/implementation license is required.

```bash
bash server_fpga/QCS_server_v1/scripts/build.sh
```

`prepare_project.py --baseline /path/to/u24_clock_control_j17_output` selects
a different location for the commissioned project/IP caches. All work is in
this package's `build/` directory. The prepared project must remain available
to rebuild the vendor IP. Top-level RTL and constraints are kept in `rtl/`
and `constraints/`; build scripts never connect to hardware.

Successful timing-checked builds produce:

- `artifacts/QCS_server_v1.bit`
- `artifacts/QCS_server_v1.ltx`
- `artifacts/QCS_server_v1_routed.dcp`
- `artifacts/manifest.json` with source/artifact SHA-256 hashes

Programming is a separate operation. Close `python_controller`, other JTAG
owners and XDMA clients first: loading an image resets the FPGA interfaces.
The following script programs volatile configuration only; it performs no
Si5341 initialization and no flash/NVM programming:

```bash
/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado -mode batch -nolog -nojournal \
  -source server_fpga/QCS_server_v1/scripts/program.tcl
```

Re-establish the normal server PCIe/XDMA connection after programming using
the existing server procedure, then select the commissioned 10 MHz clock
plan before enabling the pulse output.

If register reads return `0xFFFFFFFF` after a reload, with acquisition clients
closed, recover only the server FPGA's PCIe function with:

```bash
sudo python3 server_fpga/QCS_server_v1/scripts/restore_pcie.py
```

This validates the server device, re-enumerates its upstream PCIe bridge and
checks the XDMA clock-bridge identification register. `--dry-run` prints the
target paths without writing anything.

## Verification

`tests/pulse_pattern_tb.v` checks every supported multiplier/width combination,
serial-word boundary continuity, invalid requests, disabling and restart.
`tests/pulse_serializer_tb.v` checks the actual AMD OSERDESE3 simulation model.
`tests/test_pulse_control.py` exercises the real Tcl command procedures with
a VIO model, including 128-bit status transfer and the host parameter checks.

Run these checks with `bash server_fpga/QCS_server_v1/scripts/simulate.sh`
(set `QCS_PYTHON` to a Python with tkinter available). The isolated serializer
test uses `xelab --nospecify` to check bit ordering and nominal widths. Without
an SDF timing model, the vendor's default 100 ps specify arcs can shift
simulated edges at word boundaries; they are not measured device delays.
Routed setup/hold checks provide the implementation timing check, and an
oscilloscope is still required to establish the physical pulse shape.

The build collects timing, DRC, clocks, I/O, CDC and bus-skew reports under
`reports/`. Software simulation and routed timing cannot verify pulse shape,
output loading, physical jitter, or operation of the existing optical link
after programming. Those require bench measurements on the server board.
