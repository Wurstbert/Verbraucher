#!/usr/bin/env bash
#
# Deploy Verbraucher to the Raspberry Pi.
# Ersetzt das alte PowerShell-Skript (plink/pscp aus PuTTY).
#
# Voraussetzungen auf dem Ubuntu-Rechner:
#   sudo apt install openssh-client rsync
#   # Einmalig, dann kein Passwort mehr:
#   ssh-keygen -t ed25519 -C "$USER@$(hostname)" # Alles leer lassen bei den Fragen und Eingabe drücken, außer einmalig Raspi-Passwort
#   ssh-copy-id wursti@raspberrypi.local   
#   # Test mit:
#   ssh 'wursti@raspberrypi.local'
#   Nach Skriptaufruf (geschieht auch automatisch bei F5):
#   ssh 'wursti@raspberrypi.local'
#   cd ~/Public/Verbraucher
#   pkill -f Verbraucher.dll
#   nohup dotnet Verbraucher.dll &
#
# Docs:
#   https://learn.microsoft.com/en-us/aspnet/core/host-and-deploy/linux-nginx

set -euo pipefail

# ---------------------------------------------------------------- config ----
PROJECT="Verbraucher.csproj"
BUILD_CONFIG="Debug"
RID="linux-arm64"                 # linux-arm für 32-bit Raspberry Pi OS
PUBLISH_DIR="bin/${BUILD_CONFIG}/${RID}/publish"

REMOTE_DIR="/home/wursti/Public/Verbraucher"
SERVICE=""     # leer lassen ("") um systemd zu überspringen

# ----------------------------------------------------------------------------

cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SSH_TARGET="wursti@raspberrypi.local"

# Eine SSH-Verbindung für alle Kommandos wiederverwenden (schneller, nur 1x auth)
CTRL="/tmp/ssh-deploy-$$"
SSH_OPTS=(-o "ControlMaster=auto" -o "ControlPath=${CTRL}" -o "ControlPersist=60")
cleanup() { ssh "${SSH_OPTS[@]}" -O exit "$SSH_TARGET" 2>/dev/null || true; }
trap cleanup EXIT

run_remote() { ssh "${SSH_OPTS[@]}" "$SSH_TARGET" "$@"; }

echo "==> Publishing $PROJECT ($BUILD_CONFIG / $RID)"
dotnet publish "$PROJECT" \
    --configuration "$BUILD_CONFIG" \
    --runtime "$RID" \
    --self-contained false \
    --output "$PUBLISH_DIR"

echo "==> Checking connection to $SSH_TARGET"
run_remote "true"

if [[ -n "$SERVICE" ]]; then
    echo "==> Stopping $SERVICE"
    run_remote "sudo systemctl stop '$SERVICE'" || echo "    (Service lief nicht)"
fi

echo "==> Syncing to ${REMOTE_DIR}"
run_remote "mkdir -p '$REMOTE_DIR'"
rsync -a --delete --info=progress2 \
    -e "ssh ${SSH_OPTS[*]}" \
    "${PUBLISH_DIR}/" "${SSH_TARGET}:${REMOTE_DIR}/"

if [[ -n "$SERVICE" ]]; then
    echo "==> Starting $SERVICE"
    run_remote "sudo systemctl start '$SERVICE'"
    sleep 2
    run_remote "systemctl --no-pager --lines=10 status '$SERVICE'" || true
fi

echo "==> Done."