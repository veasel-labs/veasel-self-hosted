#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

WITH_CADDY=false
WITH_RUNNER=false

for arg in "$@"; do
  case "$arg" in
    --with-caddy) WITH_CADDY=true ;;
    --with-runner) WITH_RUNNER=true ;;
    -h|--help)
      cat <<'EOF'
Usage: scripts/quickstart.sh [--with-caddy] [--with-runner]

Bootstraps .env with freshly generated VEASEL_API_TOKEN and VEASEL_MASTER_KEY
secrets (if .env does not already exist) and starts the Docker Compose stack.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

for cmd in docker openssl curl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required tool: $cmd" >&2
    exit 1
  fi
done

if [ ! -f .env ]; then
  cp .env.example .env
  chmod 600 .env
  api_token="$(openssl rand -hex 32)"
  master_key="$(openssl rand -hex 32)"
  tmp_env="$(mktemp)"
  awk -v tok="$api_token" -v key="$master_key" '
    /^VEASEL_API_TOKEN=/ { print "VEASEL_API_TOKEN=" tok; next }
    /^VEASEL_MASTER_KEY=/ { print "VEASEL_MASTER_KEY=" key; next }
    { print }
  ' .env > "$tmp_env"
  mv "$tmp_env" .env
  chmod 600 .env
  echo "Generated .env with fresh VEASEL_API_TOKEN and VEASEL_MASTER_KEY."
else
  echo "Using existing .env file."
fi

# shellcheck disable=SC1091
set -a && source .env && set +a

compose_args=(-f docker-compose.yml)
if [ "$WITH_CADDY" = "true" ]; then
  compose_args+=(-f docker-compose.caddy.yml)
fi
if [ "$WITH_RUNNER" = "true" ]; then
  compose_args+=(--profile runner)
fi

docker compose "${compose_args[@]}" up -d --build

port="${VEASEL_PORT:-4097}"
echo "Waiting for Veasel server readiness at http://127.0.0.1:${port}/v1/readyz ..."
for _ in $(seq 1 40); do
  if curl -fsS "http://127.0.0.1:${port}/v1/readyz" >/dev/null 2>&1; then
    echo "Veasel self-hosted server is ready at http://127.0.0.1:${port}"
    echo ""
    echo "Next steps:"
    echo "  1) Sign in with passwordless email magic-code in the Web UI:"
    echo "       http://127.0.0.1:${port}"
    if [ -z "${VEASEL_SMTP_HOST:-}" ]; then
      echo "     (VEASEL_SMTP_HOST is unset; read the 6-digit stdout code via:"
      echo "       docker compose logs -f veasel-server | grep 'Magic code')"
    fi
    echo "  2) Pair a remote or headless CLI session via PKCE:"
    echo "       veasel auth login --server http://127.0.0.1:${port} --remote"
    echo "  3) Enable runner node boot autostart on a Linux/macOS runner host:"
    echo "       veasel node autostart enable --server http://127.0.0.1:${port} --token <vs_node_...> --workspace-root /var/lib/veasel-runner/workspace"
    exit 0
  fi
  sleep 2
done

echo "Timed out waiting for Veasel server readiness." >&2
docker compose "${compose_args[@]}" logs --tail=50 veasel-server >&2 || true
exit 1
