#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

for cmd in docker curl jq openssl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required tool: $cmd" >&2
    exit 1
  fi
done

SMOKE_PORT="${VEASEL_SMOKE_PORT:-14097}"
PROJECT_NAME="veasel-smoke-$$"
SMOKE_ENV="$(mktemp)"
LOCAL_SRC_TAR="${ROOT_DIR}/veasel-local-src.tar.gz"

cleanup() {
  local rc=$?
  docker compose -p "$PROJECT_NAME" --env-file "$SMOKE_ENV" -f docker-compose.yml --profile runner down -v --remove-orphans >/dev/null 2>&1 || true
  rm -f "$SMOKE_ENV" "$LOCAL_SRC_TAR"
  if [ -n "${VEASEL_SRC_DIR:-}" ]; then
    docker rmi -f "veasel-server:${IMAGE_TAG}" "veasel-runner:${IMAGE_TAG}" >/dev/null 2>&1 || true
  fi
  exit "$rc"
}
trap cleanup EXIT

API_TOKEN="$(openssl rand -hex 32)"
MASTER_KEY="$(openssl rand -hex 32)"

SERVER_IMAGE="${VEASEL_SERVER_IMAGE:-veasel-server}"
RUNNER_IMAGE="${VEASEL_RUNNER_IMAGE:-veasel-runner}"
IMAGE_TAG="${VEASEL_IMAGE_TAG:-latest}"

if [ -n "${VEASEL_SRC_DIR:-}" ]; then
  if [ ! -d "$VEASEL_SRC_DIR" ]; then
    echo "VEASEL_SRC_DIR does not exist: $VEASEL_SRC_DIR" >&2
    exit 1
  fi
  echo "Packaging local Veasel source from: $VEASEL_SRC_DIR"
  (
    cd "$VEASEL_SRC_DIR"
    # shellcheck disable=SC2035
    tar \
      --exclude='.git' \
      --exclude='desktop/node_modules' \
      --exclude='desktop/target' \
      --exclude='desktop/dist' \
      --exclude='desktop/playwright-report' \
      --exclude='desktop/test-results' \
      --exclude='tui/node_modules' \
      --exclude='dist' \
      -czf "$LOCAL_SRC_TAR" \
      .v-version v.mod extensions static desktop *.v *.c *.h
  )
  IMAGE_TAG="smoke-$$"
fi

cat > "$SMOKE_ENV" <<EOF
VEASEL_API_TOKEN=${API_TOKEN}
VEASEL_MASTER_KEY=${MASTER_KEY}
VEASEL_SELF_HOSTED=1
VEASEL_PORT=${SMOKE_PORT}
VEASEL_PUBLIC_URL=http://127.0.0.1:${SMOKE_PORT}
VEASEL_ALLOW_HOSTS=localhost,127.0.0.1,veasel-server
VEASEL_ALLOW_ORIGINS=http://localhost:${SMOKE_PORT},http://127.0.0.1:${SMOKE_PORT}
VEASEL_AUTH_MAGIC_CODE_ENABLED=1
VEASEL_SERVER_IMAGE=${SERVER_IMAGE}
VEASEL_RUNNER_IMAGE=${RUNNER_IMAGE}
VEASEL_IMAGE_TAG=${IMAGE_TAG}
VEASEL_SERVER_URL=http://veasel-server:4097
VEASEL_NODE_LABELS=linux,docker,smoke
EOF
chmod 600 "$SMOKE_ENV"

dc() {
  docker compose -p "$PROJECT_NAME" --env-file "$SMOKE_ENV" -f docker-compose.yml "$@"
}

if [ "${VEASEL_SKIP_BUILD:-0}" != "1" ]; then
  dc build veasel-server
  dc build veasel-runner
fi

echo "Starting veasel-server on 127.0.0.1:${SMOKE_PORT} ..."
dc up -d veasel-server

BASE_URL="http://127.0.0.1:${SMOKE_PORT}"
for _ in $(seq 1 45); do
  if curl -fsS "${BASE_URL}/v1/readyz" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

echo "1) Verifying unauthenticated /v1/health and /v1/readyz ..."
health_body="$(curl -fsS "${BASE_URL}/v1/health")"
if [ "$health_body" != '{"healthy":true,"auth":"bearer","protocol":1}' ]; then
  echo "Unexpected unauthenticated /v1/health payload: $health_body" >&2
  exit 1
