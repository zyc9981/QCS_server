#!/usr/bin/env python3
"""Plot PRBS31 mismatch histograms for the four newest raw RX captures.

Run from any directory with:
    python3 /home/zyc/QCS/QCS_server/prbs_error_captures/plot_prbs.py

The script has no third-party dependencies. It writes an SVG next to this file.
"""
from __future__ import annotations

import argparse
import html
import math
from pathlib import Path
import struct
import time


CAPTURE_DIR = Path(__file__).resolve().parent
CAPTURE_GLOB = "error_capture_*.bin"
CAPTURE_COUNT = 4
PRE_BITS = 8 * 128
POST_BITS = 65 * 128
LINE_RATE_BPS = 25_781_250_000


def _gray_to_binary(value: int) -> int:
    result = value
    shift = value >> 1
    while shift:
        result ^= shift
        shift >>= 1
    return result


def analyze_capture(path: Path) -> dict:
    """Decode one ERR1 capture and reproduce the monitor's PRBS31 analysis."""
    blob = path.read_bytes()
    expected_bytes = 32 + (PRE_BITS + POST_BITS) // 8
    if len(blob) != expected_bytes:
        raise ValueError(f"{path.name}: expected {expected_bytes} bytes, got {len(blob)}")
    header = blob[:32]
    if header[:4] != b"ERR1":
        raise ValueError(f"{path.name}: unknown capture format (missing ERR1 header)")
    words = struct.unpack(">8I", header)
    sequence = words[1]
    timestamp_gray = (words[3] << 32) | words[2]
    timestamp = _gray_to_binary(timestamp_gray)
    word_bit_index = (words[5] << 32) | words[4]
    status = words[7] & 0xF

    raw = blob[32:]
    bits = [(byte >> bit) & 1 for byte in raw for bit in range(8)]
    pre = bits[:PRE_BITS]
    post = bits[PRE_BITS:]

    pre_violations = [i for i in range(31, len(pre))
                      if pre[i] != (pre[i - 31] ^ pre[i - 28])]
    history = list(pre)
    expected = []
    for _ in post:
        bit = history[-31] ^ history[-28]
        history.append(bit)
        expected.append(bit)
    errors = [i for i, (got, want) in enumerate(zip(post, expected)) if got != want]

    return {
        "path": path,
        "sequence": sequence,
        "timestamp_200mhz_ticks": timestamp,
        "word_bit_index": word_bit_index,
        "status_flags": status,
        "clock_stalled": bool(status & 1),
        "userclk_active": bool(status & 2),
        "reset_done": bool(status & 4),
        "qpll1_locked": bool(status & 8),
        "prehistory_violations": len(pre_violations),
        "prehistory_clean": not pre_violations,
        "errors": errors,
        "error_count": len(errors),
        "post_bits": len(post),
        "error_rate": len(errors) / len(post) if post else 0.0,
        "first_error": errors[0] if errors else None,
        "last_error": errors[-1] if errors else None,
        "span_ns": ((errors[-1] - errors[0] + 1) / LINE_RATE_BPS * 1e9
                    if errors else 0.0),
    }


def histogram(record: dict, bin_ns: float) -> list[int]:
    period_ns = 1e9 / LINE_RATE_BPS
    duration_ns = record["post_bits"] * period_ns
    bins = [0] * math.ceil(duration_ns / bin_ns)
    for bit_offset in record["errors"]:
        index = min(int(bit_offset * period_ns / bin_ns), len(bins) - 1)
        bins[index] += 1
    return bins


