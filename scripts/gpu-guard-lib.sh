#!/bin/sh
[ -n "${BASH_VERSION:-}" ] || exec /bin/bash "$0" "$@"
set -euo pipefail


: "${GPU_GUARD_CONF:=/etc/gpu-guard/gpu-guard.conf}"

log() {
  local level="$1"; shift
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  printf '[%s] [%s] %s\n' "$ts" "$level" "$*" >&2
}

die() {
  log "ERROR" "$*"
  exit 1
}

is_int() { [[ "$1" =~ ^[0-9]+$ ]]; }

validate_range() {
  local key="$1" val="$2" min="$3" max="$4"
  is_int "$val" || die "$key must be an integer, got: $val"
  (( val >= min && val <= max )) || die "$key out of range [$min,$max]: $val"
}

validate_hhmm() {
  local value="$1"
  [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "Invalid HH:MM format: $value"
}

load_config() {
  local conf="${1:-$GPU_GUARD_CONF}"
  [[ -f "$conf" ]] || die "Config file not found: $conf"
  # shellcheck disable=SC1090
  source "$conf"

  CHECK_INTERVAL_SEC="${CHECK_INTERVAL_SEC:-60}"
  WINDOW_SIZE="${WINDOW_SIZE:-30}"
  SM_THRESHOLD="${SM_THRESHOLD:-90}"
  TENSOR_THRESHOLD="${TENSOR_THRESHOLD:-5}"
  KILL_ENABLED="${KILL_ENABLED:-1}"
  ALERT_WEBHOOK_URL="${ALERT_WEBHOOK_URL:-}"
  REPORT_ENABLED="${REPORT_ENABLED:-1}"
  REPORT_TIME="${REPORT_TIME:-09:00}"
  REPORT_WEBHOOK_URL="${REPORT_WEBHOOK_URL:-}"
  INCIDENT_DIR="${INCIDENT_DIR:-/var/log/gpu-guard/incidents}"
  STATE_DIR="${STATE_DIR:-/var/lib/gpu-guard}"
  LOG_FILE="${LOG_FILE:-/var/log/gpu-guard/gpu-guard.log}"

  UTIL_GUARD_ENABLED="${UTIL_GUARD_ENABLED:-1}"
  UTIL_GUARD_SCOPE="${UTIL_GUARD_SCOPE:-daily}"
  UTIL_GUARD_TARGET_SM="${UTIL_GUARD_TARGET_SM:-40}"
  UTIL_GUARD_MIN_SM="${UTIL_GUARD_MIN_SM:-30}"
  UTIL_GUARD_MAX_SM="${UTIL_GUARD_MAX_SM:-95}"
  UTIL_GUARD_WINDOW_MIN="${UTIL_GUARD_WINDOW_MIN:-1440}"
  UTIL_GUARD_ALERT_COOLDOWN_MIN="${UTIL_GUARD_ALERT_COOLDOWN_MIN:-180}"
  UTIL_GUARD_WEBHOOK_URL="${UTIL_GUARD_WEBHOOK_URL:-}"

  validate_range CHECK_INTERVAL_SEC "$CHECK_INTERVAL_SEC" 5 3600
  validate_range WINDOW_SIZE "$WINDOW_SIZE" 2 10000
  validate_range SM_THRESHOLD "$SM_THRESHOLD" 0 100
  validate_range TENSOR_THRESHOLD "$TENSOR_THRESHOLD" 0 100
  validate_range KILL_ENABLED "$KILL_ENABLED" 0 1
  validate_range REPORT_ENABLED "$REPORT_ENABLED" 0 1
  validate_hhmm "$REPORT_TIME"

  validate_range UTIL_GUARD_ENABLED "$UTIL_GUARD_ENABLED" 0 1
  [[ "$UTIL_GUARD_SCOPE" == "daily" || "$UTIL_GUARD_SCOPE" == "rolling" ]] || die "UTIL_GUARD_SCOPE must be daily|rolling"
  validate_range UTIL_GUARD_TARGET_SM "$UTIL_GUARD_TARGET_SM" 0 100
  validate_range UTIL_GUARD_MIN_SM "$UTIL_GUARD_MIN_SM" 0 100
  validate_range UTIL_GUARD_MAX_SM "$UTIL_GUARD_MAX_SM" 0 100
  (( UTIL_GUARD_MIN_SM <= UTIL_GUARD_MAX_SM )) || die "UTIL_GUARD_MIN_SM cannot exceed UTIL_GUARD_MAX_SM"
  validate_range UTIL_GUARD_WINDOW_MIN "$UTIL_GUARD_WINDOW_MIN" 5 10080
  validate_range UTIL_GUARD_ALERT_COOLDOWN_MIN "$UTIL_GUARD_ALERT_COOLDOWN_MIN" 1 10080

  mkdir -p "$INCIDENT_DIR" "$STATE_DIR" "$(dirname "$LOG_FILE")"
}

sample_gpu_csv() {
  if [[ -n "${GPU_GUARD_MOCK_CSV:-}" ]]; then
    cat "$GPU_GUARD_MOCK_CSV"
    return 0
  fi
  nvidia-smi --query-compute-apps=pid,process_name,used_gpu_memory --format=csv,noheader,nounits >/dev/null 2>&1 || true
  nvidia-smi --query-gpu=index,utilization.gpu,utilization.memory --format=csv,noheader,nounits
}

send_webhook() {
  local webhook="$1" payload="$2"
  [[ -n "$webhook" ]] || { log "WARN" "Webhook URL empty, skipping"; return 0; }
  curl -fsS -X POST -H 'Content-type: application/json' --data "$payload" "$webhook" >/dev/null || log "WARN" "Webhook send failed"
}

record_incident() {
  local kind="$1" message="$2"
  local out
  out="$INCIDENT_DIR/${kind}-$(date '+%Y%m%d-%H%M%S').log"
  {
    printf 'time=%s\n' "$(date --iso-8601=seconds)"
    printf 'kind=%s\n' "$kind"
    printf 'message=%s\n' "$message"
  } > "$out"
  log "INFO" "Incident recorded: $out"
}

protect_process() {
  local pname="$1"
  [[ "$pname" =~ (python|python3|pytorch|torch|gdal|rasterio) ]]
}

get_pids_to_kill() {
  if [[ -n "${GPU_GUARD_MOCK_APPS:-}" ]]; then
    cat "$GPU_GUARD_MOCK_APPS"
    return 0
  fi
  nvidia-smi --query-compute-apps=pid,process_name,used_gpu_memory --format=csv,noheader,nounits || true
}

json_escape() {
  local s="$1"
  s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\n'/\\n}
  printf '%s' "$s"
}

