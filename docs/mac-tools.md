# Mac-Tools: Mikrofon und Teams stummschalten

Einstellungen ▸ **Mac-Tools**, Menüleiste und zwei globale Kurzbefehle:

| Aktion | Standard-Kurzbefehl | Wie |
| --- | --- | --- |
| Mikrofon stummschalten | ⌃⌥⇧M | CoreAudio `kAudioDevicePropertyMute` am gewählten Eingabegerät (Elemente 0 und 1, sonst Eingangslautstärke 0 und zurück). Gilt für alle Apps, braucht keine Freigabe. |
| Teams stummschalten | ⌃⌥⇧T | Bedienungshilfen: Mikrofon-Knopf im Anruf drücken (AXPress). Sonst ⌘⇧M direkt an den Teams-Prozess, notfalls Teams kurz aktivieren und die vorige App zurückholen. |

- Gerät: „Systemstandard“ oder ein fester Name (z. B. „Wireless microphone“ wie im alten Daemon).
- Status: das Mikrofon meldet sich über CoreAudio-Listener (kein Polling). Den Teams-Status liest Keramik
  nur bei Bedarf (nach dem Umschalten, beim Öffnen des Menüs, in den Einstellungen), weil das ein
  Durchlauf durch den Bedienungshilfen-Baum ist.
- Rückmeldung: kurze Zeile in der Notch und ein Ton (abschaltbar).
- Code: `Mac/Sources/GooglyMac/MacTools.swift` (CoreAudio + AX, getestet in `MacToolsTests`),
  `MacToolsController.swift` (Kurzbefehle, Menü, Einstellungen).

## Was ersetzt wurde und was nicht

Der alte Aufbau ist `com.nbross.mic-control` (Node `~/.hammerspoon/mic_control/server.mjs` auf Port 19420)
plus Hammerspoon (`~/.hammerspoon/init.lua`, `teams_ax.lua` auf 19421) und das Stream-Deck-Plugin
`com.nbross.onair.sdPlugin`.

| Teil des alten Aufbaus | Keramik ersetzt es? |
| --- | --- |
| CoreAudio-Mute über `mic-ctl` | ja, `MicMute` |
| Teams-Mute über Hammerspoon-AX (`teams_ax.lua`) | ja, `TeamsMute` mit denselben Erkennungsmerkmalen und drei Stufen |
| Bedienung per Kurzbefehl / Menü | ja (Hammerspoon hatte dafür keine globalen Kurzbefehle) |
| Stream-Deck-Knöpfe (HTTP + SSE auf 19420) | **nein** |
| Wave-Link-Kanal-Mute (`ws://127.0.0.1:1884`) | **nein** |
| Teams-Desktop-WebSocket-API (8124) und Browser-Erweiterung | **nein** |
| Home-Assistant-„On Air“-Lichter, Sensoren | **nein** |
| TypeWhisper-Proxy, Mediensteuerung, Sounds | nein (TypeWhisper nutzt Keramik direkt für Meetings) |

**Deshalb bleibt `com.nbross.mic-control` an.** Keramik ist kein 1:1-Ersatz; Stream Deck, Wave Link und
Home Assistant hängen am Daemon. Beide greifen auf dasselbe CoreAudio-Gerät zu und vertragen sich:
schaltet Keramik stumm, sieht der Daemon den neuen Zustand beim nächsten Lesen. Wave Link spiegelt Keramik
nicht mit.

Abschalten erst, wenn Nico Stream Deck, Wave Link und HA nicht mehr braucht oder Keramik diese Teile
übernommen hat. Dann, umkehrbar:

```bash
launchctl bootout gui/$(id -u)/com.nbross.mic-control
# zurück:
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.nbross.mic-control.plist
```

## Aufgeräumt am 2026-12-09

Umkehrbar verschoben nach `~/Library/Application Support/Keramik/retired-helpers/2026-12-09/`
(Rückweg: `ROLLBACK.sh` im selben Ordner).

| Was | Zustand vorher | Gemacht |
| --- | --- | --- |
| `~/Applications/1Password Hinweise.app` (`cloud.nbross.OnePasswordWatcher`) | lief dauerhaft (gestartet vom Agent unten) | beendet, App verschoben |
| `cloud.nbross.onepassword-window-watcher.plist` | geladen, startete die App | `launchctl bootout`, Plist verschoben |
| `cloud.nbross.mobile-access-approvals.plist` | Startfehler 78 (EX_CONFIG): der Python-Link im venv ist kaputt | `bootout`, Plist verschoben |
| `cloud.nbross.mobile-access-relay.plist` | ebenso Startfehler 78 | `bootout`, Plist verschoben |
| Repo `~/Programming/mobile-access-approvals` | — | **bleibt als Archiv liegen** |

### Tote Verweise in `~/AGENTS.md`

Zeilen 67–80 (Block `mobile-access-agent-notifications`) weisen Agenten an, 1Password-CLI- und
SSH-Aufrufe über `/Users/nbross/.local/bin/agent-access …` zu starten. Der Einstieg ruft
`~/Programming/mobile-access-approvals/.venv/bin/python …/scripts/agent_access.py` auf. Dieses venv ist
kaputt (gleiche Ursache wie Fehler 78), und die Relay-/Approval-Dienste laufen nicht mehr. Verweise:

- Zeile 72: `agent-access op …` und `agent-access ssh …`
- Zeile 73: `agent-access --notice-only mcp`
- Zeile 74: `agent-access --notice-only browser`
- Zeile 79: Doku-Link in das Archiv-Repo

Nicht automatisch geändert, weil `~/AGENTS.md` das Verhalten aller Agenten steuert. Empfehlung: den Block
entfernen (oder das venv neu bauen, falls die Handy-Hinweise wieder gewünscht sind). Ebenso kann
`~/.local/bin/agent-access` dann weg.

### Nebenbefund

`cloud.nbross.speech-lab-db-tunnel` startet in einer Schleife neu (über 2000 Läufe). Nicht angefasst,
gehört nicht zu Keramik.
