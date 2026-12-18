#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_FILE="${COMPOSE_FILE:-${ROOT_DIR}/docker-compose.yml}"

usage() {
  cat <<'EOF'
Usage:
  scripts/backup-restore.sh backup [--dir <backup-dir>] [--data-dir <local-dir>]
  scripts/backup-restore.sh restore <archive.tar.gz> [--data-dir <local-dir>]

Creates a WAL-safe SQLite snapshot via `sqlite3 .backup`, verifies
`PRAGMA integrity_check;`, and packages state into a 0600 tar.gz archive.
By default operates on the Docker Compose `veasel-server` volume; pass
`--data-dir <path>` to target a local systemd/host data directory instead.
EOF
}

if [ $# -lt 1 ]; then
  usage
  exit 1
fi

ACTION="$1"
shift

BACKUP_DIR="${ROOT_DIR}/backups"
LOCAL_DATA_DIR=""
ARCHIVE_PATH=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dir)
      BACKUP_DIR="${2:?--dir requires a path}"
      shift 2
      ;;
    --data-dir)
      LOCAL_DATA_DIR="${2:?--data-dir requires a path}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      if [ "$ACTION" = "restore" ] && [ -z "$ARCHIVE_PATH" ]; then
        ARCHIVE_PATH="$1"
        shift
      else
        echo "Unknown argument: $1" >&2
        exit 1
      fi
      ;;
  esac
done

verify_sqlite() {
  local db_file="$1"
  local check
  check="$(sqlite3 "$db_file" 'PRAGMA integrity_check;' | tr -d '[:space:]')"
  if [ "$check" != "ok" ]; then
    echo "SQLite integrity check failed for ${db_file}: ${check}" >&2
    exit 1
  fi
}

do_backup() {
  mkdir -p "$BACKUP_DIR"
  chmod 700 "$BACKUP_DIR"
  local stamp work_dir out_archive
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  work_dir="$(mktemp -d)"
  trap 'rm -rf "$work_dir"' RETURN
  out_archive="${BACKUP_DIR}/veasel-backup-${stamp}.tar.gz"

  if [ -n "$LOCAL_DATA_DIR" ]; then
    if [ ! -f "${LOCAL_DATA_DIR}/veasel.sqlite3" ]; then
      echo "Database not found: ${LOCAL_DATA_DIR}/veasel.sqlite3" >&2
      exit 1
    fi
    sqlite3 "${LOCAL_DATA_DIR}/veasel.sqlite3" ".backup '${work_dir}/veasel.sqlite3'"
    verify_sqlite "${work_dir}/veasel.sqlite3"
    if [ -d "${LOCAL_DATA_DIR}/plugins" ]; then
      cp -a "${LOCAL_DATA_DIR}/plugins" "${work_dir}/plugins"
    fi
    if [ -d "${LOCAL_DATA_DIR}/uploads" ]; then
      cp -a "${LOCAL_DATA_DIR}/uploads" "${work_dir}/uploads"
    fi
  else
    local cid
    cid="$(docker compose -f "$COMPOSE_FILE" ps -q veasel-server)"
    if [ -z "$cid" ]; then
      echo "veasel-server container is not running; start it or pass --data-dir." >&2
      exit 1
    fi
    docker exec "$cid" sh -ec '
      rm -f /tmp/veasel-snapshot.sqlite3
      sqlite3 /var/lib/veasel/veasel.sqlite3 ".backup '\''/tmp/veasel-snapshot.sqlite3'\''"
      sqlite3 /tmp/veasel-snapshot.sqlite3 "PRAGMA integrity_check;" | grep -qx "ok"
    '
    docker cp "${cid}:/tmp/veasel-snapshot.sqlite3" "${work_dir}/veasel.sqlite3"
    docker exec "$cid" rm -f /tmp/veasel-snapshot.sqlite3
    verify_sqlite "${work_dir}/veasel.sqlite3"
    docker cp "${cid}:/var/lib/veasel/plugins" "${work_dir}/plugins" 2>/dev/null || true
    docker cp "${cid}:/var/lib/veasel/uploads" "${work_dir}/uploads" 2>/dev/null || true
  fi

  tar -C "$work_dir" -czf "$out_archive" .
  chmod 600 "$out_archive"
  echo "Verified backup written to: $out_archive"
}

do_restore() {
  if [ -z "$ARCHIVE_PATH" ] || [ ! -f "$ARCHIVE_PATH" ]; then
    echo "Restore archive not found: ${ARCHIVE_PATH:-<missing>}" >&2
    exit 1
  fi
  local work_dir
  work_dir="$(mktemp -d)"
  trap 'rm -rf "$work_dir"' RETURN
  tar -C "$work_dir" -xzf "$ARCHIVE_PATH"
  if [ ! -f "${work_dir}/veasel.sqlite3" ]; then
    echo "Archive does not contain veasel.sqlite3" >&2
    exit 1
  fi
  verify_sqlite "${work_dir}/veasel.sqlite3"

  if [ -n "$LOCAL_DATA_DIR" ]; then
    mkdir -p "$LOCAL_DATA_DIR"
    rm -f "${LOCAL_DATA_DIR}/veasel.sqlite3-wal" "${LOCAL_DATA_DIR}/veasel.sqlite3-shm"
    cp "${work_dir}/veasel.sqlite3" "${LOCAL_DATA_DIR}/veasel.sqlite3"
    if [ -d "${work_dir}/plugins" ]; then
      rm -rf "${LOCAL_DATA_DIR}/plugins"
      cp -a "${work_dir}/plugins" "${LOCAL_DATA_DIR}/plugins"
    fi
    if [ -d "${work_dir}/uploads" ]; then
      rm -rf "${LOCAL_DATA_DIR}/uploads"
      cp -a "${work_dir}/uploads" "${LOCAL_DATA_DIR}/uploads"
    fi
    echo "Restored verified state into ${LOCAL_DATA_DIR}."
  else
    docker compose -f "$COMPOSE_FILE" stop veasel-server
    docker compose -f "$COMPOSE_FILE" run --rm --no-deps --entrypoint /bin/sh \
      -v "${work_dir}:/backup:ro" veasel-server -ec '
        rm -f /var/lib/veasel/veasel.sqlite3-wal /var/lib/veasel/veasel.sqlite3-shm
        cp /backup/veasel.sqlite3 /var/lib/veasel/veasel.sqlite3
        if [ -d /backup/plugins ]; then
          rm -rf /var/lib/veasel/plugins
          cp -a /backup/plugins /var/lib/veasel/plugins
        fi
        if [ -d /backup/uploads ]; then
          rm -rf /var/lib/veasel/uploads
          cp -a /backup/uploads /var/lib/veasel/uploads
        fi
      '
    docker compose -f "$COMPOSE_FILE" start veasel-server
    echo "Restored verified state into Docker Compose veasel-server."
  fi
}

case "$ACTION" in
  backup) do_backup ;;
  restore) do_restore ;;
  *)
    usage
    exit 1
    ;;
esac
