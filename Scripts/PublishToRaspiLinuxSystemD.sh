#!/usr/bin/env bash
#
# Deployt Verbraucher auf den Raspberry Pi.
# Liegt in ./Scripts/, die .csproj liegt eine Ebene darüber.
#
# Einmalige Einrichtung: siehe SETUP-NEW-RASPI.md

set -euo pipefail

# ---------------------------------------------------------------- config ----
SSH_TARGET="raspi"                # Alias aus ~/.ssh/config
PROJECT="Verbraucher.csproj"
BUILD_CONFIG="Debug"
RID="linux-arm64"                 # linux-arm für 32-bit Raspberry Pi OS
REMOTE_DIR="/home/wursti/Public/Verbraucher"
SERVICE="verbraucher.service"     # "" = systemd überspringen
# ----------------------------------------------------------------------------

PUBLISH_DIR="bin/${BUILD_CONFIG}/${RID}/publish"

# ins Repo-Wurzelverzeichnis wechseln (eine Ebene über diesem Skript)
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Eine SSH-Verbindung für alle Kommandos wiederverwenden
CTRL="/tmp/ssh-deploy-$$"
SSH_OPTS=(-o "ControlMaster=auto" -o "ControlPath=${CTRL}" -o "ControlPersist=60")
trap 'ssh "${SSH_OPTS[@]}" -O exit "$SSH_TARGET" 2>/dev/null || true' EXIT

run_remote() { ssh "${SSH_OPTS[@]}" "$SSH_TARGET" "$@"; }

# systemctl --user braucht über non-interactive SSH ein gesetztes XDG_RUNTIME_DIR
sysctl_user() {
    run_remote "export XDG_RUNTIME_DIR=/run/user/\$(id -u); systemctl --user $*"
}

echo "==> Publishing ${PROJECT} (${BUILD_CONFIG} / ${RID})"
dotnet publish "$PROJECT" \
    --configuration "$BUILD_CONFIG" \
    --runtime "$RID" \
    --self-contained false \
    --output "$PUBLISH_DIR"

echo "==> Verbindung zu ${SSH_TARGET} prüfen"
run_remote "true"

if [[ -n "$SERVICE" ]]; then
    echo "==> Stoppe ${SERVICE}"
    sysctl_user "stop '$SERVICE'" || echo "    (lief nicht)"
fi

echo "==> Synchronisiere nach ${REMOTE_DIR}"
run_remote "mkdir -p '$REMOTE_DIR'"
rsync -a --delete --info=progress2 \
    -e "ssh ${SSH_OPTS[*]}" \
    "${PUBLISH_DIR}/" "${SSH_TARGET}:${REMOTE_DIR}/"

if [[ -n "$SERVICE" ]]; then
    echo "==> Starte ${SERVICE}"
    sysctl_user "start '$SERVICE'"
    sleep 2
    sysctl_user "--no-pager --lines=15 status '$SERVICE'" || true
fi

echo "==> Fertig."
