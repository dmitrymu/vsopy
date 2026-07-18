#!/usr/bin/env bash

# Installs s3-sync systemd user units and config.
# Does not require root. Uses ~/.config/s3-sync/ and ~/.config/systemd/user/.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "$*" >&2; exit 2; }

[[ "$EUID" -ne 0 ]] || die "Refusing to run as root."

CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/vso-s3-sync"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

if [[ "${1:-}" == "--uninstall" ]]; then
    systemctl --user stop vso-s3-sync.timer 2>/dev/null || true
    systemctl --user disable vso-s3-sync.timer 2>/dev/null || true
    rm -f "$UNIT_DIR/vso-s3-sync.service" "$UNIT_DIR/vso-s3-sync.timer"
    systemctl --user daemon-reload
    echo "Uninstalled."
    exit 0
fi

mkdir -p "$CONF_DIR" "$UNIT_DIR"

# Copy script
cp "$SCRIPT_DIR/vso-s3-sync.sh" "$CONF_DIR/vso-s3-sync.sh"
chmod +x "$CONF_DIR/vso-s3-sync.sh"

# Copy config template only if config does not exist yet
if [[ ! -f "$CONF_DIR/vso-s3-sync.conf" ]]; then
    cp "$SCRIPT_DIR/vso-s3-sync.conf" "$CONF_DIR/vso-s3-sync.conf"
    echo "Config template installed at $CONF_DIR/vso-s3-sync.conf"
    echo "Edit it before starting the timer, then run this script again."
    exit 0
fi

# Copy static unit files
cp "$SCRIPT_DIR/vso-s3-sync.service" "$UNIT_DIR/vso-s3-sync.service"
cp "$SCRIPT_DIR/vso-s3-sync.timer"   "$UNIT_DIR/vso-s3-sync.timer"

systemctl --user daemon-reload
systemctl --user enable --now vso-s3-sync.timer

echo "Installed. Timer status:"
systemctl --user status vso-s3-sync.timer --no-pager
echo ""
echo "Logs: journalctl --user -u vso-s3-sync.service"
