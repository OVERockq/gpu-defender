#!/bin/sh
set -eu

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CONF_DIR="/etc/gpu-guard"
BIN_DIR="/usr/local/bin"
SYSTEMD_DIR="/etc/systemd/system"
STATE_DIR="/var/lib/gpu-guard"
LOG_DIR="/var/log/gpu-guard"

install -d -m 0755 "$CONF_DIR" "$BIN_DIR" "$SYSTEMD_DIR" "$STATE_DIR" "$LOG_DIR" "$LOG_DIR/incidents"
install -m 0755 "$ROOT_DIR/scripts/gpu-guard.sh" "$BIN_DIR/gpu-guard.sh"
install -m 0755 "$ROOT_DIR/scripts/gpu-guard-report.sh" "$BIN_DIR/gpu-guard-report.sh"
install -m 0755 "$ROOT_DIR/scripts/gpu-guard-lib.sh" "$BIN_DIR/gpu-guard-lib.sh"

if [ ! -f "$CONF_DIR/gpu-guard.conf" ]; then
  install -m 0644 "$ROOT_DIR/configs/gpu-guard.conf.example" "$CONF_DIR/gpu-guard.conf"
fi

install -m 0644 "$ROOT_DIR/systemd/gpu-guard.service" "$SYSTEMD_DIR/gpu-guard.service"
install -m 0644 "$ROOT_DIR/systemd/gpu-guard-report.service" "$SYSTEMD_DIR/gpu-guard-report.service"

# Generate timer safely from REPORT_TIME.
# shellcheck disable=SC1091
. "$CONF_DIR/gpu-guard.conf"
REPORT_TIME="${REPORT_TIME:-09:00}"
if ! printf '%s' "$REPORT_TIME" | grep -Eq '^([01][0-9]|2[0-3]):[0-5][0-9]$'; then
  echo "Invalid REPORT_TIME in $CONF_DIR/gpu-guard.conf: $REPORT_TIME" >&2
  exit 1
fi

cat > "$SYSTEMD_DIR/gpu-guard-report.timer" <<TIMER
[Unit]
Description=Run GPU Guard report daily

[Timer]
OnCalendar=*-*-* ${REPORT_TIME}:00
Persistent=true
Unit=gpu-guard-report.service

[Install]
WantedBy=timers.target
TIMER

systemctl daemon-reload
systemctl enable --now gpu-guard.service
systemctl enable --now gpu-guard-report.timer

# One-time initial report after install.
"$BIN_DIR/gpu-guard-report.sh" || true

echo "Install complete"

