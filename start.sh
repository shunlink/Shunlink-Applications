#!/usr/bin/env bash
# Local stack: Postgres/Redis, then Bidding (broker :3001, app :3002) + TMS (:3000).
#
# Default is development: Next.js dev servers with hot reload (no full build on every start).
# Use --prod when you need production builds (`next start`).
#
# Usage: ./start.sh [--dev] [--prod] [--no-docker] [--skip-build] [--force-build]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMS_DIR="$ROOT/tms"
BIDDING_DIR="$ROOT/Bidding"
BIDDING_DB_DIR="$ROOT/Bidding/bidding"

SKIP_DOCKER=false
SKIP_BUILD=false
FORCE_BUILD=false
# Dev by default — edits apply via Fast Refresh without restarting this script.
PROD_MODE=false

for arg in "$@"; do
  case "$arg" in
    --no-docker) SKIP_DOCKER=true ;;
    --skip-build) SKIP_BUILD=true ;;
    --force-build) FORCE_BUILD=true ;;
    --prod) PROD_MODE=true ;;
    --dev) PROD_MODE=false ;;
    -h|--help)
      cat <<'EOF'
Usage: ./start.sh [options]

  Default (--dev):  No production build. Runs `next dev` with hot reload.
                    Change source files and refresh the browser — no restart.

  --prod           Production: `next build` (when needed) + `next start`.
  --skip-build     With --prod: skip build even if .next is missing (use last build).
  --force-build    With --prod: always run full build for TMS, broker, and bidding app.
  --no-docker      Do not start Postgres/Redis (must already be on 5433, 5434, 6379).

Examples:
  ./start.sh                  # daily dev — no build, hot reload
  ./start.sh --prod           # prod-like; builds only if .next output is missing
  ./start.sh --prod --force-build
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (try --help)" >&2
      exit 1
      ;;
  esac
done

BIDDING_PID=""
TMS_PID=""

log() {
  printf '\n\033[1;36m[start.sh]\033[0m %s\n' "$*"
}

