SHELL := /usr/bin/env bash

# Pre-built collector binary from elastic/metricsgenreceiver releases.
# (Apple Silicon. Adjust _darwin_arm64 if you're on a different platform.)
OTELCOL_VERSION := v1.0.10
OTELCOL_TARBALL := metricsgenreceiver_darwin_arm64.tar.gz
OTELCOL_URL     := https://github.com/elastic/metricsgenreceiver/releases/download/$(OTELCOL_VERSION)/$(OTELCOL_TARBALL)
OTELCOL_BIN     := ./bin/otelcol

LOG_DIR     := ./logs
RESULTS_DIR := ./results

.PHONY: help
help:
	@echo "Two-phase wall-clock comparison (only one backend runs at a time):"
	@echo
	@echo "  make build         download the metricsgenreceiver collector binary"
	@echo "  make smoke-prom    30-min sanity ingest into Prometheus only"
	@echo "  make smoke-es      30-min sanity ingest into Elasticsearch only"
	@echo
	@echo "  make bench-prom    nuke + start Prom only + time ingest + measure"
	@echo "  make bench-es      nuke + start ES only   + time ingest + measure"
	@echo "  make compare       print side-by-side wall-clock + bytes/dp comparison"
	@echo
	@echo "  make up-prom       start ONLY prometheus"
	@echo "  make up-es         start ONLY elasticsearch"
	@echo "  make down          stop everything, KEEP volumes"
	@echo "  make nuke          stop everything, DELETE volumes"
	@echo "  make status        sample/doc counts + collector telemetry"
	@echo
	@echo "Tuning ES (default 32g container, 16g heap):"
	@echo "    ES_MEM=64g ES_HEAP=32g make bench-es"

# ---------- collector binary ----------

$(OTELCOL_BIN):
	mkdir -p ./bin
	curl -fL --proto '=https' --tlsv1.2 -o /tmp/$(OTELCOL_TARBALL) $(OTELCOL_URL)
	tar -xzf /tmp/$(OTELCOL_TARBALL) -C ./bin
	mv ./bin/metricsgenreceiver_darwin_arm64 $(OTELCOL_BIN)
	chmod +x $(OTELCOL_BIN)

.PHONY: build
build: $(OTELCOL_BIN)

# ---------- per-backend lifecycle ----------

.PHONY: up-prom
up-prom:
	docker compose up -d prometheus
	@echo "Waiting for prometheus to be ready..."
	@for i in $$(seq 1 90); do \
		if curl -sf http://localhost:9090/-/ready >/dev/null; then \
			echo "  ready."; exit 0; \
		fi; sleep 2; \
	done; echo "ERROR: prometheus did not become ready"; exit 1

.PHONY: up-es
up-es:
	docker compose up -d elasticsearch
	@echo "Waiting for elasticsearch to be ready..."
	@for i in $$(seq 1 120); do \
		if curl -sf 'http://localhost:9200/_cluster/health?wait_for_status=yellow&timeout=1s' >/dev/null; then \
			echo "  ready."; exit 0; \
		fi; sleep 2; \
	done; echo "ERROR: elasticsearch did not become ready"; exit 1

.PHONY: down
down:
	docker compose down

.PHONY: nuke
nuke:
	docker compose down -v
	rm -rf $(LOG_DIR)

# ---------- smoke tests (scale=100, 30 simulated minutes) ----------

.PHONY: smoke-prom
smoke-prom: build nuke up-prom
	@mkdir -p $(LOG_DIR)
	@echo "Smoke (Prom): 100 hosts × 30 min × 10s. Should finish in seconds."
	$(OTELCOL_BIN) --config ./otelcol-prom.smoke.yaml 2>&1 | tee $(LOG_DIR)/smoke-prom.log

.PHONY: es-tsds-window
es-tsds-window:
	@# Widen the metrics-otel data stream's writable window. Required because
	@# the metricsgen receiver emits timestamps in a fixed simulated range and
	@# ES TSDS only accepts writes inside [now - look_back, now + look_ahead].
	@# ES_LOOK_BACK is overridden per target.
	@curl -sf -XPUT 'http://localhost:9200/_component_template/metrics-otel@custom' \
		-H 'Content-Type: application/json' \
		-d '{"template":{"settings":{"index.look_back_time":"$(ES_LOOK_BACK)","index.look_ahead_time":"2h"}}}' >/dev/null
	@echo "  metrics-otel@custom: look_back=$(ES_LOOK_BACK), look_ahead=2h"

