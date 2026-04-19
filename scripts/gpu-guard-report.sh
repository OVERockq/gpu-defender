#!/bin/sh
[ -n "${BASH_VERSION:-}" ] || exec /bin/bash "$0" "$@"
set -euo pipefail


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/gpu-guard-lib.sh"

mean_from_file() {
  local input_file="$1"
  [[ -s "$input_file" ]] || { echo "0"; return; }
  awk -F',' '{s+=$2; c++} END{if(c==0) print 0; else printf("%.2f", s/c)}' "$input_file"
}

extract_scope_samples() {
  local sample_file="$STATE_DIR/samples.csv"
  local out_file="$STATE_DIR/report-scope.csv"
  : > "$out_file"
  [[ -f "$sample_file" ]] || return 0

  if [[ "$UTIL_GUARD_SCOPE" == "daily" ]]; then
    local day_start
    day_start="$(date -d 'today 00:00:00' +%s)"
    awk -F',' -v since="$day_start" '$1 >= since {print}' "$sample_file" > "$out_file"
  else
    local since
    since="$(( $(date +%s) - (UTIL_GUARD_WINDOW_MIN * 60) ))"
    awk -F',' -v since="$since" '$1 >= since {print}' "$sample_file" > "$out_file"
  fi
}

resolve_util_webhook() {
  if [[ -n "$UTIL_GUARD_WEBHOOK_URL" ]]; then
    echo "$UTIL_GUARD_WEBHOOK_URL"
  elif [[ -n "$ALERT_WEBHOOK_URL" ]]; then
    echo "$ALERT_WEBHOOK_URL"
  else
    echo "$REPORT_WEBHOOK_URL"
  fi
}

util_guard_cooldown_ok() {
  local key="$1"
  local state_file="$STATE_DIR/util-guard-last-alert-${key}.txt"
  local now last allowed_gap
  now="$(date +%s)"
  allowed_gap="$(( UTIL_GUARD_ALERT_COOLDOWN_MIN * 60 ))"
  if [[ -f "$state_file" ]]; then
    last="$(cat "$state_file")"
    if [[ "$last" =~ ^[0-9]+$ ]] && (( now - last < allowed_gap )); then
      return 1
    fi
  fi
  printf '%s' "$now" > "$state_file"
  return 0
}

run_utilization_guard() {
  [[ "$UTIL_GUARD_ENABLED" == "1" ]] || { log "INFO" "util guard disabled"; return 0; }
  extract_scope_samples
  local scoped="$STATE_DIR/report-scope.csv"
  local avg_sm
  avg_sm="$(mean_from_file "$scoped")"

  local alert_type=""
  if awk -v v="$avg_sm" -v min="$UTIL_GUARD_MIN_SM" 'BEGIN{exit !(v<min)}'; then
    alert_type="low"
  elif awk -v v="$avg_sm" -v max="$UTIL_GUARD_MAX_SM" 'BEGIN{exit !(v>max)}'; then
    alert_type="high"
  fi

  [[ -n "$alert_type" ]] || {
    log "INFO" "util guard ok: avg_sm=$avg_sm target=$UTIL_GUARD_TARGET_SM range=${UTIL_GUARD_MIN_SM}-${UTIL_GUARD_MAX_SM}"
    return 0
  }

  if ! util_guard_cooldown_ok "$alert_type"; then
    log "INFO" "util guard cooldown active for type=$alert_type"
    return 0
  fi

  local msg webhook
  msg="Policy warning(utilization guard): scope=$UTIL_GUARD_SCOPE avg_sm=${avg_sm}% target=${UTIL_GUARD_TARGET_SM}% allowed=${UTIL_GUARD_MIN_SM}-${UTIL_GUARD_MAX_SM}% type=$alert_type"
  webhook="$(resolve_util_webhook)"

  log "WARN" "$msg"
  record_incident "utilization-guard" "$msg"
  send_webhook "$webhook" "{\"text\":\"$(json_escape "$msg")\"}"
}

send_daily_report() {
  local sample_file="$STATE_DIR/samples.csv"
  local avg_sm avg_tensor samples
  if [[ -f "$sample_file" ]]; then
    samples="$(wc -l < "$sample_file" | awk '{print $1}')"
    avg_sm="$(awk -F',' '{s+=$2; c++} END{if(c==0) print 0; else printf("%.2f", s/c)}' "$sample_file")"
    avg_tensor="$(awk -F',' '{s+=$3; c++} END{if(c==0) print 0; else printf("%.2f", s/c)}' "$sample_file")"
  else
    samples=0; avg_sm=0; avg_tensor=0
  fi

  local msg
  msg="GPU Guard Daily Report: samples=$samples avg_sm=${avg_sm}% avg_tensor=${avg_tensor}%"
  log "INFO" "$msg"
  send_webhook "$REPORT_WEBHOOK_URL" "{\"text\":\"$(json_escape "$msg")\"}"
}

main() {
  load_config
  run_utilization_guard
  [[ "$REPORT_ENABLED" == "1" ]] && send_daily_report || log "INFO" "REPORT_ENABLED=0, skip daily report"
}

main "$@"

