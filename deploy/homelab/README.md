# Veasel Self-Hosted for Home Labs

Veasel is built for lean single-node and home lab hardware. One compiled V binary (`veasel serve --self-hosted`) serves the API, SSE event bus, and bundled Web UI directly on top of embedded SQLite WAL (`veasel.sqlite3`).

There is **no PostgreSQL, Redis, RabbitMQ, or Node/Go backend daemon** to feed, keeping idle memory low on Raspberry Pi, mini-PCs, NAS boxes, and Proxmox LXC containers.

## 1. Tailscale Sidecar (Zero Port Forwarding HTTPS)

Expose Veasel privately across your tailnet with automatic TLS certificates and SSE support:

1. Bootstrap `.env` (or generate `VEASEL_API_TOKEN` and `VEASEL_MASTER_KEY` with `openssl rand -hex 32`).
2. Add your Tailscale auth key and MagicDNS hostname to `.env`:
   ```env
   TS_AUTHKEY=tskey-auth-xxxxxxxxxxxxxxxx
   VEASEL_TAILSCALE_DOMAIN=veasel.your-tailnet.ts.net
   VEASEL_PUBLIC_URL=https://veasel.your-tailnet.ts.net
   VEASEL_ALLOW_HOSTS=veasel.your-tailnet.ts.net,localhost,127.0.0.1,veasel-server
   VEASEL_ALLOW_ORIGINS=https://veasel.your-tailnet.ts.net
   ```
3. Start Veasel with the Tailscale overlay:
   ```bash
   docker compose -f docker-compose.yml -f deploy/homelab/docker-compose.tailscale.yml up -d
   ```

To include a containerized Ollama service on the same Compose stack, add `--profile ollama` and set `VEASEL_MODEL_BASE_URL=http://veasel-ollama:11434/v1` (for host-native Ollama outside Compose, use `http://host.docker.internal:11434/v1` or your host LAN IP).

## 2. LAN HTTPS via Caddy (Internal CA or Local DNS)

If you prefer local LAN access without Tailscale, use `docker-compose.caddy.yml` with a local hostname or `.home.arpa` domain:

```env
VEASEL_DOMAIN=veasel.home.arpa
VEASEL_PUBLIC_URL=https://veasel.home.arpa
VEASEL_ALLOW_HOSTS=veasel.home.arpa,localhost,127.0.0.1,veasel-server
VEASEL_ALLOW_ORIGINS=https://veasel.home.arpa
```

For self-signed LAN TLS, add `tls internal` inside the `Caddyfile` site block before starting:

```bash
docker compose -f docker-compose.yml -f docker-compose.caddy.yml up -d
```

## 3. CasaOS / ZimaOS Import

1. Open the CasaOS App Store and select **Custom Install** -> **Import**.
2. Upload or paste [`casaos-app.yaml`](./casaos-app.yaml).
3. Set `VEASEL_API_TOKEN` and `VEASEL_MASTER_KEY` (`openssl rand -hex 32` on any terminal) and adjust `VEASEL_PUBLIC_URL` to your CasaOS LAN IP or hostname.
4. CasaOS maps persistent SQLite WAL data to `/DATA/AppData/veasel/data`.

## 4. Proxmox VE (Unprivileged Debian 12 LXC)

Create an unprivileged Debian 12 LXC (`1 vCPU`, `512 MiB` RAM, `8 GiB` rootfs) and install the `veasel` release binary directly without Docker overhead:

```bash
# Inside the Proxmox LXC as root
useradd --system --home /var/lib/veasel --create-home --shell /usr/sbin/nologin veasel
mkdir -p /etc/veasel /opt/veasel/web

# Install veasel binary from an immutable GitHub release tarball into /usr/local/bin/veasel
# and copy desktop dist assets (or use the container image if preferred).
cat > /etc/veasel/veasel.env <<EOF
VEASEL_DATA_DIR=/var/lib/veasel
VEASEL_SELF_HOSTED=1
VEASEL_API_TOKEN=$(openssl rand -hex 32)
VEASEL_MASTER_KEY=$(openssl rand -hex 32)
VEASEL_PUBLIC_URL=https://veasel.lan
VEASEL_ALLOW_HOSTS=veasel.lan,localhost,127.0.0.1
VEASEL_ALLOW_ORIGINS=https://veasel.lan
VEASEL_AUTH_MAGIC_CODE_ENABLED=1
EOF
chown -R veasel:veasel /etc/veasel /var/lib/veasel
chmod 600 /etc/veasel/veasel.env

cp systemd/veasel-server.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now veasel-server
```

Front port `127.0.0.1:4097` with Caddy on the LXC or your LAN reverse proxy (`flush_interval -1` for `/v1/events`).

## 5. Raspberry Pi 4 / 5 (ARM64)

Published multi-arch images (`ghcr.io/veasel-labs/veasel-server` and `ghcr.io/veasel-labs/veasel-runner`) include native `linux/arm64` builds:

```bash
VEASEL_SERVER_IMAGE=ghcr.io/veasel-labs/veasel-server \
VEASEL_RUNNER_IMAGE=ghcr.io/veasel-labs/veasel-runner \
VEASEL_IMAGE_TAG=v0.150.0-next.0 \
./scripts/quickstart.sh
```

Pair a beefier desktop/GPU box on your LAN as a Remote Runner Node while keeping the Raspberry Pi as your always-on, low-wattage control plane:

```bash
veasel node autostart enable \
  --server https://veasel.your-tailnet.ts.net \
  --token vs_node_... \
  --workspace-root ~/veasel-workspace \
  --labels linux,gpu
```

## 6. Local Model Endpoints (Ollama, `llama.v`, vLLM, llama.cpp)

Point Veasel to any local OpenAI-compatible inference server using operator environment variables (or configure provider endpoints per organization/session in the Web UI):

```env
VEASEL_MODEL_PROVIDER=openai-compatible
VEASEL_MODEL_BASE_URL=http://host.docker.internal:11434/v1
VEASEL_MODEL=qwen2.5-coder:32b
VEASEL_MODEL_API_KEY=ollama
```

For `llama.v` or `llama-server` running on port `8080`, set `VEASEL_MODEL_BASE_URL=http://host.docker.internal:8080/v1`.