die() {
  printf '\n\033[1;31m[start.sh]\033[0m %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

wait_for_tcp() {
  local host=$1 port=$2 label=$3
  local deadline=$((SECONDS + 90))
  log "Waiting for $label ($host:$port)…"
  while (( SECONDS < deadline )); do
    if (echo >/dev/tcp/"$host"/"$port") 2>/dev/null; then
      log "$label is listening."
      return 0
    fi
    sleep 1
  done
  die "Timed out waiting for $label on $host:$port"
}

http_ready() {
  local url=$1
  local code
  code="$(curl -s -o /dev/null -w "%{http_code}" --max-time 3 "$url" 2>/dev/null || echo "000")"
  [[ "$code" != "000" && "$code" -lt 500 ]]
}

wait_for_http() {
  local url=$1 label=$2
  local deadline=$((SECONDS + 180))
  log "Waiting for $label at $url …"
  while (( SECONDS < deadline )); do
    if http_ready "$url"; then
      log "$label is up."
      return 0
    fi
    sleep 0.75
  done
  die "Timed out waiting for $label at $url"
}

# True when a Next.js production build exists in dir.
has_next_build() {
  local dir=$1
  [[ -f "$dir/.next/BUILD_ID" ]]
}

# `next dev` + leftover `next build` output causes missing vendor-chunk ENOENT errors.
clear_prod_next_before_dev() {
  local name=$1 dir=$2
  if [[ -f "$dir/.next/BUILD_ID" ]]; then
    log "$name: clearing production .next before dev (prevents lucide vendor-chunk errors)…"
    rm -rf "$dir/.next"
  fi
}

run_build_if_needed() {
  local name=$1 dir=$2
  if [[ "$SKIP_BUILD" == true ]]; then
    log "Skipping build for $name (--skip-build)."
    return 0
  fi
  if [[ "$FORCE_BUILD" == true ]]; then
    log "Building $name (--force-build)…"
    (cd "$dir" && npm run build)
    return 0
  fi
  if has_next_build "$dir"; then
    log "$name: reusing existing .next (use --force-build to rebuild)."
    return 0
  fi
  log "Building $name (no .next yet)…"
  (cd "$dir" && npm run build)
}

cleanup() {
  local exit_code=${1:-0}
  if [[ -n "$TMS_PID" ]] && kill -0 "$TMS_PID" 2>/dev/null; then
    log "Stopping TMS (pid $TMS_PID)…"
    kill -TERM "$TMS_PID" 2>/dev/null || true
    pkill -P "$TMS_PID" 2>/dev/null || true
  fi
  if [[ -n "$BIDDING_PID" ]] && kill -0 "$BIDDING_PID" 2>/dev/null; then
    log "Stopping Bidding stack (pid $BIDDING_PID)…"
    kill -TERM "$BIDDING_PID" 2>/dev/null || true
    pkill -P "$BIDDING_PID" 2>/dev/null || true
  fi
  exit "$exit_code"
}

on_signal() {
  cleanup 0
}

main() {
  require_cmd docker
  require_cmd npm
  require_cmd curl
  [[ -d "$TMS_DIR" ]] || die "Missing $TMS_DIR"
  [[ -d "$BIDDING_DIR" ]] || die "Missing $BIDDING_DIR"
  [[ -f "$BIDDING_DB_DIR/docker-compose.yml" ]] || die "Missing bidding docker-compose.yml"

  trap on_signal INT TERM

  if [[ "$SKIP_DOCKER" == false ]]; then
    log "Starting TMS Postgres + Redis…"
    (cd "$TMS_DIR" && docker compose up -d db redis)

    log "Starting Bidding Postgres…"
    (cd "$BIDDING_DB_DIR" && docker compose up -d)

    wait_for_tcp 127.0.0.1 5433 "TMS Postgres"
    wait_for_tcp 127.0.0.1 5434 "Bidding Postgres"
    wait_for_tcp 127.0.0.1 6379 "Redis"
  else
    log "Skipping Docker (--no-docker). Ensure DBs are already running on 5433, 5434, and Redis on 6379."
  fi

  export BIDDING_DEV_URL="${BIDDING_DEV_URL:-http://127.0.0.1:3002}"
  export SITE_PORT="${SITE_PORT:-3001}"
  export BIDDING_PORT="${BIDDING_PORT:-3002}"

  if [[ "$PROD_MODE" == true ]]; then
    run_build_if_needed "bidding app" "$BIDDING_DB_DIR"
    run_build_if_needed "broker" "$BIDDING_DIR"
    run_build_if_needed "TMS" "$TMS_DIR"

    log "Starting broker + bidding (production)…"
    (
      cd "$BIDDING_DIR"
      exec npm run start:with-bidding
    ) &
    BIDDING_PID=$!

    wait_for_http "${BIDDING_DEV_URL%/}/bidding" "Bidding app :$BIDDING_PORT"
    wait_for_http "http://127.0.0.1:${SITE_PORT}/bidding" "Broker proxy :$SITE_PORT"

    log "Starting TMS (npm start on :3000)…"
    (
      cd "$TMS_DIR"
      exec npm run start
    ) &
    TMS_PID=$!

    MODE_NOTE="Production builds (next start). Rebuild with --prod --force-build, then restart."
  else
    log "Development mode: no production build; Next.js hot reload is enabled."
    clear_prod_next_before_dev "bidding app" "$BIDDING_DB_DIR"
    clear_prod_next_before_dev "broker" "$BIDDING_DIR"
    clear_prod_next_before_dev "TMS" "$TMS_DIR"

    log "Starting broker + bidding (dev)…"
    (
      cd "$BIDDING_DIR"
      exec npm run dev:with-bidding
    ) &
    BIDDING_PID=$!

    wait_for_http "${BIDDING_DEV_URL%/}/bidding" "Bidding app :$BIDDING_PORT"
    wait_for_http "http://127.0.0.1:${SITE_PORT}/bidding" "Broker proxy :$SITE_PORT"

    log "Starting TMS (npm run dev on :3000)…"
    (
      cd "$TMS_DIR"
      exec npm run dev
    ) &
    TMS_PID=$!

    MODE_NOTE="Dev servers (next dev). Save files — changes apply without restarting start.sh."
  fi

  cat <<EOF

  ─────────────────────────────────────────────────────────
  TMS admin     http://localhost:3000/bidding-management
  TMS app       http://localhost:3000
  Broker        http://localhost:${SITE_PORT}
  Bidding       http://localhost:${SITE_PORT}/bidding
  ─────────────────────────────────────────────────────────
  ${MODE_NOTE}
  Press Ctrl+C to stop TMS and Bidding (Docker keeps running).

EOF

  while true; do
    if ! kill -0 "$BIDDING_PID" 2>/dev/null; then
      wait "$BIDDING_PID" || true
      die "Bidding stack exited unexpectedly."
    fi
    if ! kill -0 "$TMS_PID" 2>/dev/null; then
      wait "$TMS_PID" || true
      die "TMS exited unexpectedly."
    fi
    sleep 2
  done
}

main "$@"