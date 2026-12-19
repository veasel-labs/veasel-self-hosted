#!/usr/bin/env python3
"""Lightweight Prometheus exporter for Veasel Self-Hosted JSON endpoints."""

import json
import os
import signal
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVER_URL = os.environ.get("VEASEL_EXPORTER_SERVER_URL", "http://veasel-server:4097").rstrip("/")
API_TOKEN = os.environ.get("VEASEL_API_TOKEN", "").strip()
LISTEN_PORT = int(os.environ.get("VEASEL_EXPORTER_PORT", "9108"))
HTTP_TIMEOUT = float(os.environ.get("VEASEL_EXPORTER_TIMEOUT_SECONDS", "5.0"))


def esc(val: object) -> str:
    s = str(val if val is not None else "")
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def labels(pairs: dict[str, object]) -> str:
    if not pairs:
        return ""
    inner = ",".join(f'{k}="{esc(v)}"' for k, v in pairs.items())
    return "{" + inner + "}"


def fetch_json(path: str, auth: bool = False) -> tuple[bool, float, object]:
    url = f"{SERVER_URL}{path}"
    headers = {"Accept": "application/json"}
    if auth and API_TOKEN:
        headers["Authorization"] = f"Bearer {API_TOKEN}"
    req = urllib.request.Request(url, headers=headers, method="GET")
    start = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            elapsed = time.monotonic() - start
            return (200 <= resp.status < 300), elapsed, json.loads(body)
    except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError, json.JSONDecodeError):
        elapsed = time.monotonic() - start
        return False, elapsed, None


