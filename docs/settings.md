# Einstellungen: ein Fenster für alles

Alle Einstellungen liegen in **einem** Fenster mit Seitenleiste (`SettingsWindow.swift`).
Jeder Einstieg öffnet dieses Fenster, auf Wunsch direkt im passenden Bereich
(`SettingsWindowController.show(section:)`, im App-Delegate `showSettings(_:)`).

## Bereiche

| Bereich | Inhalt |
| --- | --- |
| Allgemein | Mauszeiger (Stil, Größe, Spur), Computersteuerung, Persönlichkeit, Web-App |
| Notch & Avatar | Bluey in der Notch, **Notch-Augen anzeigen**, Avatar-Stil, Avatarfenster, Augen folgen der Maus |
| Meetings & Transkription | Bildschirmvideo / Folien-Screenshots, Transkriptions-Engine (inkl. TypeWhisper + Status-Prüfung, Apple-Fallback), Sprache, Abschnittslänge, Auto-Stopp, Audio-Sicherung |
| Notizen & Sync | Bluey Hub, Tagesjournal (inkl. Senden an Hermes), Notizordner |
| Hermes, KI & MCP | Hermes-Verbindung und Freigaben, ActivityWatch, Live Voice / TTS, Standard-KI und Focus-Checks, API-Schlüssel, Meetings-MCP-Server (Befehl kopieren) |
| Fokus | Pomodoro-Rhythmus, Abläufe, Entwicklermodus |
| Kurzbefehle & iPhone | iPhone-Position und Kopplung (QR), alle globalen Kurzbefehle |

Mac-Tools (Mikrofon- und Teams-Stummschaltung) kommen als eigener Bereich dazu, siehe `docs/mac-tools.md`.

## Inventar: wo Einstellungen vorher verstreut waren

| Vorher | Jetzt |
| --- | --- |
| Einstellungsfenster mit 6 Tabs (Allgemein, Kurzbefehle, Fokus, Journal, Hermes, Services) | neu sortiert in die Bereiche oben |
| „Services“-Tab mischte Sprache, Transkription, KI und Schlüssel | Transkription → Meetings & Transkription, Rest → Hermes, KI & MCP |
| Bluey Hub im Hermes-Tab | Notizen & Sync |
| Avatar-Auswahl nur im Kontrollfenster | zusätzlich in Notch & Avatar (gleicher Wert, `avatarStyle`) |
| Meeting-Aufnahmeoptionen nur im Popover des Meeting-Fensters | Standardwerte in Meetings & Transkription; das Popover bleibt für die Bildquelle und verlinkt in die Einstellungen |
| TypeWhisper-Status nirgends sichtbar | Meetings & Transkription ▸ TypeWhisper ▸ Prüfen |
| MCP-Einrichtung nur in der Doku | Hermes, KI & MCP ▸ „Für Claude Code kopieren“ |
| Workspace-Sheet `MacWorkspaceSettings` (fast leer) | in der App öffnet das Zahnrad das Einstellungsfenster; das Sheet bleibt nur für `--workspace-preview` |

## Einstiege

| Einstieg | Öffnet |
| --- | --- |
| Menüleiste ▸ Einstellungen … (⌘,) | zuletzt gewählter Bereich |
| Workspace-Seitenleiste ▸ Zahnrad, Tab-Kopfzeilen | zuletzt gewählter Bereich |
| Kontrollfenster ▸ Einstellungen | zuletzt gewählter Bereich |
| Notch ▸ Pomodoro ▸ Einstellungen | Fokus |
| Meetings ▸ Aufnahmeoptionen ▸ „Transkription & weitere Einstellungen …“ | Meetings & Transkription |

Bewusst **nicht** verschoben, weil sie zum Kontext gehören: die Huion-Optionen im Huion-Popover der
Notizen, die Bildquelle einer einzelnen Aufnahme, der Pomodoro-Schalter „Bluey schaut mit“ im Pomodoro-Tab
und die Modellauswahl im Chat.
