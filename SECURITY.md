# Security Policy and Hardening Guide

Veasel Code Self-Hosted is designed with fail-closed defaults so misconfiguration never silently exposes workspace execution or organization secrets.

## 1. Loopback-Safe Defaults and Host/Origin Gates

- `docker-compose.yml` publishes port `4097` strictly on `127.0.0.1:4097:4097`. Docker bypasses host firewall rules (UFW/iptables) when publishing `0.0.0.0`; keep the binding on `127.0.0.1` and terminate TLS at Caddy or another reverse proxy.
- When `veasel serve --self-hosted` starts, requests are checked against `VEASEL_ALLOW_HOSTS`, `VEASEL_ALLOW_ORIGINS`, and `VEASEL_PUBLIC_URL`. Requests with mismatched `Host` or `Origin` headers are rejected with `403 Forbidden`.
- Cookie-authenticated mutating requests (`veasel_session`) require a valid `Origin` header matching `VEASEL_ALLOW_ORIGINS`.

## 2. Sealed Secrets (`VEASEL_MASTER_KEY`)

Organization, fleet, runner node, and MCP secrets stored in SQLite are encrypted with AES-256-GCM using V's standard library `crypto.aes.new_aes_gcm`:

- Each ciphertext's GCM Additional Authenticated Data (AAD) is bound to `${org_id}:${scope_kind}:${scope_id}:${name}`, preventing cross-org or cross-scope ciphertext transplantation.
- **Fail-closed behavior:** If `VEASEL_MASTER_KEY` is missing or malformed, Veasel refuses to store, read, or decrypt sealed secrets and will not fall back to plaintext.
- **Zero-downtime key rotation:**
  1. Set `VEASEL_MASTER_KEY_PREVIOUS` to your current key.
  2. Set `VEASEL_MASTER_KEY` to a freshly generated 32-byte key (`openssl rand -hex 32`).
  3. Restart `veasel-server`. Existing secrets decrypt with the previous key and re-encrypt under the new key on write/rotation.
  4. Remove `VEASEL_MASTER_KEY_PREVIOUS` once all secrets have been re-encrypted.

## 3. Trusted Proxies (`VEASEL_TRUSTED_PROXIES`)

- Forwarded identity headers (`X-Forwarded-Email`, `X-Auth-Request-Email`) are ignored unless the actual peer TCP socket IP belongs to `VEASEL_TRUSTED_PROXIES` (IP or CIDR list).
- The target organization must explicitly enable `sso_mode = 'proxy_header'` before proxy headers are accepted.
- Auto-provisioned users receive `role = 'member'` (or `'viewer'` when `VEASEL_AUTO_PROVISION_ROLE=viewer`). Elevated roles (`owner`, `admin`) can only be granted explicitly by an existing owner or admin.

## 4. Runner Node Least Privilege

- Remote runner tokens (`vs_node_...`) are scoped strictly to `/v1/health`, `/v1/readyz`, `/v1/nodes/:id/heartbeat`, `/v1/nodes/:id/claim`, and `/v1/nodes/:id/leases/:lease_id/*`.
- Runners are blocked (`403`) from reading org directories, admin settings, sealed secrets outside leased dispatch payloads, or unrelated orgs/nodes.
- Container and systemd runner profiles run non-root with `no-new-privileges`, dropped capabilities, and workspace operations confined under `--workspace-root`.

## 5. Token Rotation

- **Master API Token (`VEASEL_API_TOKEN`):** Update `VEASEL_API_TOKEN` in `.env` or your Kubernetes Secret and restart `veasel-server`.
- **Org Member Tokens (`vs_org_...`):** Disable or remove the old member credential via `PATCH /v1/orgs/:id/members/:uid` or `DELETE /v1/orgs/:id/members/:uid` and issue a replacement token.
- **Runner Node Tokens (`vs_node_...`):** Drain and delete the old node (`POST /v1/nodes/:id/drain`, `DELETE /v1/nodes/:id`) and register a fresh node token.

## Reporting Vulnerabilities

Please report suspected security issues privately via GitHub Security Advisories on `veasel-labs/veasel` or `veasel-labs/veasel-self-hosted` rather than opening a public issue.
