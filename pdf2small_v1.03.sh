#!/usr/bin/env bash
# Usage: ./pdf2range_parallel.sh input.pdf output.pdf [jobs]
# Example: ./pdf2range_parallel.sh input.pdf output.pdf 8
#
# Requirements:
#   sudo apt install poppler-utils img2pdf parallel
#
# This searches many DPI/quality combinations in parallel and tries to find
# an output between 6 MiB and 7.5 MiB. If no exact fit is found, it writes
# the closest result.

set -euo pipefail

INPUT="${1:-input.pdf}"
OUTPUT="${2:-output.pdf}"
JOBS="${3:-$(nproc)}"

MIN_BYTES=$((6 * 1024 * 1024))   # 6.0 MiB
MAX_BYTES=7864320                # 7.5 MiB

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

export INPUT WORKDIR MIN_BYTES MAX_BYTES

run_one() {
  local dpi="$1"
  local quality="$2"
  local prefix="$WORKDIR/d${dpi}_q${quality}"
  local out="$WORKDIR/d${dpi}_q${quality}.pdf"

  rm -f "${prefix}"-* "$out" 2>/dev/null || true

  if ! pdftoppm -r "$dpi" "$INPUT" "$prefix" -jpeg -jpegopt "quality=$quality" >/dev/null 2>&1; then
    return 0
  fi

  shopt -s nullglob
  local imgs=( "${prefix}"-*.jpg )
  shopt -u nullglob
  if [ "${#imgs[@]}" -eq 0 ]; then
    return 0
  fi

  if ! img2pdf "${imgs[@]}" -o "$out" >/dev/null 2>&1; then
    rm -f "${prefix}"-* "$out" 2>/dev/null || true
    return 0
  fi

  local size
  size=$(wc -c < "$out")
  local mib
  mib=$(awk "BEGIN {printf \"%.2f\", $size/1024/1024}")

  echo "Tried dpi=$dpi quality=$quality -> $size bytes (${mib} MiB)"

  if [ "$size" -ge "$MIN_BYTES" ] && [ "$size" -le "$MAX_BYTES" ]; then
    echo "HIT|$size|$out|$dpi|$quality"
  else
    local diff
    if [ "$size" -lt "$MIN_BYTES" ]; then
      diff=$((MIN_BYTES - size))
    else
      diff=$((size - MAX_BYTES))
    fi
    echo "MISS|$diff|$size|$out|$dpi|$quality"
  fi
}
export -f run_one

COMBOS="$WORKDIR/combos.txt"
RESULTS="$WORKDIR/results.txt"

{
  for dpi in 600 500 400 350 300; do
    for quality in 100 90 80 70 60 50 40; do
      printf '%s %s\n' "$dpi" "$quality"
    done
  done
} > "$COMBOS"

parallel --jobs "$JOBS" --colsep ' ' run_one {1} {2} :::: "$COMBOS" | tee "$RESULTS"

hit_line="$(grep '^HIT|' "$RESULTS" | sort -t'|' -k2,2n | head -n1 || true)"
if [ -n "$hit_line" ]; then
  IFS='|' read -r _ size out dpi quality <<< "$hit_line"
  cp "$out" "$OUTPUT"
  mib=$(awk "BEGIN {printf \"%.2f\", $size/1024/1024}")
  echo "Done: wrote $OUTPUT (${mib} MiB) using dpi=$dpi quality=$quality"
  exit 0
fi

miss_line="$(grep '^MISS|' "$RESULTS" | sort -t'|' -k2,2n | head -n1 || true)"
if [ -n "$miss_line" ]; then
  IFS='|' read -r _ diff size out dpi quality <<< "$miss_line"
  cp "$out" "$OUTPUT"
  mib=$(awk "BEGIN {printf \"%.2f\", $size/1024/1024}")
  echo "No exact fit found. Wrote closest result: $OUTPUT (${mib} MiB) using dpi=$dpi quality=$quality"
  exit 0
fi

echo "Failed to create output PDF" >&2
exit 1
