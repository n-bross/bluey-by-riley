# Keramik Meetings MCP Server

Ein schlanker, ausschließlich lesender (**read-only**) MCP-Server über `stdio` (`mcp/bluey_meetings_mcp.py`), der Keramiks laufendes Meeting-Transkript und alle gespeicherten Meetings für KI-Clients wie Claude Code, Hermes oder T3 Code bereitstellt.

Er benötigt **keine externen Python-Pakete** (nur Python 3.9+ Standardbibliothek).

## Funktionsweise

Der Server spricht JSON-RPC 2.0 (zeilengetrenntes JSON über `stdin`/`stdout`, Protokollversionen `2025-06-18`, `2025-03-26` und `2024-11-05`) und nutzt zwei Datenquellen mit automatischem Fallback:

1. **Lokale Keramik HTTP-API (bevorzugt, `source: "bluey"`)**
   - Adresse: `http://127.0.0.1:<port>`, wobei `<port>` aus `~/Library/Application Support/Googly/web-port` gelesen wird (Fallback: `4777`).
   - Authentifizierung: Bearer-Token aus `~/Library/Application Support/Googly/web-token`.
   - Timeout: 3 Sekunden, nur `GET`-Anfragen.
   - **Hinweis:** Für **Live-Daten** (Aufnahmestatus und Live-Transkript) muss Keramik laufen.

2. **Dateisystem-Fallback (`source: "files"`)**
   - Ist Keramiks HTTP-API nicht erreichbar (z. B. wenn Keramik geschlossen ist), liest der Server automatisch die gespeicherten Meetings direkt aus `~/Documents/Keramik Notizen/` (`<meeting-ordner>/mac-call.json`, wobei die Übersichtsordner `Notizen`, `Nachrichten` und `Aufgaben` übersprungen werden).
   - Gespeicherte Meetings lassen sich also jederzeit durchsuchen und lesen — auch ohne laufendes Keramik. `get_meeting_status` meldet in diesem Modus `running: false` und `recording: false` und liefert das zuletzt gespeicherte Meeting zurück.

### Optionale Umgebungsvariablen

| Variable | Standard | Beschreibung |
| --- | --- | --- |
| `BLUEY_URL` | `http://127.0.0.1:<web-port>` | Überschreibt die Basis-URL der Keramik-API. Das Token aus der `web-token`-Datei geht nur an Loopback; eine entfernte URL braucht `BLUEY_TOKEN` und HTTPS. Weiterleitungen werden nicht verfolgt. |
| `BLUEY_TOKEN` | Inhalt von `~/Library/Application Support/Googly/web-token` | Überschreibt das Bearer-Token. |
| `BLUEY_NOTES_DIR` | `~/Documents/Keramik Notizen` (bzw. der bisherige Ordner `Bluey Notes`) | Überschreibt den Ordner für den Datei-Fallback. |

---

## Verfügbare Tools

Alle Tools sind mit `annotations: {"readOnlyHint": true}` deklariert und liefern sowohl lesbaren Text (`content`) als auch strukturierte JSON-Daten (`structuredContent`).

Transkripte im Textformat verwenden pro Segment genau eine Zeile:

```text
[HH:MM:SS +MM:SS] Speaker: text
```

Dabei ist `HH:MM:SS` die lokale Uhrzeit des Segments und `+MM:SS` der zeitliche Abstand zum Meeting-Beginn.

### 1. `get_meeting_status`

Prüft, ob Keramik läuft, ob gerade eine Aufnahme aktiv ist und gibt Metadaten zum aktiven (bzw. im Datei-Fallback zum neuesten) Meeting zurück.

- **Argumente:** keine

**Beispielaufruf:**

```json
{
  "name": "get_meeting_status",
  "arguments": {}
}
```

### 2. `get_live_transcript`

Liefert das Live-Transkript des aktuell laufenden Meetings. Läuft aktuell keine Aufnahme (oder ist Keramik nicht erreichbar), wird das klar gemeldet und die ID des letzten Meetings (`latestMeetingId`) zurückgegeben, damit direkt `read_meeting` aufgerufen werden kann.

- **Argumente:**
  - `since_seconds` (`number`, optional): nur Segmente aus den letzten *N* Sekunden.
  - `last_n_segments` (`integer`, optional): nur die letzten *N* Segmente.
  - `format` (`"text" | "json"`, Standard: `"text"`): Ausgabeformat.

