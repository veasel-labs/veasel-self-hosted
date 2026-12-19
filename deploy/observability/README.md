# Veasel Self-Hosted Observability Stack

Pre-configured observability overlay combining:

- `veasel-exporter`: Zero-dependency Python exporter polling `/v1/health`, `/v1/readyz`, `/v1/nodes?include_leases=1`, `/v1/autopilots`, `/v1/usage`, `/v1/analytics/summary`, and `/v1/governance/budgets`.
- **OpenTelemetry Collector** (`otel-collector.yaml`): Receives OTLP (`4317` gRPC / `4318` HTTP) and scrapes `veasel-exporter`, exporting Prometheus metrics on `:8889`.
- **Prometheus** (`prometheus.yml`): Scrapes `veasel-exporter` and `otel-collector` every 15s (bound to `127.0.0.1:9090`).
- **Grafana** (`grafana-veasel-dashboard.json`): Auto-provisioned dashboard bound to `127.0.0.1:3000`.

## Quick Start

```bash
docker compose -f docker-compose.yml -f deploy/observability/docker-compose.observability.yml up -d
```

Open `http://127.0.0.1:3000` (default user `admin`, override `GRAFANA_ADMIN_PASSWORD` in `.env`).
