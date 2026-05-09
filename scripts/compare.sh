#!/usr/bin/env bash
# Read results/prom.env and results/es.env, print a side-by-side comparison.
set -euo pipefail

RESULTS_DIR="${RESULTS_DIR:-./results}"
PROM_FILE="$RESULTS_DIR/prom.env"
ES_FILE="$RESULTS_DIR/es.env"

if [ ! -f "$PROM_FILE" ] || [ ! -f "$ES_FILE" ]; then
  echo "ERROR: need both $PROM_FILE and $ES_FILE — run \`make bench-prom\` and \`make bench-es\` first." >&2
  ls -la "$RESULTS_DIR" 2>/dev/null || true
  exit 1
fi

# Source each into a separate namespace.
pload() { local p; while IFS='=' read -r k v; do eval "${1}_${k}='${v}'"; done < "$2"; }
pload p "$PROM_FILE"
pload e "$ES_FILE"

human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1"; }

echo "================================================================"
echo "Sequential ingest comparison: prometheus 3.11.1 vs elasticsearch 9.4.0"
echo "================================================================"
printf "%-22s | %-20s | %-20s\n" "metric" "prometheus" "elasticsearch"
printf -- "-----------------------|----------------------|----------------------\n"
printf "%-22s | %-20s | %-20s\n" "wall-clock (s)"   "$p_wall_clock_s"     "$e_wall_clock_s"
printf "%-22s | %-20s | %-20s\n" "wall-clock (min)" "$((p_wall_clock_s/60))" "$((e_wall_clock_s/60))"
printf "%-22s | %-20s | %-20s\n" "data points"     "$p_data_points"      "$e_data_points"
printf "%-22s | %-20s | %-20s\n" "ingest rate (dp/s)" \
  "$(python3 -c "print(int(${p_data_points}/${p_wall_clock_s}))" 2>/dev/null || echo "?")" \
  "$(python3 -c "print(int(${e_data_points}/${e_wall_clock_s}))" 2>/dev/null || echo "?")"
printf "%-22s | %-20s | %-20s\n" "on-disk (post compact)" \
  "$(human "${p_bytes_snapshot_only:-0}")" \
  "$(human "${e_bytes_post_forcemerge:-0}")"
printf "%-22s | %-20s | %-20s\n" "bytes/dp"        "$p_bytes_per_dp"     "$e_bytes_per_dp"

echo
echo "ratios (es / prom):"
python3 -c "
p_t = ${p_wall_clock_s}
e_t = ${e_wall_clock_s}
p_b = ${p_bytes_snapshot_only:-0}
e_b = ${e_bytes_post_forcemerge:-0}
p_bpd = ${p_bytes_per_dp}
e_bpd = ${e_bytes_per_dp}
if p_t: print(f'  wall-clock    : {e_t/p_t:.2f}x')
if p_b: print(f'  on-disk       : {e_b/p_b:.2f}x')
if p_bpd: print(f'  bytes/dp      : {e_bpd/p_bpd:.2f}x')
print()
print('Elastic blog claim (high-card): ES ~3.75 b/dp, ~2.5x better than Prom.')
print(f'Our measured                  : ES {e_bpd:.2f} b/dp, prom {p_bpd:.2f} b/dp, ratio {e_bpd/p_bpd:.2f}x.')
"
