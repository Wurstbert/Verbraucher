#!/usr/bin/env bash
#
# Läuft AUF DEM RASPBERRY PI, einmalig, als Benutzer wursti (nicht als root).
#
#   scp Scripts/bootstrap-raspi.sh wursti@raspberrypi.local:~
#   ssh wursti@raspberrypi.local './bootstrap-raspi.sh'
#
# Installiert die ASP.NET-Core-Runtime, legt das App-Verzeichnis an und
# richtet einen systemd-User-Service ein. Ist idempotent, kann also
# gefahrlos mehrfach laufen.

set -euo pipefail

# ---------------------------------------------------------------- config ----
APP_NAME="Verbraucher"
APP_DIR="${HOME}/Public/${APP_NAME}"
DATA_DIR="${HOME}/Public/RawInvoices"   # heruntergeladene PDFs/HTML; NICHT im APP_DIR,
                                        # sonst löscht rsync --delete sie beim Deploy
SERVICE_NAME="verbraucher"
DOTNET_CHANNEL="9.0"
HTTP_PORT="4300"
# ----------------------------------------------------------------------------

if [[ $EUID -eq 0 ]]; then
    echo "Bitte NICHT als root/sudo starten - der Service soll dem Benutzer gehören." >&2
    exit 1
fi

echo "==> [1/5] Systempakete"
sudo apt-get update -qq
sudo apt-get install -y curl rsync avahi-daemon

echo "==> [2/5] .NET Runtime (ASP.NET Core ${DOTNET_CHANNEL})"
if [[ -x "${HOME}/.dotnet/dotnet" ]] \
   && "${HOME}/.dotnet/dotnet" --list-runtimes | grep -q "Microsoft.AspNetCore.App ${DOTNET_CHANNEL}"; then
    echo "    schon vorhanden, übersprungen"
else
    curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
    bash /tmp/dotnet-install.sh \
        --channel "$DOTNET_CHANNEL" \
        --runtime aspnetcore \
        --install-dir "${HOME}/.dotnet"
    rm -f /tmp/dotnet-install.sh
fi

# dotnet auch in interaktiven Shells auffindbar machen
if ! grep -q 'DOTNET_ROOT' "${HOME}/.bashrc" 2>/dev/null; then
    cat >> "${HOME}/.bashrc" <<'EOF'

export DOTNET_ROOT="$HOME/.dotnet"
export PATH="$PATH:$HOME/.dotnet"
EOF
    echo "    PATH in ~/.bashrc ergänzt"
fi

echo "==> [3/5] Verzeichnisse"
mkdir -p "$APP_DIR"
mkdir -p "$DATA_DIR"

echo "==> [4/5] systemd-User-Service ${SERVICE_NAME}"
mkdir -p "${HOME}/.config/systemd/user"
cat > "${HOME}/.config/systemd/user/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=${APP_NAME}
After=network-online.target

[Service]
WorkingDirectory=${APP_DIR}
ExecStart=${HOME}/.dotnet/dotnet ${APP_DIR}/${APP_NAME}.dll
Restart=always
RestartSec=5
Environment=ASPNETCORE_ENVIRONMENT=Production
Environment=ASPNETCORE_URLS=http://0.0.0.0:${HTTP_PORT}
Environment=DOTNET_PRINT_TELEMETRY_MESSAGE=false

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable "${SERVICE_NAME}.service"

# Service soll auch ohne angemeldete Session und nach Reboot laufen
sudo loginctl enable-linger "$USER"

echo "==> [5/5] Fertig"
cat <<EOF

Der Service ist eingerichtet, aber noch nicht gestartet - im Verzeichnis
liegt ja noch keine App. Jetzt auf dem Entwicklungsrechner deployen:

    ./Scripts/PublishToRaspiLinux.sh

Danach erreichbar unter:  http://\$(hostname).local:${HTTP_PORT}/scancode

Nützliche Kommandos auf dem Pi:
    systemctl --user status ${SERVICE_NAME}
    systemctl --user restart ${SERVICE_NAME}
    journalctl --user -u ${SERVICE_NAME} -f
EOF
