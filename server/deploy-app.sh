#!/usr/bin/env bash
# deploy-app — blue/green deploys behind Caddy, with health checks and rollback.
#
#   deploy-app init                          first boot: placeholder site + HTTPS cert
#   deploy-app deploy <image> [registry-user] pull, start in idle slot, health-check, switch
#                                            (registry token is read from stdin when a user is given)
#   deploy-app rollback                      switch back to the previous slot
#   deploy-app status                        show slots and which one is live
#   deploy-app logs [lines]                  logs of the live container
#
# Two slots: blue on 127.0.0.1:8081, green on 127.0.0.1:8082. A new release
# starts in the idle slot; Caddy is only switched after it passes the health
# check, so a broken release never takes the site down.

set -Eeuo pipefail

CONF_FILE="${DEPLOY_APP_CONF:-/etc/deploy-app.conf}"
ENV_FILE="${DEPLOY_APP_ENV:-/etc/deploy-app.env}"
STATE_DIR="${DEPLOY_APP_STATE:-/var/lib/deploy-app}"
CADDYFILE="${DEPLOY_APP_CADDYFILE:-/etc/caddy/Caddyfile}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-60}"

DOMAIN=""
ACME_EMAIL=""
APP_PORT="8080"
HEALTH_PATH="/healthz"
# shellcheck source=/dev/null
[[ -f "$CONF_FILE" ]] && source "$CONF_FILE"

log() { printf '[deploy-app] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

slot_port() { case "$1" in blue) echo 8081 ;; green) echo 8082 ;; *) die "bad slot $1" ;; esac; }
other_slot() { [[ "$1" == "blue" ]] && echo green || echo blue; }
active_slot() { cat "$STATE_DIR/active" 2>/dev/null || echo ""; }
slot_image() { cat "$STATE_DIR/image_$1" 2>/dev/null || echo ""; }

resolve_domain() {
  if [[ -n "$DOMAIN" ]]; then echo "$DOMAIN"; return; fi
  if [[ -s "$STATE_DIR/domain" ]]; then cat "$STATE_DIR/domain"; return; fi
  local ip
  ip="$(curl -fsS --max-time 5 https://api.ipify.org || curl -fsS --max-time 5 https://ifconfig.me)" \
    || die "no DOMAIN set and could not detect the public IP"
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "unexpected public IP: $ip"
  echo "${ip//./-}.sslip.io" | tee "$STATE_DIR/domain"
}

# $1 = upstream port, or empty for the "nothing deployed yet" page
write_caddyfile() {
  local port="$1" domain tmp
  domain="$(resolve_domain)"
  tmp="$(mktemp)"
  {
    if [[ -n "$ACME_EMAIL" ]]; then
      printf '{\n\temail %s\n}\n\n' "$ACME_EMAIL"
    fi
    printf '%s {\n\tencode zstd gzip\n' "$domain"
    if [[ -n "$port" ]]; then
      printf '\treverse_proxy 127.0.0.1:%s\n' "$port"
    else
      printf '\trespond "Server is ready. No app deployed yet." 503\n'
    fi
    printf '}\n'
  } >"$tmp"
  caddy validate --adapter caddyfile --config "$tmp" >/dev/null 2>&1 \
    || { cat "$tmp" >&2; rm -f "$tmp"; die "generated Caddyfile is invalid"; }
  install -m 0644 "$tmp" "$CADDYFILE"
  rm -f "$tmp"
  systemctl reload caddy 2>/dev/null || systemctl restart caddy
  log "caddy -> ${port:-placeholder} for https://$domain"
}

wait_healthy() {
  local slot="$1" port url deadline
  port="$(slot_port "$slot")"
  url="http://127.0.0.1:${port}${HEALTH_PATH}"
  deadline=$(( SECONDS + HEALTH_TIMEOUT ))
  log "waiting up to ${HEALTH_TIMEOUT}s for $url"
  while (( SECONDS < deadline )); do
    if [[ "$(docker inspect -f '{{.State.Running}}' "app-$slot" 2>/dev/null)" != "true" ]]; then
      log "container app-$slot exited"
      return 1
    fi
    if curl -fs -o /dev/null --max-time 3 "$url" 2>/dev/null; then
      log "app-$slot is healthy"
      return 0
    fi
    sleep 2
  done
  return 1
}

start_slot() {
  local slot="$1" image="$2" port
  port="$(slot_port "$slot")"
  docker rm -f "app-$slot" >/dev/null 2>&1 || true
  docker run -d \
    --name "app-$slot" \
    --restart unless-stopped \
    --env-file "$ENV_FILE" \
    -p "127.0.0.1:${port}:${APP_PORT}" \
    --log-opt max-size=10m --log-opt max-file=3 \
    --label deploy-app.slot="$slot" \
    "$image" >/dev/null
  echo "$image" >"$STATE_DIR/image_$slot"
}