fi

ready_body="$(curl -fsS "${BASE_URL}/v1/readyz")"
echo "$ready_body" | jq -e '.ready == true and .self_hosted == true' >/dev/null

echo "2) Verifying static Web UI root serves HTTP 200 in self-hosted mode ..."
root_code="$(curl -s -o /dev/null -w '%{http_code}' "${BASE_URL}/")"
if [ "$root_code" != "200" ]; then
  echo "Expected HTTP 200 on /, got $root_code" >&2
  exit 1
fi

auth_hdr="Authorization: Bearer ${API_TOKEN}"

echo "3) Creating organization ..."
org_resp="$(curl -fsS -X POST "${BASE_URL}/v1/orgs" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d '{"slug":"smoke-corp","name":"Smoke Corp"}')"
org_id="$(echo "$org_resp" | jq -er '.organization.id // .id')"

echo "4) Creating shared fleet / squad ..."
fleet_resp="$(curl -fsS -X POST "${BASE_URL}/v1/fleets" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d "$(jq -nc --arg org_id "$org_id" '{
    org_id: $org_id,
    slug: "smoke-squad",
    name: "Smoke Squad",
    description: "Verification squad",
    handoff_mode: "leader",
    execution_policy: "ask",
    visibility: "org",
    members: [
      {
        preset_id: "smoke-lead",
        name: "Smoke Lead",
        role: "leader",
        specialty: "architecture",
        system_prompt: "Respond concisely.",
        harness: "native",
        provider: "mock",
        model: "mock-model"
      }
    ]
  }')")"
fleet_id="$(echo "$fleet_resp" | jq -er '.id // .fleet.id')"

echo "5) Creating and sharing project ..."
proj_resp="$(curl -fsS -X POST "${BASE_URL}/v1/projects" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d '{"name":"Smoke Project","workspace":"/var/lib/veasel","directories":["/var/lib/veasel"]}')"
project_id="$(echo "$proj_resp" | jq -er '.project.id // .id')"

curl -fsS -X PUT "${BASE_URL}/v1/projects/${project_id}/sharing" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d "$(jq -nc --arg org_id "$org_id" --arg fleet_id "$fleet_id" '{
    org_id: $org_id,
    visibility: "org",
    default_fleet_id: $fleet_id
  }')" >/dev/null

echo "6) Registering remote runner node ..."
node_resp="$(curl -fsS -X POST "${BASE_URL}/v1/nodes" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d "$(jq -nc --arg org_id "$org_id" '{
    org_id: $org_id,
    name: "docker-smoke-runner",
    labels: ["linux", "docker", "smoke"],
    max_concurrent_runs: 2
  }')")"
node_id="$(echo "$node_resp" | jq -er '.node.id // .id')"
node_token="$(echo "$node_resp" | jq -er '.token')"

echo "7) Starting veasel-runner container and waiting for online heartbeat ..."
printf 'VEASEL_NODE_TOKEN=%s\n' "$node_token" >> "$SMOKE_ENV"
dc --profile runner up -d veasel-runner

