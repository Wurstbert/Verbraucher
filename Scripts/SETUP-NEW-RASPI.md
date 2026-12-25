# Verbraucher auf einem neuen Raspberry Pi einrichten

Reihenfolge einhalten. Schritte 1–3 passieren am Pi, 4–6 am Ubuntu-Entwicklungsrechner.
Reine Tipparbeit: ca. 20 Minuten, davon 10 Minuten Warten auf `apt`.

Zielzustand: die App läuft als systemd-Service auf Port **4300** per HTTP,
startet nach einem Reboot automatisch, und ein Deployment ist ein einziger
Skriptaufruf.

---

## 1. SD-Karte flashen

Mit dem **Raspberry Pi Imager**. OS: *Raspberry Pi OS (64-bit)* — nicht die
32-bit-Variante, sonst muss im Deploy-Skript `RID="linux-arm"` gesetzt werden.

Vor dem Schreiben auf das Zahnrad („Einstellungen bearbeiten") klicken und
dort **alles** ausfüllen — das erspart Monitor und Tastatur komplett:

| Feld | Wert |
|---|---|
| Hostname | `raspberrypi` |
| Benutzername | `wursti` |
| Passwort | (setzen, wird für `sudo` gebraucht) |
| WLAN | SSID + Passwort + Land `DE` |
| Zeitzone / Tastatur | `Europe/Berlin` / `de` |
| SSH aktivieren | **ja** — „Public-key only", und den Inhalt von `~/.ssh/id_ed25519.pub` einfügen |

Wenn noch kein Schlüsselpaar existiert, vorher am Ubuntu-Rechner:

```bash
ssh-keygen -t ed25519 -C "$USER@$(hostname)"
```

Karte schreiben, in den Pi stecken, Strom dran, ein bis zwei Minuten warten.

## 2. Erster Login

```bash
ssh wursti@raspberrypi.local
```

> **Kein `raspberrypi.local` auffindbar?** Dann fehlt am Ubuntu-Rechner die
> mDNS-Auflösung: `sudo apt install avahi-daemon libnss-mdns`. Hilft das nicht,
> die IP im Router nachsehen und diese verwenden.

Auf dem Pi einmal alles aktualisieren:

```bash
sudo apt update && sudo apt full-upgrade -y && sudo reboot
```

## 3. Bootstrap-Skript laufen lassen

Erledigt .NET-Runtime, App-Verzeichnis und systemd-Service:

```bash
# vom Entwicklungsrechner aus
scp Scripts/bootstrap-raspi.sh wursti@raspberrypi.local:~
ssh wursti@raspberrypi.local 'chmod +x bootstrap-raspi.sh && ./bootstrap-raspi.sh'
```

Das Skript ist idempotent — bei Abbruch einfach erneut starten.

---

## 4. SSH-Alias am Entwicklungsrechner

In `~/.ssh/config` eintragen (Datei notfalls anlegen, `chmod 600`):

```
Host raspi
    HostName raspberrypi.local
    User wursti
    IdentityFile ~/.ssh/id_ed25519
```

Ab jetzt genügt `ssh raspi`, und das Deploy-Skript braucht keine Zugangsdaten
im Quellcode. Testen:

```bash
ssh raspi 'hostname; ~/.dotnet/dotnet --list-runtimes'
```

## 5. Werkzeuge am Entwicklungsrechner

```bash
sudo apt install openssh-client rsync
```

Das .NET SDK muss natürlich auch da sein (`dotnet --version`).

## 6. Deployen

```bash
chmod +x Scripts/PublishToRaspiLinux.sh
./Scripts/PublishToRaspiLinux.sh
```

Danach im Browser: **http://raspberrypi.local:4300/scancode**

---

## Betrieb

Alles auf dem Pi, alles **ohne** `sudo` (es ist ein User-Service):

```bash
systemctl --user status  verbraucher      # läuft es?
systemctl --user restart verbraucher
systemctl --user stop    verbraucher
journalctl --user -u verbraucher -f       # Live-Log, ersetzt nohup.out
journalctl --user -u verbraucher -n 200   # letzte 200 Zeilen
```

## Wissenswertes / Fallstricke

**Port und HTTPS.** Der Service setzt `ASPNETCORE_URLS=http://0.0.0.0:4300`.
Diese Umgebungsvariable **überschreibt** die `Kestrel:Endpoints`-Konfiguration
aus `appsettings.json` — dadurch verschwindet der HTTPS-Endpunkt auf 4301 samt
Zertifikatswarnung, ohne dass am Projekt etwas geändert werden muss. Soll der
Port sich ändern, ist die Unit-Datei die einzige Stelle:
`~/.config/systemd/user/verbraucher.service`, danach
`systemctl --user daemon-reload && systemctl --user restart verbraucher`.

**`launchSettings.json` ist irrelevant.** Die Datei wird von `dotnet publish`
nicht mitgeliefert und nur von Visual Studio und `dotnet run` gelesen. Die
Ports und URLs darin gelten ausschließlich auf dem Entwicklungsrechner.

**HTTPS-Redirect.** Falls in `Program.cs` `app.UseHttpsRedirection()` oder
`app.UseHsts()` aktiv ist, landet man auf einem toten Port. HSTS merkt sich das
zudem im Browser-Cache. Für den reinen HTTP-Betrieb beide Zeilen entfernen oder
in `if (app.Environment.IsDevelopment())` einpacken.

**Kamera im Browser.** `getUserMedia` verlangt normalerweise einen *secure
context*, also HTTPS. Über WireGuard aus dem eigenen Netz funktioniert der
Zugriff per HTTP; sollte er auf einem neuen Gerät ausbleiben, ist das die
Ursache — dann nginx mit Let's-Encrypt-Zertifikat davorsetzen.

**`enable-linger`.** Ohne diese Einstellung beendet systemd alle Dienste eines
Benutzers, sobald dessen letzte Session endet — die App würde also beim
Abmelden der SSH-Verbindung sterben. Das Bootstrap-Skript setzt sie; sie ist
der Grund, weshalb `nohup` hier nicht mehr nötig ist.

**Kein Platz mehr / alte Dateien.** `rsync --delete` spiegelt exakt, das
Zielverzeichnis enthält also nie Reste alter Builds. Deshalb darf in
`/home/wursti/Public/Verbraucher` auch nichts von Hand abgelegt werden — es
wird beim nächsten Deploy gelöscht. Datenbanken, Logs oder Konfiguration
gehören in ein Verzeichnis daneben.

**Zeilenenden.** Wenn die Skripte über Windows gelaufen sind, meldet bash
`bad interpreter: No such file or directory`. Ursache sind CRLF:
`sed -i 's/\r$//' Scripts/*.sh`. Vorbeugend in `.gitattributes`:
`*.sh text eol=lf`.

## Alternative: System-Service statt User-Service

Nötig nur bei Ports unter 1024 oder wenn der Dienst schon vor dem ersten Login
laufen muss. Dieselbe Unit nach `/etc/systemd/system/verbraucher.service`
legen, `User=wursti` ergänzen, `WantedBy=multi-user.target` setzen — und dann
zusätzlich passwortloses `sudo` für das Deploy-Skript einrichten
(`sudo visudo -f /etc/sudoers.d/verbraucher`):

```
wursti ALL=(root) NOPASSWD: /usr/bin/systemctl start verbraucher, /usr/bin/systemctl stop verbraucher
```

Sonst scheitert das Skript mit „sudo: no tty present", weil eine
nicht-interaktive SSH-Sitzung kein Passwort abfragen kann. Genau diesen Schritt
spart die User-Service-Variante ein.
