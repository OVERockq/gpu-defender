#!/bin/sh
[ -n "${BASH_VERSION:-}" ] || exec /bin/bash "$0" "$@"
set -euo pipefail


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/gpu-guard-lib.sh"

append_sample() {
  local sm_avg="$1" tensor_avg="$2"
  local sample_file="$STATE_DIR/samples.csv"
  printf '%s,%s,%s\n' "$(date +%s)" "$sm_avg" "$tensor_avg" >> "$sample_file"
  tail -n "$WINDOW_SIZE" "$sample_file" > "$sample_file.tmp" && mv "$sample_file.tmp" "$sample_file"
}

calc_window_avg() {
  local sample_file="$STATE_DIR/samples.csv"
  [[ -f "$sample_file" ]] || { echo "0,0,0"; return; }
  awk -F',' 'BEGIN{c=0;s=0;t=0} {c++; s+=$2; t+=$3} END{if(c==0) print "0,0,0"; else printf("%d,%.2f,%.2f\n", c, s/c, t/c)}' "$sample_file"
}

sample_current_util() {
  local csv sm_avg tensor_avg
  csv="$(sample_gpu_csv)"
  sm_avg="$(awk -F',' '{gsub(/ /,""); s+=$2; c++} END{if(c==0) print 0; else printf("%.2f", s/c)}' <<< "$csv")"
  tensor_avg="${GPU_GUARD_MOCK_TENSOR_AVG:-$(awk -F',' '{gsub(/ /,""); s+=$3; c++} END{if(c==0) print 0; else printf("%.2f", s/c)}' <<< "$csv")}"
  echo "$sm_avg,$tensor_avg"
}

take_action_if_needed() {
  local sm_avg="$1" tensor_avg="$2"
  awk -v sm="$sm_avg" -v t="$tensor_avg" -v sm_th="$SM_THRESHOLD" -v t_th="$TENSOR_THRESHOLD" 'BEGIN{if(sm>=sm_th && t<t_th) exit 0; exit 1}'
  local msg="Suspicious GPU usage detected: avg_sm=${sm_avg}% avg_tensor=${tensor_avg}% (thresholds sm>=${SM_THRESHOLD}, tensor<${TENSOR_THRESHOLD})"
  log "WARN" "$msg"
  record_incident "misuse" "$msg"
  send_webhook "$ALERT_WEBHOOK_URL" "{\"text\":\"$(json_escape "$msg")\"}"

  [[ "$KILL_ENABLED" == "1" ]] || { log "INFO" "KILL_ENABLED=0, skipping kill"; return; }

  while IFS=',' read -r pid pname _; do
    pid="${pid// /}"; pname="${pname// /}"
    [[ -n "$pid" ]] || continue
    [[ "$pid" =~ ^[0-9]+$ ]] || continue
    if protect_process "$pname"; then
      log "INFO" "Protected process, skip kill: pid=$pid name=$pname"
      continue
    fi
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" || true
      log "WARN" "Killed process pid=$pid name=$pname"
    fi
  done < <(get_pids_to_kill)
}

run_once() {
  load_config
  local sample sm tensor
  sample="$(sample_current_util)"
  sm="${sample%,*}"; tensor="${sample#*,}"
  append_sample "$sm" "$tensor"
  IFS=',' read -r count avg_sm avg_tensor < <(calc_window_avg) || true
  log "INFO" "window_count=$count avg_sm=$avg_sm avg_tensor=$avg_tensor"
  take_action_if_needed "$avg_sm" "$avg_tensor" || true
}

main() {
  if [[ "${1:-}" == "--once" ]]; then
    run_once
    return
  fi

  load_config
  while true; do
    run_once || log "ERROR" "run_once failed"
    sleep "$CHECK_INTERVAL_SEC"
  done
}

main "$@"