cmd_init() {
  mkdir -p "$STATE_DIR"
  [[ -f "$ENV_FILE" ]] || install -m 0600 /dev/null "$ENV_FILE"
  local active
  active="$(active_slot)"
  if [[ -n "$active" ]]; then
    write_caddyfile "$(slot_port "$active")"
  else
    write_caddyfile ""
  fi
}

cmd_deploy() {
  local image="${1:-}" reg_user="${2:-}"
  # registry[:port]/path...[:tag][@digest] — no spaces, quotes or shell characters
  [[ "$image" =~ ^[a-z0-9][a-z0-9._-]*(:[0-9]+)?(/[a-z0-9._-]+)*(:[A-Za-z0-9._-]+)?(@sha256:[a-f0-9]{64})?$ ]] \
    || die "invalid image reference: '$image'"

  if [[ -n "$reg_user" ]]; then
    [[ "$reg_user" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid registry user"
    local registry="${image%%/*}"
    # Token comes on stdin, is used once, and is not stored on the server.
    export DOCKER_CONFIG
    DOCKER_CONFIG="$(mktemp -d)"
    trap 'rm -rf "$DOCKER_CONFIG"' EXIT
    docker login "$registry" -u "$reg_user" --password-stdin >/dev/null \
      || die "registry login failed"
  fi

  log "pulling $image"
  docker pull -q "$image" >/dev/null

  local live new
  live="$(active_slot)"
  if [[ -n "$live" ]]; then new="$(other_slot "$live")"; else new="blue"; fi

  # The idle slot may hold the previous release (the rollback target).
  # Park it under another name so a failed deploy can put it back.
  local parked="" old_image
  old_image="$(slot_image "$new")"
  docker rm -f "app-$new-parked" >/dev/null 2>&1 || true
  if docker container inspect "app-$new" >/dev/null 2>&1; then
    docker rename "app-$new" "app-$new-parked"
    parked="app-$new-parked"
  fi

  log "starting $image in slot $new"
  start_slot "$new" "$image"

  if ! wait_healthy "$new"; then
    log "health check FAILED — last logs from app-$new:"
    docker logs --tail 40 "app-$new" >&2 || true
    docker rm -f "app-$new" >/dev/null 2>&1 || true
    if [[ -n "$parked" ]]; then
      docker rename "$parked" "app-$new"
      echo "$old_image" >"$STATE_DIR/image_$new"
    else
      rm -f "$STATE_DIR/image_$new"
    fi
    die "deploy aborted; ${live:-nothing} is still live"
  fi
  [[ -n "$parked" ]] && docker rm -f "$parked" >/dev/null 2>&1

  write_caddyfile "$(slot_port "$new")"
  echo "$new" >"$STATE_DIR/active"

  if [[ -n "$live" ]]; then
    docker stop "app-$live" >/dev/null 2>&1 || true
    log "stopped app-$live (kept for rollback)"
  fi

  # Remove images no container uses (the stopped rollback container keeps its image).
  docker image prune -af >/dev/null 2>&1 || true
  log "LIVE: $image (slot $new)"
}

cmd_rollback() {
  local live prev image
  live="$(active_slot)"
  [[ -n "$live" ]] || die "nothing deployed yet"
  prev="$(other_slot "$live")"
  image="$(slot_image "$prev")"
  [[ -n "$image" ]] || die "no previous release to roll back to"

  log "rolling back to $image (slot $prev)"
  if ! docker start "app-$prev" >/dev/null 2>&1; then
    start_slot "$prev" "$image"
  fi
  wait_healthy "$prev" || die "previous release is not healthy either; $live is still live"

  write_caddyfile "$(slot_port "$prev")"
  echo "$prev" >"$STATE_DIR/active"
  docker stop "app-$live" >/dev/null 2>&1 || true
  log "LIVE: $image (slot $prev)"
}

cmd_status() {
  local live s
  live="$(active_slot)"
  echo "domain: https://$(resolve_domain)"
  for s in blue green; do
    local st
    st="$(docker container inspect -f '{{.State.Status}}' "app-$s" 2>/dev/null)" || st="absent"
    printf '%-5s port %s  %-8s %s%s\n' "$s" "$(slot_port "$s")" "$st" \
      "$(slot_image "$s")" "$([[ "$s" == "$live" ]] && echo '  <- LIVE')"
  done
}

cmd_logs() {
  local live
  live="$(active_slot)"
  [[ -n "$live" ]] || die "nothing deployed yet"
  docker logs --tail "${1:-100}" "app-$live"
}

main() {
  [[ $EUID -eq 0 ]] || die "run as root (sudo deploy-app ...)"
  mkdir -p "$STATE_DIR"
  exec 9>"$STATE_DIR/lock"
  flock -w 300 9 || die "another deploy is running"

  local cmd="${1:-}"
  shift || true
  case "$cmd" in
    init) cmd_init ;;
    deploy) cmd_deploy "$@" ;;
    rollback) cmd_rollback ;;
    status) cmd_status ;;
    logs) cmd_logs "$@" ;;
    *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
  esac
}

main "$@"
