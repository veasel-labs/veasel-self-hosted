# Veasel Code Self-Hosted

Production deployment kit for running [Veasel Code](https://github.com/veasel-labs/veasel) on your own infrastructure with multi-user organizations, RBAC, shared agent fleets and squads, project sharing, and remote runner nodes.

Licensed under the MIT License. Zero telemetry.

## Architecture

Veasel Self-Hosted runs on a single V-native server binary (`veasel serve --self-hosted`) backed by embedded SQLite WAL (`veasel.sqlite3`) and serving the bundled Web UI (`--web-dir /app/web`). There is no external PostgreSQL, Redis, or Node/Go sidecar server required.

```
                         HTTPS / TLS (443)
                                 |
                    +------------+------------+
                    |  Caddy / Reverse Proxy  |
                    |  (optional oauth2-proxy)|
                    +------------+------------+
                                 | HTTP (127.0.0.1:4097)
                                 v
+-----------------------------------------------------------------+
| veasel-server (non-root V binary + static Web UI + SQLite WAL)  |
|  - /v1/orgs, /v1/fleets, /v1/projects/:id/sharing, /v1/audit    |
|  - /v1/autopilots, /v1/auth/magic-code/*, /v1/auth/pkce/*      |
|  - /v1/events (unbuffered SSE), /v1/health, /v1/readyz          |
|  - AES-256-GCM sealed secrets (VEASEL_MASTER_KEY)               |
+--------------------------------+--------------------------------+
                                 ^
                                 | Outbound HTTPS polling/leases
                                 | (scoped vs_node_... token)
                    +------------+------------+
                    | veasel-runner (optional)|
                    | veasel node run         |
                    | Confined /workspace     |
                    +-------------------------+
```

## Zero Telemetry Guarantee

- Neither `veasel-server` nor `veasel-runner` sends analytics, crash pings, usage telemetry, or license checks to Veasel Labs or any third party.
- All Web UI fonts and assets are bundled locally at build time (zero external CDN font requests).
- Outbound network traffic occurs only for configured LLM providers, git remotes, explicit MCP servers, or webhook/OIDC endpoints you configure.

## Quickstart (Docker Compose)

Prerequisites: Docker 24+ (with Docker Compose v2+), `openssl`, and `curl`.

```bash
git clone https://github.com/veasel-labs/veasel-self-hosted.git
cd veasel-self-hosted
./scripts/quickstart.sh
```

`quickstart.sh` copies `.env.example` to `.env` (mode `0600`), generates random 64-character hex values for `VEASEL_API_TOKEN` and `VEASEL_MASTER_KEY`, builds the stack, and waits for `http://127.0.0.1:4097/v1/readyz` to report ready.

For manual setup:

```bash
cp .env.example .env
chmod 600 .env
# Edit .env and set VEASEL_API_TOKEN and VEASEL_MASTER_KEY (`openssl rand -hex 32`)
docker compose up -d --build
curl -fsS http://127.0.0.1:4097/v1/readyz
```

By default, `docker-compose.yml` binds `127.0.0.1:4097:4097` so the unencrypted HTTP port is never exposed directly on public interfaces.

## Passwordless Email Magic-Code Onboarding & Remote CLI Pairing

Self-hosted deployments enable passwordless 6-digit email magic-code login out of the box (`VEASEL_AUTH_MAGIC_CODE_ENABLED=1`):

1. **Zero-dependency first-run (no SMTP server required)**: When `VEASEL_SMTP_HOST` is unset, `POST /v1/auth/magic-code/request` writes the one-time 6-digit code cleanly to container stdout:
   ```bash
   docker compose logs -f veasel-server | grep 'Magic code'
   # [veasel-auth] Magic code for admin@example.com: 482910
   ```
   Enter the email and 6-digit code in the Web UI Auth Gate (`POST /v1/auth/magic-code/verify`) to receive an `HttpOnly; SameSite=Lax` `veasel_session` cookie.
2. **Production SMTP delivery (optional)**: Configure `VEASEL_SMTP_HOST`, `VEASEL_SMTP_PORT` (default `587`), `VEASEL_SMTP_USER`, `VEASEL_SMTP_PASSWORD`, and `VEASEL_SMTP_FROM` in `.env` (or `server.selfHosted.smtp` and `secrets.smtpPassword` in Helm).
3. **Remote / Headless CLI Pairing (PKCE `--remote`)**: Pair a developer workstation, SSH session, or CI VM without copying raw admin tokens:
   ```bash
   veasel auth login --server https://veasel.example.com --remote
   ```
   This prints a verification URL and user code, exchanges the S256 PKCE verifier via `/v1/auth/pkce/start` and `/v1/auth/pkce/exchange`, and saves a scoped bearer token to `~/.config/veasel/credentials.json` (mode `0600`).

## Unified Autopilots (`/v1/autopilots`)

Veasel Self-Hosted includes unified scheduled and webhook-driven Autopilots in Mission Control backed by `/v1/autopilots` (with backwards-compatible `/v1/automations` bridging):

- Multi-trigger definitions (`cron`, `webhook`, `ci_failure`, `pr_comment`, `git`, `manual`) with IANA timezone support and live 5-run preview (`GET /v1/autopilots/:id/next-runs?count=5`).
- HMAC-SHA256 webhook signature verification (`X-Veasel-Signature-256`), payload condition filters (`equals`, `not_equals`, `contains`, `in`, `exists`), untrusted payload XML framing, hourly sliding rate caps (`max_runs_per_hour`), 1-click delivery replay, and automatic pause on sustained 7-day failure rates.

## Docker Compose + Caddy Automatic HTTPS

To terminate HTTPS automatically with Caddy (including `flush_interval -1` for unbuffered `/v1/events` SSE streaming):

1. Set your domain and origins in `.env`:
   ```env
   VEASEL_DOMAIN=veasel.example.com
   VEASEL_PUBLIC_URL=https://veasel.example.com
   VEASEL_ALLOW_HOSTS=veasel.example.com,localhost,127.0.0.1,veasel-server
   VEASEL_ALLOW_ORIGINS=https://veasel.example.com
   ```
2. Start both Compose files:
   ```bash
   docker compose -f docker-compose.yml -f docker-compose.caddy.yml up -d
   ```

## Enterprise SSO: OIDC and Trusted Proxy (`oauth2-proxy` + Caddy)

Veasel supports three authentication modes per organization (`sso_mode`):

1. **Token (`token`)**: Scoped `vs_org_...` bearer tokens exchanged via `POST /v1/auth/session` for an `HttpOnly; SameSite=Lax` browser session cookie (`veasel_session`).
2. **Native OIDC (`oidc`)**: Built-in V-native `HS256` and `ES256` JWT validation (`VEASEL_OIDC_ISSUER`, `VEASEL_OIDC_CLIENT_ID`, `VEASEL_OIDC_HS256_SECRET`, `VEASEL_OIDC_ES256_PUBLIC_KEY`, `VEASEL_OIDC_JWKS_JSON`).
3. **Trusted Reverse Proxy (`proxy_header`)**: Recommended for enterprise `RS256` IdPs (Keycloak, Okta, Microsoft Entra ID, Google Workspace) via `oauth2-proxy` and Caddy `forward_auth`.

Example Caddy + `oauth2-proxy` snippet:

```caddyfile
veasel.example.com {
	handle /oauth2/* {
		reverse_proxy oauth2-proxy:4180
	}

	handle {
		forward_auth oauth2-proxy:4180 {
			uri /oauth2/auth
			copy_headers X-Auth-Request-Email>X-Forwarded-Email
			copy_headers X-Auth-Request-Preferred-Username>X-Forwarded-Name
		}

		reverse_proxy veasel-server:4097 {
			flush_interval -1
			header_up X-Real-IP {remote_host}
		}
	}
}
```

Set `VEASEL_TRUSTED_PROXIES` to the exact Docker bridge or proxy subnet CIDR (for example `172.18.0.0/16`) and configure the target organization's `sso_mode` to `proxy_header`. Untrusted peer sockets are never permitted to assert forwarded identity headers.

## Remote Runner Nodes

Remote runner nodes execute shared fleet dispatches in isolated workspaces without direct access to the server's SQLite database or admin APIs.

1. Register a runner node as an org owner or admin:
   ```bash
   curl -fsS -X POST http://127.0.0.1:4097/v1/nodes \
     -H "Authorization: Bearer ${VEASEL_API_TOKEN}" \
     -H "Content-Type: application/json" \
     -d '{"org_id":"<org-id>","name":"build-node-1","labels":["linux","docker"],"max_concurrent_runs":4}'
   ```
2. Copy the returned one-time `vs_node_...` token into `.env` (`VEASEL_NODE_TOKEN`).
3. Start the runner profile:
   ```bash
   docker compose --profile runner up -d veasel-runner
   ```
4. Or run directly on any Linux/macOS host using the `veasel` CLI:
   ```bash
   veasel node run \
     --server https://veasel.example.com \
     --token vs_node_... \
     --workspace-root /var/lib/veasel-runner/workspace \
     --labels linux,gpu
   ```
5. Enable boot autostart on a Linux (`systemd --user`) or macOS (`LaunchAgent`) runner host:
   ```bash
   veasel node autostart enable \
     --server https://veasel.example.com \
     --token vs_node_... \
     --workspace-root /var/lib/veasel-runner/workspace
   veasel node autostart status
   ```

## Kubernetes (Helm Chart)

A production Helm chart is located at `deploy/helm/veasel/`:

```bash
kubectl create secret generic veasel-secrets \
  --from-literal=VEASEL_API_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=VEASEL_MASTER_KEY="$(openssl rand -hex 32)"

helm upgrade --install veasel ./deploy/helm/veasel \
  --set secrets.existingSecret=veasel-secrets \
  --set server.selfHosted.publicUrl=https://veasel.example.com \
  --set server.selfHosted.allowHosts="veasel.example.com,localhost,127.0.0.1" \
  --set server.selfHosted.allowOrigins="https://veasel.example.com" \
  --set server.ingress.enabled=true \
  --set server.ingress.host=veasel.example.com
```

Note: Because SQLite WAL uses a single-writer lock on `/var/lib/veasel`, the chart defaults `server.replicas` to `1` with `strategy.type: Recreate`.

## Systemd (Bare-Metal Linux)

Hardened systemd unit files are provided under `systemd/`:

- `systemd/veasel-server.service`
- `systemd/veasel-node.service`

Install `/etc/veasel/veasel.env` (mode `0600`, owned by `veasel:veasel`) and enable the service:

```bash
sudo cp systemd/veasel-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now veasel-server
```

## Backup and Restore

Use `scripts/backup-restore.sh` to create hot, WAL-consistent SQLite snapshots via `sqlite3 .backup` and verify `PRAGMA integrity_check;`:

```bash
# Backup Docker Compose volume to ./backups/veasel-backup-<timestamp>.tar.gz
./scripts/backup-restore.sh backup

# Restore from a verified backup archive
./scripts/backup-restore.sh restore ./backups/veasel-backup-20261218T220000Z.tar.gz

# Target a bare-metal systemd data directory instead of Docker
./scripts/backup-restore.sh backup --data-dir /var/lib/veasel
```

## Smoke Verification

Run the isolated Docker Compose E2E verification suite (tests `/v1/health`, `/v1/readyz`, Web UI serving, org creation, shared fleet creation, project sharing, remote runner node registration, online heartbeat, lease claim, `/v1/autopilots`, and `/v1/auth/magic-code/request`):

```bash
./tests/compose-smoke.sh
```

To test against a local `veasel` source checkout before pushing:

```bash
VEASEL_SRC_DIR=/path/to/veasel ./tests/compose-smoke.sh
```