def write_svg(records: list[dict], bin_ns: float, output: Path) -> None:
    colors = ("#2463a6", "#d35400", "#2e8b57", "#8e44ad")
    width = 1450
    left, right = 105, 1405
    top = 130
    panel_height = 190
    gap = 24
    panel_plot_height = 140
    period_ns = 1e9 / LINE_RATE_BPS
    plot_duration_ns = POST_BITS * period_ns
    bin_count = math.ceil(plot_duration_ns / bin_ns)
    hists = [histogram(record, bin_ns) for record in records]
    max_count = max((max(values, default=0) for values in hists), default=1)
    y_max = max(4, math.ceil(max_count / 4) * 4)
    height = top + len(records) * (panel_height + gap) + 70

    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" '
        f'width="{width}" height="{height}" viewBox="0 0 {width} {height}">',
        '<rect width="100%" height="100%" fill="white"/>',
        '<style>text{font-family:Arial,sans-serif;fill:#17212b}.small{font-size:13px}'
        '.title{font-size:19px;font-weight:bold}.grid{stroke:#e5e9ed;stroke-width:1}'
        '.axis{stroke:#46515c;stroke-width:1}</style>',
        f'<text x="{left}" y="28" class="title">PRBS mismatch histogram - latest {len(records)} captures</text>',
        f'<text x="{left}" y="51" class="small">Each value counts mismatches in a {bin_ns:g} ns bin (~{bin_ns*1e-9*LINE_RATE_BPS:.1f} transmitted bits).</text>',
        f'<text x="{left}" y="72" class="small">Time is from the start of the post-trigger window; mismatches are relative to the PRBS prediction.</text>',
    ]

    # A fixed, readable time scale shared by all panels.
    for row, (record, values) in enumerate(zip(records, hists)):
        y_top = top + row * (panel_height + gap)
        y_bottom = y_top + panel_plot_height
        seq = record["sequence"]
        summary = (f"Capture {seq}: {record['error_count']:,} errors "
                   f"({record['error_rate']*100:.1f}%), span {record['span_ns']:.1f} ns, "
                   f"prehistory violations {record['prehistory_violations']}")
        parts.append(f'<text x="{left}" y="{y_top-12}" class="small" font-weight="bold">{html.escape(summary)}</text>')

        for ytick in range(0, y_max + 1, max(1, y_max // 4)):
            y = y_bottom - ytick / y_max * panel_plot_height
            parts.append(f'<line x1="{left}" y1="{y:.1f}" x2="{right}" y2="{y:.1f}" class="grid"/>')
            parts.append(f'<text x="{left-12}" y="{y+4:.1f}" class="small" text-anchor="end">{ytick}</text>')
        for tick_ns in range(0, int(plot_duration_ns) + 1, 50):
            x = left + tick_ns / plot_duration_ns * (right - left)
            parts.append(f'<line x1="{x:.1f}" y1="{y_top}" x2="{x:.1f}" y2="{y_bottom}" class="grid"/>')
            if row == len(records) - 1:
                parts.append(f'<text x="{x:.1f}" y="{y_bottom+17}" class="small" text-anchor="middle">{tick_ns}</text>')

        points = []
        for i, count in enumerate(values):
            x = left + (i + 0.5) / bin_count * (right - left)
            y = y_bottom - count / y_max * panel_plot_height
            points.append(f'{x:.1f},{y:.1f}')
        parts.append(f'<polyline fill="none" stroke="{colors[row % len(colors)]}" stroke-width="1.5" points="{" ".join(points)}"/>')
        parts.append(f'<line x1="{left}" y1="{y_top}" x2="{left}" y2="{y_bottom}" class="axis"/>')
        parts.append(f'<line x1="{left}" y1="{y_bottom}" x2="{right}" y2="{y_bottom}" class="axis"/>')

    bottom = top + len(records) * (panel_height + gap)
    parts.append(f'<text x="{(left+right)/2}" y="{bottom+15}" class="small" text-anchor="middle">Time from start of post-trigger window (ns)</text>')
    parts.append(f'<text x="18" y="{top + len(records)*(panel_height+gap)/2}" class="small" transform="rotate(-90 18 {top + len(records)*(panel_height+gap)/2})" text-anchor="middle">Mismatches per bin</text>')
    parts.append('</svg>')
    output.write_text('\n'.join(parts), encoding='utf-8')


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bin-ns', type=float, default=1.0,
                        help='histogram bin width in ns (default: 1.0)')
    parser.add_argument('--output', type=Path, default=None,
                        help='output SVG path (default: latest_four_prbs_histogram.svg in this folder)')
    args = parser.parse_args()
    if not math.isfinite(args.bin_ns) or args.bin_ns <= 0:
        parser.error('--bin-ns must be a positive finite number')

    captures = sorted(CAPTURE_DIR.glob(CAPTURE_GLOB), key=lambda p: p.stat().st_mtime_ns, reverse=True)[:CAPTURE_COUNT]
    if not captures:
        parser.error(f'no {CAPTURE_GLOB} files found in {CAPTURE_DIR}')
    records = [analyze_capture(path) for path in captures]
    records.sort(key=lambda record: (record['timestamp_200mhz_ticks'], record['sequence']))
    output = args.output or (CAPTURE_DIR / 'latest_four_prbs_histogram.svg')
    write_svg(records, args.bin_ns, output)

    print(f'Plot: {output}')
    print(f'Bin width: {args.bin_ns:g} ns')
    for record in records:
        print(f"capture {record['sequence']}: {record['error_count']}/{record['post_bits']} "
              f"mismatches ({record['error_rate']*100:.2f}%), "
              f"span {record['span_ns']:.2f} ns, "
              f"prehistory violations {record['prehistory_violations']}, "
              f"clock_stalled={record['clock_stalled']}, "
              f"userclk_active={record['userclk_active']}, "
              f"reset_done={record['reset_done']}, qpll1_locked={record['qpll1_locked']}")


if __name__ == '__main__':
    main()
