# Einstellungen: ein Fenster für alles

Alle Einstellungen liegen in **einem** Fenster mit Seitenleiste (`SettingsWindow.swift`).
Jeder Einstieg öffnet dieses Fenster, auf Wunsch direkt im passenden Bereich
(`SettingsWindowController.show(section:)`, im App-Delegate `showSettings(_:)`).

## Bereiche

| Bereich | Inhalt |
| --- | --- |
| Allgemein | Mauszeiger (Stil, Größe, Spur), Computersteuerung, Persönlichkeit |
| Notch & Avatar | Bluey in der Notch, **Notch-Augen anzeigen**, Avatar-Stil, Avatarfenster, Augen folgen der Maus |
| Meetings & Transkription | Transkriptions-Engine (inkl. TypeWhisper + Status-Prüfung, Apple-Fallback), Sprache, Abschnittslänge, Auto-Stopp, Audio-Sicherung |
| Notizen & Sync | Bluey Hub, Tagesjournal (inkl. Senden an Hermes), Notizordner |
| Hermes, KI & MCP | Hermes-Verbindung und Freigaben, ActivityWatch, Live Voice / TTS, Standard-KI und Focus-Checks, API-Schlüssel, Meetings-MCP-Server (Befehl kopieren) |
| Fokus | **ein** Pomodoro-Rhythmus für alles (Pomodoro-Tab auf Mac/iPhone/Web, Notch, Blueys Fokus-Sessions), „Bluey schaut mit“, Pausen-Abläufe, Entwicklermodus |
| Mac-Tools | Mikrofon- und Teams-Stummschaltung, Gerät, Kurzbefehle, Ton (siehe `docs/mac-tools.md`) |
| Kurzbefehle & iPhone | iPhone-Position und Kopplung (QR), alle globalen Kurzbefehle |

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

## Doppelte Optionen aufgeräumt (Dezember 2026)

Jede Option hat jetzt genau **einen** Ort. Woanders steht höchstens ein Link dorthin.

| Option | Vorher an mehreren Orten | Jetzt nur noch |
| --- | --- | --- |
| Pomodoro-Längen | zwei getrennte Werte: Einstellungen ▸ Fokus / Menü / Notch (Bluey-Fokus) **und** Pomodoro-Tab ▸ Einstellungen (Workspace) | Einstellungen ▸ Fokus. Beide Timer nutzen dieselben Längen (der Mac hält sie synchron, auch für iPhone und Web) |
| Pomodoro an/aus, Presets, eigene Zeiten, Auto-Start | Menü ▸ Pomodoro, Notch-Timer-Leiste, Einstellungen ▸ Fokus | Einstellungen ▸ Fokus. Menü zeigt nur den Stand und „Jetzt Pause machen“, der Timer-Knopf in der Notch öffnet Einstellungen ▸ Fokus |
| „Bluey schaut mit“ | nur im Pomodoro-Tab-Sheet | Einstellungen ▸ Fokus (auf iPhone und im Web weiter im Pomodoro-Tab) |
| Bluey-Steuerung (Fenster) | eigenes Fenster mit Gesicht, Avatar-Auswahl, Tabs, Einstellungen, Stopp, das alles schon im Bluey-Fenster, im Menü und in den Einstellungen gab | entfernt. `bluey-control://open` öffnet das Bluey-Fenster |
| Avatar-Stil | Steuerungsfenster und Einstellungen ▸ Notch & Avatar | Einstellungen ▸ Notch & Avatar |
| Huion: Bluetooth, Offline-Sync, Live-Stift, Video-Timer, Exportordner | Menü ▸ Huion Note **und** Notizen ▸ Huion-Popover | Notizen ▸ Huion-Popover. Das Menü zeigt den Status und „Notizen mit Stift öffnen …“ |
| Bildschirmvideo / Folien-Screenshots | Meetings ▸ Aufnahmeoptionen **und** Einstellungen ▸ Meetings | Meetings ▸ Aufnahmeoptionen (dort, wo man aufnimmt) |
| Bluey-Notes-Ordner öffnen | Menü, Einstellungen ▸ Meetings, Einstellungen ▸ Notizen & Sync, Meetings-Fenster | Einstellungen ▸ Notizen & Sync und die Ordner-Knöpfe im Meetings-Fenster |
| Web-App öffnen | Menü und Einstellungen ▸ Allgemein | Menü |
| Avatar testen | immer im Menü | nur sichtbar, wenn beim Öffnen des Menüs ⌥ gedrückt ist |

## Einstiege

| Einstieg | Öffnet |
| --- | --- |
| Menüleiste ▸ Einstellungen … (⌘,) | zuletzt gewählter Bereich |
| Workspace-Seitenleiste ▸ Zahnrad, Tab-Kopfzeilen | zuletzt gewählter Bereich |
| Menüleiste ▸ Pomodoro ▸ Pomodoro-Einstellungen … | Fokus |
| Notch ▸ Timer-Knopf | Fokus |
| Pomodoro-Tab ▸ Einstellungen (Mac) | Fokus |
| Meetings ▸ Aufnahmeoptionen ▸ „Transkription & weitere Einstellungen …“ | Meetings & Transkription |

Bewusst **nicht** verschoben, weil sie zum Kontext gehören: die Huion-Optionen im Huion-Popover der
Notizen, die Aufnahmeoptionen einer Aufnahme (Bildquelle, Video, Folien-Screenshots) und die Modellauswahl im Chat.
