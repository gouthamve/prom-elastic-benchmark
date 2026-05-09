#!/usr/bin/env bash
# Force Prometheus head→blocks flush, measure on-disk size, write result row.
# Usage: scripts/measure-prom.sh <wall_clock_seconds>

set -euo pipefail

WALL_CLOCK_S="${1:-0}"
PROM_CONTAINER="${PROM_CONTAINER:-pb-prometheus}"
PROM_URL="${PROM_URL:-http://localhost:9090}"
RESULTS_DIR="${RESULTS_DIR:-./results}"
mkdir -p "$RESULTS_DIR"

human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1"; }

echo "[prom] Pre-snapshot du..."
PROM_BYTES_PRE=$(docker exec "$PROM_CONTAINER" du -sb /prometheus | awk '{print $1}')

echo "[prom] Triggering tsdb/snapshot to flush head/WAL into blocks..."
SNAP_NAME=$(curl -sf -XPOST "${PROM_URL}/api/v1/admin/tsdb/snapshot" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["name"])')
echo "       snapshot: ${SNAP_NAME}"
PROM_SNAP_BYTES=$(docker exec "$PROM_CONTAINER" du -sb "/prometheus/snapshots/${SNAP_NAME}" | awk '{print $1}')

echo "[prom] Post-snapshot du..."
PROM_BYTES_POST=$(docker exec "$PROM_CONTAINER" du -sb /prometheus | awk '{print $1}')

# Canonical sample count from Prom's own /metrics endpoint (no self-scrape needed).
# We read the in-process counters directly — Prom doesn't have to be scraping itself.
PROM_METRICS=$(curl -sf "${PROM_URL}/metrics")
PROM_SAMPLES=$(echo "$PROM_METRICS" \
  | awk '/^prometheus_tsdb_head_samples_appended_total\{type="float"\} / {printf "%d\n", $2; exit}')
PROM_SERIES=$(echo "$PROM_METRICS" \
  | awk '/^prometheus_tsdb_head_series / {printf "%d\n", $2; exit}')
PROM_SAMPLES="${PROM_SAMPLES:-0}"
PROM_SERIES="${PROM_SERIES:-0}"

# Compute bytes/dp using the snapshot (blocks-only) bytes and the appended samples.
BPD=$(python3 -c "print(${PROM_SNAP_BYTES} / max(${PROM_SAMPLES}, 1))")

echo
echo "==== prometheus result ===="
printf "  wall-clock        : %s s (%s min)\n" "$WALL_CLOCK_S" "$((WALL_CLOCK_S / 60))"
printf "  data points       : %s\n" "$PROM_SAMPLES"
printf "  head series       : %s\n" "$PROM_SERIES"
printf "  on-disk pre-snap  : %s (%s bytes)\n" "$(human "$PROM_BYTES_PRE")" "$PROM_BYTES_PRE"
printf "  on-disk post-snap : %s (%s bytes)\n" "$(human "$PROM_BYTES_POST")" "$PROM_BYTES_POST"
printf "  snapshot only     : %s (%s bytes)\n" "$(human "$PROM_SNAP_BYTES")" "$PROM_SNAP_BYTES"
printf "  bytes/dp (blocks) : %s\n" "$BPD"

# Write result row for `make compare`.
{
  echo "backend=prometheus"
  echo "wall_clock_s=$WALL_CLOCK_S"
  echo "data_points=$PROM_SAMPLES"
  echo "head_series=$PROM_SERIES"
  echo "bytes_pre_snapshot=$PROM_BYTES_PRE"
  echo "bytes_post_snapshot=$PROM_BYTES_POST"
  echo "bytes_snapshot_only=$PROM_SNAP_BYTES"
  echo "bytes_per_dp=$BPD"
  echo "snapshot=$SNAP_NAME"
  echo "timestamp=$(date -u +%FT%TZ)"
} > "$RESULTS_DIR/prom.env"

echo
echo "Result written to $RESULTS_DIR/prom.env"
