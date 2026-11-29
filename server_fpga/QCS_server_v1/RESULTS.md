# QCS_server_v1 build and verification

Completed offline on 2026-11-15 with Vivado 2025.2 for
`xcvu9p-flgb2104-2-e`. The build phase did not access hardware. The image
was subsequently loaded and enabled; see [DEPLOYMENT.md](DEPLOYMENT.md).

## Final artifacts

- `artifacts/QCS_server_v1.bit` (80,159,239 bytes)
- `artifacts/QCS_server_v1.ltx` (445,681 bytes)
- `artifacts/QCS_server_v1_routed.dcp`
- `artifacts/manifest.json` (SHA-256 of bitstream, probes, RTL and constraints)

The image extends the commissioned server integrated design
`hh_u24_out9_j17_timetagger`, not either Windows-node clock image.
Only its copied top-level module and passive diagnostic wrapper were
extended; `reports/source_comparison.json` records the comparison.
Existing controller, PCIe/XDMA, Aurora/QSFP and I2C RTL are retained.

J17 pin 1/BB16 remains the forwarded reference. J17 pin 15/BC19 is the
new LVCMOS18 pulse output, with pin 16 as ground. Vivado confirms that
BC19 is in HP bank 66. The schematic connects that bank's VCCO to
`VADJ_FMC_C` (the same rail supplying the existing bank-67 output).

The 10 MHz reference drives a dedicated 1200 MHz MMCM VCO, 600 MHz DDR
serializer clock and 150 MHz word clock. The nominal bit duration is
0.833333 ns. At multiplier 5, one bit produces a nominal 50 MHz pulse train;
two bits produce a nominal 1.666667 ns high interval. The new output starts
disabled. Runtime controls and operating limits are in `README.md`.

## Routed implementation

- Setup WNS: **+0.216 ns**; TNS 0.
- Hold WHS: **+0.009 ns**; THS 0.
- No pulse-width timing violations.
- No unconstrained internal endpoints.
- No failed/unrouted/partially routed nets or node overlaps.
- Bitstream DRC: **0 errors**.
- All reported bus-skew constraints met.
- No critical CDC finding in the new pulse branch. The command mailbox's
  multi-bit synchronization warning is expected: the host holds its fields
  until acknowledgment, with four sampling/settling stages and bounded
  source-to-first-stage delay/skew. Applied values are read back afterward.

The final build registers its diagnostic `running` flag before crossing
clock domains. Incremental implementation reused over 99.9% of the preceding
placement/routing. Existing baseline methodology/CDC warnings, including
TIMING-7 on the independent Aurora clocks and overridden legacy max-delay
constraints, remain visible in the reports. These inherited paths were not
redesigned. The final setup/hold and bus-skew reports meet their constraints.

## Software checks

- Icarus Verilog: all **322 supported multiplier/width combinations**, including
  pulses spanning eight-bit words, invalid commands, disabling and restart.
- AMD OSERDESE3 functional model: 50 MHz/one bit and 80 MHz/two bits, including
  word boundaries. This test uses `--nospecify`: default vendor 100 ps specify
  arcs without SDF are not a calibrated device/board timing model. The initial
  default-specify diagnostic is retained separately in the reports directory.
- AMD MMCM/BUFG/OSERDESE3 chain: 10 MHz -> 600 MHz DDR -> 50 MHz output;
  unqualified startup reference and lost reference inhibit output and ready.
- Three Python/Tcl protocol tests: valid/invalid parameters, 128-bit status,
  applied readback and rejection of enabling without a ready reference.
- Python syntax, shell syntax and `git diff --check` passed.

## Bench work remaining

The matching bitstream/probes are now loaded. Check the waveform
with suitable probing/loading: actual voltage, rise/fall behavior, width,
repetition rate and jitter. Confirm the existing pin-1 reference and normal
server optical/PCIe operation after programming. Digital simulation and
timing closure do not establish the analog waveform at J17 or through a cable.