def collect_metrics() -> str:
    lines: list[str] = []

    # 1. Unauthenticated /v1/health and /v1/readyz probes
    ok_health, lat_health, health_data = fetch_json("/v1/health", auth=False)
    health_up = 1 if (ok_health and isinstance(health_data, dict) and health_data.get("healthy") is True) else 0
    lines.extend([
        "# HELP veasel_health_up 1 if /v1/health reports healthy=true, 0 otherwise.",
        "# TYPE veasel_health_up gauge",
        f"veasel_health_up {health_up}",
        "# HELP veasel_health_latency_seconds Latency of /v1/health probe in seconds.",
        "# TYPE veasel_health_latency_seconds gauge",
        f"veasel_health_latency_seconds {lat_health:.6f}",
    ])

    ok_ready, lat_ready, ready_data = fetch_json("/v1/readyz", auth=False)
    ready_up = 1 if (ok_ready and isinstance(ready_data, dict) and ready_data.get("ready") is True) else 0
    lines.extend([
        "# HELP veasel_ready_up 1 if /v1/readyz reports ready=true, 0 otherwise.",
        "# TYPE veasel_ready_up gauge",
        f"veasel_ready_up {ready_up}",
        "# HELP veasel_ready_latency_seconds Latency of /v1/readyz probe in seconds.",
        "# TYPE veasel_ready_latency_seconds gauge",
        f"veasel_ready_latency_seconds {lat_ready:.6f}",
    ])

    if not API_TOKEN:
        return "\n".join(lines) + "\n"

    # 2. Runner Nodes & Leases across organizations
    ok_orgs, _, orgs_data = fetch_json("/v1/orgs", auth=True)
    node_counts: dict[tuple[str, str], int] = {}
    lease_counts: dict[tuple[str, str], int] = {}
    if ok_orgs and isinstance(orgs_data, dict):
        orgs = orgs_data.get("organizations") or orgs_data.get("orgs") or []
        if isinstance(orgs, list):
            for org in orgs:
                if not isinstance(org, dict) or not org.get("id"):
                    continue
                org_id = str(org["id"])
                q = urllib.parse.urlencode({"org_id": org_id, "include_leases": "1"})
                ok_nodes, _, nodes_data = fetch_json(f"/v1/nodes?{q}", auth=True)
                if not ok_nodes or not isinstance(nodes_data, dict):
                    continue
                for status in ("online", "offline", "draining"):
                    node_counts.setdefault((org_id, status), 0)
                for status in ("pending", "claimed", "running", "completed", "failed", "cancelled"):
                    lease_counts.setdefault((org_id, status), 0)
                for node in nodes_data.get("nodes") or []:
                    if isinstance(node, dict):
                        st = str(node.get("status") or "unknown")
                        node_counts[(org_id, st)] = node_counts.get((org_id, st), 0) + 1
                for lease in nodes_data.get("leases") or []:
                    if isinstance(lease, dict):
                        st = str(lease.get("status") or "unknown")
                        lease_counts[(org_id, st)] = lease_counts.get((org_id, st), 0) + 1

    lines.extend([
        "# HELP veasel_runner_nodes_total Number of registered remote runner nodes by organization and status.",
        "# TYPE veasel_runner_nodes_total gauge",
    ])
    for (org_id, status), count in sorted(node_counts.items()):
        lines.append(f"veasel_runner_nodes_total{labels({'org_id': org_id, 'status': status})} {count}")

    lines.extend([
        "# HELP veasel_runner_leases_total Number of remote runner node dispatch leases by organization and status.",
        "# TYPE veasel_runner_leases_total gauge",
    ])
    for (org_id, status), count in sorted(lease_counts.items()):
        lines.append(f"veasel_runner_leases_total{labels({'org_id': org_id, 'status': status})} {count}")

    # 3. Autopilots
    ok_ap, _, ap_data = fetch_json("/v1/autopilots", auth=True)
    ap_counts: dict[tuple[str, str, str], int] = {}
    lines.extend([
        "# HELP veasel_autopilots_total Configured autopilots by trigger kind, enabled state, and auto_paused state.",
        "# TYPE veasel_autopilots_total gauge",
    ])
    ap_failures: list[tuple[str, str, int]] = []
    if ok_ap and isinstance(ap_data, dict):
        for ap in ap_data.get("autopilots") or []:
            if not isinstance(ap, dict):
                continue
            tk = str(ap.get("trigger_kind") or "unknown")
            en = "true" if ap.get("enabled") else "false"
            paused = "true" if bool(ap.get("auto_paused") or ap.get("auto_paused_reason")) else "false"
            ap_counts[(tk, en, paused)] = ap_counts.get((tk, en, paused), 0) + 1
            ap_failures.append((
                str(ap.get("id") or ""),
                str(ap.get("name") or ""),
                int(ap.get("consecutive_failures") or 0),
            ))
    for (tk, en, paused), count in sorted(ap_counts.items()):
        lines.append(
            f"veasel_autopilots_total{labels({'trigger_kind': tk, 'enabled': en, 'auto_paused': paused})} {count}"
        )
    lines.extend([
        "# HELP veasel_autopilot_consecutive_failures Consecutive failure count per autopilot.",
        "# TYPE veasel_autopilot_consecutive_failures gauge",
    ])
    for ap_id, name, failures in ap_failures:
        lines.append(
            f"veasel_autopilot_consecutive_failures{labels({'autopilot_id': ap_id, 'name': name})} {failures}"
        )

    # 4. Usage & Token Totals
    ok_usage, _, usage_data = fetch_json("/v1/usage", auth=True)
    if ok_usage and isinstance(usage_data, dict):
        lines.extend([
            "# HELP veasel_usage_sessions_total Total sessions recorded in SQLite store.",
            "# TYPE veasel_usage_sessions_total gauge",
            f"veasel_usage_sessions_total {int(usage_data.get('sessions') or 0)}",
            "# HELP veasel_usage_completed_turns_total Total completed agent turns.",
            "# TYPE veasel_usage_completed_turns_total counter",
            f"veasel_usage_completed_turns_total {int(usage_data.get('completed_turns') or 0)}",
            "# HELP veasel_usage_tokens_total Cumulative provider-reported tokens by token type.",
            "# TYPE veasel_usage_tokens_total counter",
        ])
        for metric_key, label_val in (
            ("input_tokens", "input"),
            ("output_tokens", "output"),
            ("cache_read_tokens", "cache_read"),
            ("cache_creation_tokens", "cache_creation"),
            ("reasoning_tokens", "reasoning"),
        ):
            val = int(usage_data.get(metric_key) or 0)
            lines.append(f"veasel_usage_tokens_total{labels({'token_type': label_val})} {val}")
        lines.extend([
            "# HELP veasel_usage_allowance_usd Reported allowance spend in USD.",
            "# TYPE veasel_usage_allowance_usd gauge",
            f"veasel_usage_allowance_usd {float(usage_data.get('allowance_usd') or 0.0):.6f}",
            "# HELP veasel_usage_model_tokens_total Provider-reported tokens grouped by provider, model, and token type.",
            "# TYPE veasel_usage_model_tokens_total counter",
        ])
        for m in usage_data.get("models") or []:
            if not isinstance(m, dict):
                continue
            prov = str(m.get("provider") or "unknown")
            model = str(m.get("model") or "unknown")
            lines.append(
                f"veasel_usage_model_tokens_total{labels({'provider': prov, 'model': model, 'token_type': 'input'})} {int(m.get('input_tokens') or 0)}"
            )
            lines.append(
                f"veasel_usage_model_tokens_total{labels({'provider': prov, 'model': model, 'token_type': 'output'})} {int(m.get('output_tokens') or 0)}"
            )

    # 5. Analytics Summary (7d window)
    ok_an, _, an_data = fetch_json("/v1/analytics/summary?window=7d", auth=True)
    if ok_an and isinstance(an_data, dict):
        lines.extend([
            "# HELP veasel_analytics_runs_7d Total runs in the trailing 7-day window.",
            "# TYPE veasel_analytics_runs_7d gauge",
            f"veasel_analytics_runs_7d {int(an_data.get('total_runs') or 0)}",
            "# HELP veasel_analytics_failed_runs_7d Failed runs in the trailing 7-day window.",
            "# TYPE veasel_analytics_failed_runs_7d gauge",
            f"veasel_analytics_failed_runs_7d {int(an_data.get('failed_runs') or 0)}",
            "# HELP veasel_analytics_tokens_7d Total tokens in the trailing 7-day window.",
            "# TYPE veasel_analytics_tokens_7d gauge",
            f"veasel_analytics_tokens_7d {int(an_data.get('total_tokens') or 0)}",
            "# HELP veasel_analytics_cost_cents_7d Total reported cost in USD cents in the trailing 7-day window.",
            "# TYPE veasel_analytics_cost_cents_7d gauge",
            f"veasel_analytics_cost_cents_7d {int(an_data.get('total_cost_cents') or 0)}",
        ])

    # 6. Governance Budget Policies
    ok_bg, _, bg_data = fetch_json("/v1/governance/budgets", auth=True)
    if ok_bg and isinstance(bg_data, dict):
        policies = bg_data.get("policies") or []
        pol_counts: dict[tuple[str, str, str], int] = {}
        for p in policies:
            if not isinstance(p, dict):
                continue
            sk = str(p.get("scope_kind") or "unknown")
            act = str(p.get("action_on_trip") or "unknown")
            en = "true" if p.get("enabled") else "false"
            pol_counts[(sk, act, en)] = pol_counts.get((sk, act, en), 0) + 1
        lines.extend([
            "# HELP veasel_budget_policies_total Governance budget policies by scope kind, trip action, and enabled state.",
            "# TYPE veasel_budget_policies_total gauge",
        ])
        for (sk, act, en), count in sorted(pol_counts.items()):
            lines.append(
                f"veasel_budget_policies_total{labels({'scope_kind': sk, 'action_on_trip': act, 'enabled': en})} {count}"
            )
        lines.extend([
            "# HELP veasel_budget_policy_max_tokens Configured max token threshold per budget policy.",
            "# TYPE veasel_budget_policy_max_tokens gauge",
        ])
        for p in policies:
            if isinstance(p, dict):
                lines.append(
                    f"veasel_budget_policy_max_tokens{labels({'policy_id': p.get('id', ''), 'scope_kind': p.get('scope_kind', ''), 'scope_id': p.get('scope_id', '')})} {int(p.get('max_tokens') or 0)}"
                )
        lines.extend([
            "# HELP veasel_budget_policy_max_usd_cents Configured max USD cents threshold per budget policy.",
            "# TYPE veasel_budget_policy_max_usd_cents gauge",
        ])
        for p in policies:
            if isinstance(p, dict):
                lines.append(
                    f"veasel_budget_policy_max_usd_cents{labels({'policy_id': p.get('id', ''), 'scope_kind': p.get('scope_kind', ''), 'scope_id': p.get('scope_id', '')})} {int(p.get('max_usd_cents') or 0)}"
                )

    return "\n".join(lines) + "\n"


class MetricsHandler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/healthz":
            body = b"ok\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path != "/metrics":
            self.send_response(404)
            self.end_headers()
            return
        payload = collect_metrics().encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, fmt: str, *args: object) -> None:
        return


def main() -> None:
    server = ThreadingHTTPServer(("0.0.0.0", LISTEN_PORT), MetricsHandler)

    def _stop(_sig: int, _frame: object) -> None:
        sys.exit(0)

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    server.serve_forever()


if __name__ == "__main__":
    main()
