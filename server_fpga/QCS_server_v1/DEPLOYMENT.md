# Server deployment — 2026-11-15

`QCS_server_v1.bit` and its matching `.ltx` were successfully loaded onto
the **server** VU9P through Digilent cable **210249AE83E1**. This is volatile
FPGA configuration; no flash/NVM or Si5341 configuration was written.

Live JTAG readback confirms:

- New pulse interface signature `PUL1` and 120 serial bits per reference cycle.
- `rep_multiplier = 5`: nominal **50 MHz**.
- `pulse_bits = 1`: nominal **0.833333 ns** high duration.
- `enabled`, `running`, `ready`, `reference_10mhz_valid`, `mmcm_locked`: all true.
- Applied period: 24 bits; error code: 0.
- The existing reference meter reports approximately 10 MHz before and after
  programming (10,000,023 / 10,000,024 counts per nominal U31 second).
- Existing startup-status readback matches the pre-load ready state.

The new signal is on **J17 pin 15 (BC19), referenced to pin 16 (GND)**.
J17 pins 1/2 retain the existing forwarded reference.

PCIe memory decoding reset during programming. The user ran
`scripts/restore_pcie.py` with sudo. Subsequent independent readback verified:

- FPGA `10ee:9031` at `0000:ab:00.0`, bound to `xdma`.
- `/dev/xdma0_user`, offset 0: **0x51434C4B** (`QCLK`).
- `/dev/xdma0_control`, offset 0: **0x1FC08006**.
- Pulse output remains enabled and MMCM-locked after recovery.

`qsfp_mode_control.py` now uses this image's probes by default when
`python_controller` starts. The controller was not launched automatically.
Standalone pulse controls are available through `server_pulse_control.py`.

Evidence: `reports/live_programming.log`, `live_after_programming.log`,
`live_pulse_status.json`, `live_pcie_status.json`, and `deployment.json`.
Artifact hashes are recorded in `artifacts/manifest.json`.

The analog waveform, actual pulse width/jitter and full optical/DMA data
transfer still require bench checks; JTAG settings and PCIe identification
readback do not measure the waveform at the header.
