# prometheus-benchmark

A focused harness to **verify storage and ingest-time claims** in Elastic's [2026-05-07 blog post](https://www.elastic.co/search-labs/blog/elasticsearch-columnar-metrics-engine-30x-faster-prometheus): "Elasticsearch stores OTel metrics at 3.75 bytes per data point, ~2.5x less than Prometheus."

Scope:
- Prometheus 3.11.1 vs Elasticsearch 9.4.0 (no Mimir).
- Local Docker, single dev box.
- High-card scenario only: **10k hosts × 10s × 24 h = ~12.1 B data points, ~1.4 M active series.**
- **Sequential** runs: ingest into Prom alone, then into ES alone, comparing wall-clock time and bytes/dp directly.

## How it works

Each benchmark wipes both volumes, brings up both backends, and points the OTel collector at exactly *one* of them — so the wall-clock time and bytes-per-dp aren't muddied by simultaneous load on the other.

```
make bench-prom                  make bench-es
        │                                │
        ▼                                ▼
metricsgenreceiver           metricsgenreceiver
(builtin/hostmetrics,        (builtin/hostmetrics,
 scale=10000, 24h,            scale=10000, 24h,
 seed=123)                    seed=123)
        │                                │
   otlphttp/prom                  otlphttp/es
        │                                │
        ▼                                ▼
Prometheus 3.11.1            Elasticsearch 9.4.0
(--web.enable-otlp-receiver)   (POST /_otlp/v1/metrics
                                native OTLP endpoint)
```

Identical seed + identical config → identical data points → fair head-to-head.

## Versions pinned

- Prometheus **3.11.1** (matches the blog)
- Elasticsearch **9.4.0** (matches the blog)
- `elastic/metricsgenreceiver` **v1.0.10** (pre-built `darwin_arm64` binary)

## Resource expectations (per backend)

- Total data points: 1.4M series × (86400 / 10) intervals = ~**12.1 B points** (24 h).
- Disk per backend: at Prom's typical ~2 b/dp ≈ 24 GB; at Elastic's claimed 3.75 b/dp ≈ 45 GB. Reserve **~80 GB free** per run.
- **Only one backend runs at a time** — `bench-prom` brings up Prometheus alone, `bench-es` brings up Elasticsearch alone. The other container is stopped, so all of Docker Desktop's memory budget is available to the backend under test.
- ES sizing: defaults to **32 GB container RAM** (`mem_limit: 32g`) with **16 GB JVM heap** (`-Xms16g -Xmx16g`). This is the ES default 50%-of-RAM rule. Override either: `ES_MEM=64g ES_HEAP=32g make bench-es` to match the blog's likely c8g.8xlarge sizing. Requires Docker Desktop memory ≥ container memory + Prom + OS overhead.
- Wall-clock per backend: bounded by single-backend ingest throughput. Smoke run will give a real ingest-rate datapoint to extrapolate from.

## Usage

```bash
# 0. Start Docker Desktop. Then:
make build              # downloads ./bin/otelcol (one-time)

# 1. Sanity-check the pipeline against each backend (~seconds each)
make smoke-prom
make status
make smoke-es
make status

# 2. Real run, sequentially
make bench-prom         # nukes everything → ingest into Prom only → measures
make bench-es           # nukes everything → ingest into ES only → measures
make compare            # side-by-side wall-clock + bytes/dp table
```

`bench-prom` and `bench-es` each:
1. Run `make nuke` (wipes Prom and ES volumes — clean slate).
2. Bring backends up and wait for healthy.
3. Time the otelcol run wall-clock from start to exit (collector exits when 3 simulated days are emitted *and* its sending queue has drained).
4. Force compaction (`tsdb/snapshot` for Prom, `_forcemerge?max_num_segments=1` for ES).
5. Write `results/{prom,es}.env` with wall-clock + sample count + bytes/dp.

`make compare` reads both `results/*.env` files and prints the comparison table.

## Fairness levers

The harness keeps the two runs as comparable as possible without "tuning":

- **Identical generated data**: same scenario, same scale, same seed, same time range — both runs ingest exactly the same ~14.7 B data points. ES uses its native `POST /_otlp/v1/metrics` endpoint (ES 9.2+) so the data lands directly in the columnar TSDS engine via server-side mapping. The Prom path uses Prom's `--web.enable-otlp-receiver` OTLP endpoint. Both backends are fed by `otlphttp` exporters with identical batch + sending-queue settings — fully symmetric pipeline.
- **Compaction is forced before measurement** — bytes/dp is reported post-compaction. Pre-compaction sizes are also printed for transparency, since the blog doesn't say which they used.
- **Counters**: hostmetrics has gauges + cumulative sums (no histograms). No `temporality_override` — both backends ingest cumulative natively.
- **Cold-cache caveat**: each run starts with the OS page cache from the previous run still warm with whichever backend ran last. If we want strict cold-cache parity, add `sudo purge` between runs (Mac) or `echo 3 > /proc/sys/vm/drop_caches` (Linux). Not done by default.

## What this does NOT measure

- Query latency (the headline 30x). Out of scope.
- Mimir.
- The low-card scenario.
- EC2-matched hardware (it's a local Docker comparison).

## Files

- `docker-compose.yaml` — Prom 3.11.1 + ES 9.4.0
- `prometheus.yml` — minimal scrape config (Prom scrapes itself for self-metrics)
- `otelcol-prom.yaml`, `otelcol-prom.smoke.yaml` — Prom-only ingest configs
- `otelcol-es.yaml`, `otelcol-es.smoke.yaml` — ES-only ingest configs
- `scripts/measure-prom.sh`, `scripts/measure-es.sh` — per-backend measurement
- `scripts/compare.sh` — diff the two result files
- `scripts/count_points.sh` — collector telemetry inspector
- `Makefile` — orchestrates everything
