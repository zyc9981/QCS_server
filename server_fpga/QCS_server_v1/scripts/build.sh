#!/usr/bin/env bash
set -euo pipefail
qcs_package="$(cd "$(dirname "$0")/.." && pwd)"
qcs_vivado="${QSFP_VIVADO:-/home/alzhu/vivado_dl/2025.2/Vivado/bin/vivado}"
python3 "$qcs_package/scripts/prepare_project.py" "$@"
mkdir -p "$qcs_package/reports"
cd "$qcs_package"
"$qcs_vivado" -mode batch -nolog -nojournal -source "$qcs_package/scripts/build.tcl" \
    > "$qcs_package/reports/build.log" 2>&1
"$qcs_vivado" -mode batch -nolog -nojournal -source "$qcs_package/scripts/review_routed.tcl" \
    > "$qcs_package/reports/review.log" 2>&1
python3 "$qcs_package/scripts/manifest.py"
