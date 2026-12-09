# Bluey Mac: ein Farb- und Namenssystem

Alle Mac-Oberflächen (Workspace, Notizen ▸ Meetings, Meeting-Pop-out, Einstellungen, Schnellnotizen,
Kontrollfenster, Kopplung) nutzen dieselben Tokens aus `Shared/Palette.swift` über `Theme`
(`App/BlueyAvatar.swift`). Eigene Hex-Werte nur für Dinge mit eigener Umgebung: die Notch (echtes
Schwarz der Hardware), der helle Report-Zettel und die Zeichen-Overlays.

| Token | Wert | Wofür |
| --- | --- | --- |
| `Theme.background` | `workspaceCanvas` #10131D | Fensterfläche, Transkript |
| `Theme.panel` | `workspaceSidebar` #171B28 | Seitenleisten, Listenspalten |
| `Theme.surface` | `workspaceSurface` #191E2B | Karten und Eingaben auf der Fläche |
| `Theme.raised` | `workspaceRaised` #202637 | Auswahl, gehobene Knöpfe |
| `Theme.line` | `workspaceEdge` #33394A | Trennlinien |
| `Theme.text` / `Theme.soft` | #F0F2FB / #AEB6CA | Text / Nebentext |
| `Theme.accent` / `accentLight` | Blaubeere #6C86F5 / #A9BCFF | Primäraktion, Auswahl |
| `Theme.red`, `green`, `yellow`, `peach` | | Aufnahme, läuft, Warnung, Fehler |

Vorher hatte das Meeting-Fenster ein eigenes, violett-schwarzes „Studio“-Schema (#0D0C14 …). Es
zeigt jetzt dieselben Flächen wie Notizen, damit die eingebettete Ansicht und das Pop-out nicht
zwei Apps ähneln.

Schrift: Fredoka nur für Titel (Fensterbereiche, Einstellungsbereiche, Leerzustände), IBM Plex Sans
für UI-Text, Plex Mono nur für Zeiten und Messwerte.

Namen: überall „Meetings“ (vorher gemischt „Call-Notizen“, „Meeting-Aufnahmen“), „Einstellungen“
mit den Bereichsnamen aus `docs/settings.md`, „Mac-Tools“.

Leerzustände: pro Bildschirm ein Bluey. Ist die Notizliste leer, zeigt die Liste eine Textzeile und
der Editorbereich den Leerzustand.