node_online=false
for _ in $(seq 1 30); do
  nodes_json="$(curl -fsS "${BASE_URL}/v1/nodes?org_id=${org_id}" -H "$auth_hdr")"
  if echo "$nodes_json" | jq -e --arg nid "$node_id" '
    (.nodes // .) | map(select(.id == $nid and .status == "online")) | length == 1
  ' >/dev/null 2>&1; then
    node_online=true
    break
  fi
  sleep 2
done

if [ "$node_online" != "true" ]; then
  echo "Runner node failed to reach online status." >&2
  dc --profile runner logs --tail=50 veasel-runner >&2 || true
  exit 1
fi

echo "8) Launching shared fleet dispatch on remote runner node ..."
launch_resp="$(curl -fsS -X POST "${BASE_URL}/v1/fleets/${fleet_id}/launch" \
  -H "$auth_hdr" \
  -H "Content-Type: application/json" \
  -d "$(jq -nc --arg org_id "$org_id" --arg project_id "$project_id" --arg node_id "$node_id" '{
    org_id: $org_id,
    project_id: $project_id,
    node_id: $node_id,
    prompt: "Verify remote runner lease acquisition."
  }')")"
lease_id="$(echo "$launch_resp" | jq -er '.lease_id // .lease.id // .dispatch_id // empty')"
if [ -z "$lease_id" ]; then
  echo "Expected lease_id from remote fleet launch, got: $launch_resp" >&2
  exit 1
fi

echo "9) Waiting for runner node to execute and complete lease ${lease_id} ..."
lease_done=false
for _ in $(seq 1 30); do
  leases_json="$(curl -fsS "${BASE_URL}/v1/nodes?org_id=${org_id}&include_leases=1" -H "$auth_hdr" 2>/dev/null || true)"
  if [ -n "$leases_json" ]; then
    if echo "$leases_json" | jq -e --arg lid "$lease_id" '
      (.leases // []) | map(select(.id == $lid and .status == "completed")) | length == 1
    ' >/dev/null 2>&1; then
      lease_done=true
      break
    fi
    if echo "$leases_json" | jq -e --arg lid "$lease_id" '
      (.leases // []) | map(select(.id == $lid and (.status == "failed" or .status == "cancelled"))) | length >= 1
    ' >/dev/null 2>&1; then
      echo "Lease ${lease_id} ended in failed/cancelled state:" >&2
      echo "$leases_json" | jq --arg lid "$lease_id" '(.leases // []) | map(select(.id == $lid))' >&2
      dc --profile runner logs --tail=50 veasel-runner >&2 || true
      exit 1
    fi
  fi
  sleep 2
done

if [ "$lease_done" != "true" ]; then
  echo "Lease ${lease_id} did not reach completed status in time." >&2
  dc --profile runner logs --tail=50 veasel-runner >&2 || true
  exit 1
fi

echo "10) Verifying enterprise audit log entries ..."
audit_json="$(curl -fsS "${BASE_URL}/v1/audit?org_id=${org_id}&limit=20" -H "$auth_hdr")"
echo "$audit_json" | jq -e '
  (.entries // .audit // []) as $entries
  | ($entries | map(select(.action == "fleet.launched_remote")) | length >= 1)
  and ($entries | map(select(.action == "lease.completed")) | length >= 1)
' >/dev/null

echo "11) Verifying unified /v1/autopilots auth gate and list contract ..."
autopilots_unauth_code="$(curl -s -o /dev/null -w '%{http_code}' "${BASE_URL}/v1/autopilots")"
if [ "$autopilots_unauth_code" != "401" ]; then
  echo "Expected HTTP 401 for unauthenticated /v1/autopilots, got $autopilots_unauth_code" >&2
  exit 1
fi
autopilots_resp="$(curl -fsS "${BASE_URL}/v1/autopilots" -H "$auth_hdr")"
echo "$autopilots_resp" | jq -e '(.autopilots | type) == "array"' >/dev/null

echo "12) Verifying /v1/auth/magic-code/request contract (stdout fallback when SMTP unset) ..."
magic_resp_file="$(mktemp)"
magic_code_http="$(curl -s -o "$magic_resp_file" -w '%{http_code}' \
  -X POST "${BASE_URL}/v1/auth/magic-code/request" \
  -H "Content-Type: application/json" \
  -d '{"email":"smoke@example.com"}')"
if [ "$magic_code_http" = "200" ] || [ "$magic_code_http" = "202" ]; then
  if ! jq -e '.ok == true or .sent == true or .status == "ok"' "$magic_resp_file" >/dev/null 2>&1; then
    echo "Unexpected /v1/auth/magic-code/request JSON response: $(cat "$magic_resp_file")" >&2
    rm -f "$magic_resp_file"
    exit 1
  fi
  server_logs="$(dc logs --tail=100 veasel-server)"
  if ! grep -q 'Magic code for smoke@example.com:' <<< "$server_logs"; then
    echo "Expected stdout magic code log line for smoke@example.com when VEASEL_SMTP_HOST is unset" >&2
    rm -f "$magic_resp_file"
    exit 1
  fi
elif [ "$magic_code_http" != "401" ]; then
  echo "Expected HTTP 200/202 (or 401 on pre-M1 image) from /v1/auth/magic-code/request, got ${magic_code_http}: $(cat "$magic_resp_file")" >&2
  rm -f "$magic_resp_file"
  exit 1
fi
rm -f "$magic_resp_file"

echo "Compose smoke test passed: health, readyz, web UI, org, fleet, project sharing, runner heartbeat, lease execution, audit log, autopilots, and magic-code contract verified."
