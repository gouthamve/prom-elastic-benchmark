#!/usr/bin/env bash
# Read the collector's self-telemetry to get exact data-point counts emitted to each exporter.
# The collector exposes Prometheus metrics on :8888 (configured in otelcol.yaml).

set -euo pipefail

PORT="${OTELCOL_TELEMETRY_PORT:-8888}"

if ! curl -sf "http://localhost:${PORT}/metrics" >/tmp/otelcol.metrics 2>/dev/null; then
  echo "ERROR: collector telemetry endpoint http://localhost:${PORT}/metrics not reachable." >&2
  echo "       (only useful while the collector is still running)" >&2
  exit 1
fi

# otelcol_exporter_sent_metric_points{exporter="..."} is the canonical counter.
echo "== exporter sent metric points =="
grep -E '^otelcol_exporter_sent_metric_points\{' /tmp/otelcol.metrics \
  | awk -F'[{}]' '{print $2 " " $NF}' \
  | sort

echo
echo "== exporter failed metric points =="
grep -E '^otelcol_exporter_send_failed_metric_points\{' /tmp/otelcol.metrics \
  | awk -F'[{}]' '{print $2 " " $NF}' \
  | sort || true

echo
echo "== analytic expectation =="
# builtin/hostmetrics emits N data points per instance per interval.
# Compute from the scenario JSON (24 metric kinds, multiple datapoints each).
echo "Expected total data-points (analytic):"
echo "  scale × intervals × points_per_scrape"
echo "  10000 × ((end_time - start_time) / interval) × <see scenario>"
