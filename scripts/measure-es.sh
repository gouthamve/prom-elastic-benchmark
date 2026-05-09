#!/usr/bin/env bash
# Force-merge Elasticsearch metrics indices, measure on-disk size, write result row.
# Usage: scripts/measure-es.sh <wall_clock_seconds>

set -euo pipefail

WALL_CLOCK_S="${1:-0}"
ES_CONTAINER="${ES_CONTAINER:-pb-elasticsearch}"
ES_URL="${ES_URL:-http://localhost:9200}"
RESULTS_DIR="${RESULTS_DIR:-./results}"
mkdir -p "$RESULTS_DIR"

human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1"; }

echo "[es] Pre-forcemerge du..."
ES_BYTES_PRE=$(docker exec "$ES_CONTAINER" du -sb /usr/share/elasticsearch/data | awk '{print $1}')

echo "[es] _forcemerge?max_num_segments=1 across metrics-*  (this can take a while)..."
curl -sf -XPOST "${ES_URL}/metrics-*/_forcemerge?max_num_segments=1&wait_for_completion=true" >/dev/null

echo "[es] _refresh + _flush..."
curl -sf -XPOST "${ES_URL}/_refresh" >/dev/null
curl -sf -XPOST "${ES_URL}/_flush" >/dev/null

echo "[es] Post-forcemerge du..."
ES_BYTES_POST=$(docker exec "$ES_CONTAINER" du -sb /usr/share/elasticsearch/data | awk '{print $1}')

ES_DOCS=$(curl -sf "${ES_URL}/metrics-*/_count" | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])')

BPD=$(python3 -c "print(${ES_BYTES_POST} / max(${ES_DOCS}, 1))")

echo
echo "==== elasticsearch result ===="
printf "  wall-clock        : %s s (%s min)\n" "$WALL_CLOCK_S" "$((WALL_CLOCK_S / 60))"
printf "  docs (data points): %s\n" "$ES_DOCS"
printf "  on-disk pre-merge : %s (%s bytes)\n" "$(human "$ES_BYTES_PRE")" "$ES_BYTES_PRE"
printf "  on-disk post-merge: %s (%s bytes)\n" "$(human "$ES_BYTES_POST")" "$ES_BYTES_POST"
printf "  bytes/dp          : %s\n" "$BPD"
printf "\n  index breakdown:\n"
curl -sf "${ES_URL}/_cat/indices/metrics-*?h=index,docs.count,store.size&v" | sed 's/^/    /'

# Write result row for `make compare`.
{
  echo "backend=elasticsearch"
  echo "wall_clock_s=$WALL_CLOCK_S"
  echo "data_points=$ES_DOCS"
  echo "bytes_pre_forcemerge=$ES_BYTES_PRE"
  echo "bytes_post_forcemerge=$ES_BYTES_POST"
  echo "bytes_per_dp=$BPD"
  echo "timestamp=$(date -u +%FT%TZ)"
} > "$RESULTS_DIR/es.env"

echo
echo "Result written to $RESULTS_DIR/es.env"
