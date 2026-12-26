# Veasel Self-Hosted Observability Stack

Pre-configured observability overlay combining:

- `veasel-exporter`: Zero-dependency Python exporter polling `/v1/health`, `/v1/readyz`, `/v1/nodes?include_leases=1`, `/v1/autopilots`, `/v1/usage`, `/v1/analytics/summary`, and `/v1/governance/budgets`.
- **Native Veasel Metrics & Tracing** (`GET /v1/metrics`, `GET /v1/diagnostics/trace`): Built directly into the V binary using `vlib/metrics` and `vlib/trace` (Prometheus text exposition with `veasel_http_requests_total`, `veasel_turns_total`, `veasel_turn_duration_seconds`, `veasel_rate_limit_denied_total`, `veasel_sessions_total`, `veasel_active_operations`, `veasel_uptime_seconds`, and Chrome/Perfetto JSON traces via `?format=chrome`). Both endpoints require normal API authentication.
- **OpenTelemetry Collector** (`otel-collector.yaml`): Receives OTLP (`4317` gRPC / `4318` HTTP) and scrapes `veasel-exporter`, exporting Prometheus metrics on `:8889`.
- **Prometheus** (`prometheus.yml`): Scrapes `veasel-exporter` and `otel-collector` every 15s (bound to `127.0.0.1:9090`), with an optional commented scrape job for Veasel's native `/v1/metrics` endpoint.
- **Grafana** (`grafana-veasel-dashboard.json`): Auto-provisioned dashboard bound to `127.0.0.1:3000`.

## Optional API Rate Limiting

Veasel also includes a built-in token-bucket rate limiter backed by `vlib/ratelimit` for authenticated `/v1/*` requests (disabled by default):

- `VEASEL_API_RATE_LIMIT_RPS`: sustained requests per second (e.g., `25`).
- `VEASEL_API_RATE_LIMIT_BURST`: burst capacity (defaults to `2 * RPS`).

When exceeded, Veasel returns HTTP `429 Too Many Requests` with `Retry-After: 1` and increments `veasel_rate_limit_denied_total`.

## Quick Start

```bash
docker compose -f docker-compose.yml -f deploy/observability/docker-compose.observability.yml up -d
```

Open `http://127.0.0.1:3000` (default user `admin`, override `GRAFANA_ADMIN_PASSWORD` in `.env`).
