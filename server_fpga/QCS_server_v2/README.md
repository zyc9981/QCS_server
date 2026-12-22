# QCS_server_v2 — PCIe-controlled raw GTY transmitter

This image uses the server's existing XDMA PCIe link for all runtime FPGA
control. UART is not used. It retains the server PCIe U24 I²C path, J17 pin-1
clock forwarding, and J17 pin-15 pump pulse output. It adds the raw 25.78125
Gb/s GTY pattern transmitter on J7 TX1 and absolute TXPIPPM code control.
The former QSFP3 TX2 / QSFP4 RX2 Aurora datapaths are not instantiated.

The GTY is configured as GTY228 lane 0 (J7 TX1, AE9/AE8), with the U41
161.1328125 MHz reference on AD11/AD10 and QPLL1. The board's U24 clock
profile is not loaded by the FPGA image. The existing PCIe Si5341 bridge
command format and its management route remain in place; verify the selected
U24/U41 profiles and physical mux route on the board before tuning.

## Linux PCIe controls

Controls use `/dev/xdma0_user`, requiring access to the XDMA device (normally
root or an appropriate udev permission). The client checks the `QCLK` bridge
signature and the `QCS2` extension signature before writing. It never
reprograms the FPGA and never retries a command whose completion is uncertain.

```bash
python3 fpga_control.py
python3 server_fpga/QCS_server_v2/pcie_control.py status
python3 server_fpga/QCS_server_v2/pcie_control.py pattern 2 2
python3 server_fpga/QCS_server_v2/pcie_control.py phase 16
python3 server_fpga/QCS_server_v2/pcie_control.py tx-driver 24 80
python3 server_fpga/QCS_server_v2/pcie_control.py u24-read 0x30d
python3 server_fpga/QCS_server_v2/pcie_control.py load-profile --dry-run
python3 server_fpga/QCS_server_v2/pcie_control.py load-profile
python3 server_fpga/QCS_server_v2/pcie_control.py u24-set-ppm \
  --nominal-numerator 0xYOUR_REVIEWED_44_BIT_N1_BASELINE --ppm 0.3
```

`load-profile` applies the packaged `HTG930_server_v2_U24-HTGU24-Registers.txt`
to U24 at 7-bit address `0x75` through mux mask `0x02`. It checks the Si5341
identity first, honors the profile's 300 ms settling delay, and requires a
successful I²C completion acknowledgement for every register write. On a
timeout or NACK it stops and reports the last acknowledged row; do not blindly
restart a partial profile load. Completion confirms I²C write acknowledgements,
not register readback or physical output frequency. `--dry-run` validates and
summarizes the profile without opening the XDMA device or writing hardware.

`pattern N_LOW N_HIGH` selects continuous zero/one run lengths from 1 to
65535 bits. Completion means the new pattern was acknowledged in the GTY TX
user-clock domain. `phase CODE` writes an absolute PI code in 0..127; the
reported success includes DRP register readback, not optical phase measurement.
`tx-driver DIFFCTRL MAINCURSOR` sets the two GTY output driver controls
together.
`TXDIFFCTRL` accepts 0..31, and `TXMAINCURSOR` accepts 52, 56, 60, 64, 68,
72, 76, or 80. Power-up values remain 24 and 80. The command is rejected
unless TX is ready and is acknowledged only after the values reach the GTY
control inputs in the TX user-clock domain. This is not an electrical swing,
eye-opening, or BER measurement.

`fpga_control.py` opens a standalone Tk GUI for the v2 image. It controls
pattern, absolute PIPPM, and TX driver controls over PCIe, and pump repetition
rate/pulse width over JTAG/VIO. The driver controls default to 24/80 and are
not applied until requested. The pump width defaults to one serializer bit and is not applied
until requested. Status and acknowledgements are read-only displays. The GUI
uses the matching v2 `.ltx`, Vivado at `/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado`,
the local `hw_server` on port 3121, and target `*210249AE83E1*`. Opening it does
not change FPGA settings. Pump settings can briefly pause the output when
applied.

The U24 PPM command requires the reviewed server N1 baseline and limits
`|ppm|` to 200. It reads the upper nibble, writes the six N1 bytes using the
existing PCIe I²C bridge, verifies those bytes, then sends the update command.
It reports register-write/readback success, not physical output frequency.
If a PCIe/I²C operation times out, inspect status before issuing another.

The BAR register map is:

| Offset | Access | Meaning |
| --- | --- | --- |
| `0x00` | R | Existing `QCLK` identity (`0x51434C4B`) |
| `0x04` | R | Existing U24 bridge status |
| `0x08` | R/W | Existing U24 bridge lock request |
| `0x0C`, `0x10` | R/W | Existing U24 command low/high payload |
| `0x14` | W | Existing U24 start key `0xC10C` |
| `0x18`, `0x1C` | R/W | Pattern `N_LOW`, `N_HIGH` |
| `0x20` | W | Pattern commit key `PAT1` (`0x50415431`) |
| `0x24` | R | Pattern busy/reject/ack status |
| `0x28` | R/W | Absolute TX PI code, 0..127 |
| `0x2C` | W/R | PI commit key `PI11` (`0x50493131`); busy/reject status |
| `0x30` | R | PI DRP code/valid/override/fault/busy/ack status |
| `0x34` | R | PCIe extension identity `QCS2` (`0x51435332`) |
| `0x38` | R | TX driver capability `SWNG` (`0x53574E47`) |
| `0x3C` | R/W | Staged driver config: main cursor in bits 11:5, diff control in bits 4:0 |
| `0x40` | R/W | Write `SWG1` (`0x53574731`) to commit; read busy/reject/ack/ready/applied status |

## Build

The build reuses the commissioned v1 XDMA IP configuration in an isolated
project copy. It does not edit the v1 project, connect to Hardware Manager,
or program a board.

```bash
python3 server_fpga/QCS_server_v2/scripts/prepare_pcie_project.py
/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado -mode batch -nolog -nojournal \
  -source server_fpga/QCS_server_v2/scripts/build.tcl
```

Successful routed timing/DRC checks produce `artifacts/QCS_server_v2.bit`,
its matching `.ltx`, routed checkpoint, and reports in
`reports/QCS_server_v2_pcie/`. The prior UART image is retained with the
`QCS_server_v2_uart` artifact basename.
