#!/usr/bin/env bash
set -euo pipefail
qcs_package="$(cd "$(dirname "$0")/.." && pwd)"
qcs_bin="${QCS_VIVADO_BIN:-/home/alzhu/vivado_dl/2025.2/Vivado/bin}"
qcs_python="${QCS_PYTHON:-python3}"
qcs_work="$(mktemp -d /tmp/qcs_server_v1_sim.XXXXXX)"
trap 'rm -rf "$qcs_work"' EXIT
mkdir -p "$qcs_package/reports"
cd "$qcs_work"
iverilog -g2012 -s pulse_pattern_tb -o pattern \
    "$qcs_package/rtl/pulse_pattern.v" "$qcs_package/tests/pulse_pattern_tb.v"
vvp pattern > "$qcs_package/reports/pattern_simulation.log"
"$qcs_bin/xvlog" "$qcs_package/rtl/pulse_pattern.v" \
    "$qcs_package/rtl/server_pulse_output.v" \
    "$qcs_package/tests/pulse_clock_tb.v" "$qcs_package/tests/pulse_serializer_tb.v" \
    "$qcs_bin/../data/verilog/src/glbl.v" > compile.log 2>&1
# Pure bit ordering/width test. No SDF is present, so ignore the vendor's
# default specify propagation delays; they are not a board timing prediction.
"$qcs_bin/xelab" --nospecify --timescale 1ns/1fs -L unisims_ver -L secureip \
    pulse_serializer_tb glbl -s serializer > elaborate_serializer.log 2>&1
"$qcs_bin/xsim" serializer -runall > "$qcs_package/reports/serializer_functional_simulation.log" 2>&1
"$qcs_bin/xelab" --timescale 1ns/1fs -L unisims_ver -L secureip \
    pulse_clock_tb glbl -s clock_chain > elaborate_clock.log 2>&1
"$qcs_bin/xsim" clock_chain -runall > "$qcs_package/reports/clock_simulation.log" 2>&1
"$qcs_python" - "$qcs_package/reports" <<'PY'
from pathlib import Path
import sys
for name in ('pattern_simulation.log','serializer_functional_simulation.log','clock_simulation.log'):
    text=(Path(sys.argv[1])/name).read_text()
    if 'PASS:' not in text or 'Fatal:' in text or 'ERROR:' in text:
        raise SystemExit('Simulation failed: '+name+'\n'+text)
    print(next(line for line in text.splitlines() if 'PASS:' in line))
PY
PYTHONPYCACHEPREFIX="$qcs_work/pycache" "$qcs_python" -m unittest discover \
    -s "$qcs_package/tests" -p 'test_*.py' -v
