# Meetings: Audio-Sicherung und TypeWhisper

## Rohaudio wird immer gesichert

Jede Meeting-Aufnahme schreibt Mikrofon und Mac-Audio getrennt nach
`~/Documents/Keramik Notizen/<Datum> <Tag>/audio/` (`microphone-<id>.m4a`, `system-<id>.m4a`,
ein Clip pro `meetingChunkSeconds`, Standard 30 s). Das passiert vor und unabhängig von der
Transkription, egal welche Engine gewählt ist.

- **Absturzsicher:** die Dateien sind fragmentiertes MPEG-4 (`movieFragmentInterval` 2 s).
  Stürzt Keramik mitten im Clip ab, bleibt alles bis zum letzten Fragment abspielbar.
  (Test: `MeetingBackupTests.testUnfinishedChunkIsStillPlayableAfterACrash`.)
- **Wiederherstellung:** Beim Öffnen des Archivs sucht Keramik in jedem Meeting-Ordner nach
  Audio-Dateien, die nicht in `mac-call.json` stehen (z. B. nach einem Absturz), und hängt sie
  als „noch nicht transkribiert“ an. Mit „Neu transkribieren“ werden sie nachgeholt.
- **In der Oberfläche:** Eine Leiste unter der Statuszeile meldet „Audio wird laufend gesichert“
  bzw. „Audio gesichert: N Abschnitte“; „Audio-Ordner“ öffnet ihn im Finder.
  Jede Transkript-Zeile hat einen Play-Knopf für den zugehörigen Clip.

Stürzt Keramik während einer Aufnahme ab, schließt die App den laufenden Meeting-Timer beim nächsten
Start am Ende des letzten gesicherten Audio-Abschnitts. So entsteht keine falsche Laufzeit von
etwa 24 h.

## TypeWhisper als Engine

Einstellungen → Dienste → Transkription → **TypeWhisper (lokal, 0 €)**.

- Keramik ruft die CLI auf: `typewhisper transcribe <clip.m4a> --language de --json`
  (gesucht in `/usr/local/bin`, `/opt/homebrew/bin` und im App-Bundle).
- Läuft die TypeWhisper-App nicht, startet Keramik sie einmal und versucht es erneut.
- Klappt es trotzdem nicht (nicht installiert, nicht gestartet, Fehler, Timeout), zeigt das
  Meeting-Fenster den Grund in der Statusleiste. Mit „Bei Fehler auf Apple Speech zurückfallen“
  (Standard: an) übernimmt Apple Speech den Clip, sonst bleibt er zum Neu-Transkribieren liegen.
  Das Audio ist in beiden Fällen gesichert.

Prüfen von Hand:

```bash
typewhisper status --json
typewhisper transcribe ~/Documents/Keramik\ Notes/<Meeting>/audio/microphone-<id>.m4a --language de --json
```

Für KI-Clients liest der MCP-Server die Transkripte: siehe [mcp-meetings.md](mcp-meetings.md).