**Beispielaufruf:**

```json
{
  "name": "get_live_transcript",
  "arguments": {
    "since_seconds": 120,
    "last_n_segments": 15,
    "format": "text"
  }
}
```

### 3. `list_meetings`

Listet gespeicherte Meetings (neueste zuerst) auf und unterstützt optional eine Groß-/Kleinschreibung-unabhängige Suche über Titel, Notizen und Transkript.

- **Argumente:**
  - `limit` (`integer`, Standard: `20`, max. `200`): maximale Anzahl Meetings.
  - `query` (`string`, optional): Suchbegriff (case-insensitive).

**Beispielaufruf:**

```json
{
  "name": "list_meetings",
  "arguments": {
    "limit": 10,
    "query": "Roadmap"
  }
}
```

### 4. `read_meeting`

Liest ein einzelnes Meeting inkl. Transkript sowie optional Notizen und Aufgaben.

- **Argumente:**
  - `id` (`string`, **erforderlich**): vollständige Meeting-UUID oder 8-stelliges Präfix (z. B. `a1b2c3d4`, Groß-/Kleinschreibung wird im Fallback ignoriert).
  - `include_notes` (`boolean`, Standard: `true`): manuelle Notizen mit ausgeben.
  - `include_tasks` (`boolean`, Standard: `true`): Aufgabenliste mit ausgeben.
  - `format` (`"text" | "json"`, Standard: `"text"`): Ausgabeformat.

**Beispielaufruf:**

```json
{
  "name": "read_meeting",
  "arguments": {
    "id": "a1b2c3d4",
    "include_notes": true,
    "include_tasks": true,
    "format": "text"
  }
}
```

---

## Sicherheit

- **Ausschließlich lesend (Read-Only):** Der Server führt ausschließlich HTTP-`GET`-Anfragen aus und öffnet Dateien nur lesend. Er kann keine Aufnahmen starten/stoppen und keine Notizen, Aufgaben oder Audiodateien ändern oder löschen.
- **Nur Localhost:** Die Verbindung zu Keramik erfolgt ausschließlich über `127.0.0.1` mit explizitem `Host: 127.0.0.1:<port>`-Header (Proxy-Umgebungsvariablen werden für Localhost umgangen). Keramiks Webserver lehnt abweichende `Host`-Header ab.
- **Lokales Token:** Das Bearer-Token wird aus `~/Library/Application Support/Googly/web-token` gelesen (von Keramik mit Dateiberechtigung `0600` angelegt) und **niemals** geloggt oder in Tool-Antworten ausgegeben.
- **Sauberes stdio-Protokoll:** Diagnostische Meldungen gehen ausschließlich an `stderr`; über `stdout` laufen ausschließlich JSON-RPC-Nachrichten.

---

## Einrichtung in MCP-Clients

Ersetze `/ABSOLUTE/PATH` in den folgenden Beispielen durch den absoluten Pfad zu deinem Keramik-Repository.

### Claude Code

Per CLI hinzufügen:

```bash
claude mcp add bluey-meetings -- python3 /ABSOLUTE/PATH/mcp/bluey_meetings_mcp.py
```

Oder äquivalent in der Projekt- bzw. Benutzer-Konfiguration `.mcp.json`:

```json
{
  "mcpServers": {
    "bluey-meetings": {
      "command": "python3",
      "args": [
        "/ABSOLUTE/PATH/mcp/bluey_meetings_mcp.py"
      ]
    }
  }
}
```

### Hermes

In der Hermes-Konfiguration unter `mcp_servers`:

```yaml
mcp_servers:
  bluey-meetings:
    command: python3
    args:
      - /ABSOLUTE/PATH/mcp/bluey_meetings_mcp.py
```

### T3 Code

Als generischer `stdio`-MCP-Server-Eintrag (z. B. in den MCP-Server-Einstellungen von T3 Code):

```json
{
  "name": "bluey-meetings",
  "transport": "stdio",
  "command": "python3",
  "args": [
    "/ABSOLUTE/PATH/mcp/bluey_meetings_mcp.py"
  ]
}
```

---

## Tests ausführen

```bash
python3 -m unittest discover -s mcp/tests -v
```