.PHONY: smoke-es
smoke-es: ES_LOOK_BACK := 1h
smoke-es: build nuke up-es es-tsds-window
	@mkdir -p $(LOG_DIR)
	@echo "Smoke (ES): 100 hosts × 30 min × 10s. Should finish in seconds."
	@end=$$(date -u +%FT%TZ); \
	  start=$$(date -u -v -30M +%FT%TZ 2>/dev/null || date -u -d '30 minutes ago' +%FT%TZ); \
	  echo "  window: $$start → $$end"; \
	  ES_START_TIME="$$start" ES_END_TIME="$$end" \
	    $(OTELCOL_BIN) --config ./otelcol-es.smoke.yaml 2>&1 | tee $(LOG_DIR)/smoke-es.log

# ---------- the actual benchmarks ----------

.PHONY: bench-prom
bench-prom: build nuke up-prom
	@mkdir -p $(LOG_DIR) $(RESULTS_DIR)
	@echo "================================================================"
	@echo "BENCH PROM start: $$(date -u +%FT%TZ)"
	@echo "================================================================"
	@start=$$(date +%s); \
	  $(OTELCOL_BIN) --config ./otelcol-prom.yaml 2>&1 | tee $(LOG_DIR)/bench-prom.log; \
	  status=$${PIPESTATUS[0]}; \
	  end=$$(date +%s); \
	  elapsed=$$((end - start)); \
	  echo "wall-clock: $$elapsed seconds ($$((elapsed/60)) minutes)"; \
	  if [ "$$status" -ne 0 ]; then echo "otelcol exited nonzero ($$status)"; exit $$status; fi; \
	  ./scripts/measure-prom.sh $$elapsed

.PHONY: bench-es
bench-es: ES_LOOK_BACK := 26h
bench-es: build nuke up-es es-tsds-window
	@mkdir -p $(LOG_DIR) $(RESULTS_DIR)
	@echo "================================================================"
	@echo "BENCH ES start: $$(date -u +%FT%TZ)"
	@echo "================================================================"
	@end_ts=$$(date -u +%FT%TZ); \
	  start_ts=$$(date -u -v -24H +%FT%TZ 2>/dev/null || date -u -d '24 hours ago' +%FT%TZ); \
	  echo "  window: $$start_ts → $$end_ts"; \
	  start=$$(date +%s); \
	  ES_START_TIME="$$start_ts" ES_END_TIME="$$end_ts" \
	    $(OTELCOL_BIN) --config ./otelcol-es.yaml 2>&1 | tee $(LOG_DIR)/bench-es.log; \
	  status=$${PIPESTATUS[0]}; \
	  end=$$(date +%s); \
	  elapsed=$$((end - start)); \
	  echo "wall-clock: $$elapsed seconds ($$((elapsed/60)) minutes)"; \
	  if [ "$$status" -ne 0 ]; then echo "otelcol exited nonzero ($$status)"; exit $$status; fi; \
	  ./scripts/measure-es.sh $$elapsed

.PHONY: compare
compare:
	./scripts/compare.sh

# ---------- diagnostics ----------

.PHONY: status
status:
	@echo "== prom samples appended =="
	@curl -sf 'http://localhost:9090/api/v1/query?query=sum(prometheus_tsdb_head_samples_appended_total)' \
		| python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 0)' 2>/dev/null \
		|| echo "  (prom not running)"
	@echo "== prom head series =="
	@curl -sf 'http://localhost:9090/api/v1/query?query=prometheus_tsdb_head_series' \
		| python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 0)' 2>/dev/null \
		|| echo "  (prom not running)"
	@echo "== es indices =="
	@curl -sf 'http://localhost:9200/_cat/indices/metrics-*?h=index,docs.count,store.size&v' 2>/dev/null \
		|| echo "  (es not running)"
	@echo "== otelcol exporter sent points =="
	@./scripts/count_points.sh 2>/dev/null | tail -10 || echo "  (collector not running)"
