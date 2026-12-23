# Keramik: ein ruhiges Farb- und Namenssystem

Vorbild für Aufbau und Ruhe ist T3 Code: eine Seitenleiste, neutrale Flächen, eine blaue Hauptaktion, Haarlinien
statt Kästen, Aktionen erst unter dem Mauszeiger. Eigene Marke bleibt Keramik selbst (Zeichen mit der Weggabelung, Name, Ton).

## Aufbau (Mac)

- **Eine Seitenleiste** (`Mac/Sources/GooglyMac/MacSidebar.swift`): Suche über alles, die fünf Bereiche und darunter die Liste zum
  offenen Bereich (Chats, Notizen oder Meetings). Unten Einstellungen, Statistik und die Verbindung.
- **Ein Kopfbalken** pro Bereich, 52 pt hoch, auf Höhe der Ampelknöpfe (`WorkspacePaneHeader`): links „Bereich / Titel“,
  rechts die Aktionen. Der Inhalt darunter ist höchstens 736 pt breit und mittig.
- **Kein zweites Seitenmenü** in den Bereichen. Nur Meetings hat rechts eine Spalte für Aufgaben und „Keramik fragen“.
- **Spalten lassen sich ziehen** (`ColumnDivider.swift`): die Seitenleiste von 224 bis 420 pt, die Aufgabenspalte von 280 bis 560 pt.
  Doppelklick auf die Linie setzt die Breite zurück. Der Mitte bleiben immer mindestens 480 pt.
- **Vorschläge sind gestrichelt.** Was Keramik selbst gefunden hat, steht erst nach einem Ja als Aufgabe mit fester Linie da;
  höchstens drei auf einmal.
- ⌘N Neu, ⌘F Suchen, ⌘B Seitenleiste, ⌘1 bis ⌘7 Bereiche, ⌘, Einstellungen.

## Farben

Alle Oberflächen nutzen dieselben Tokens über `Theme` (`App/Theme.swift`). Auf dem Mac hat jeder Token einen hellen
und einen dunklen Wert und folgt Einstellungen ▸ Allgemein ▸ Erscheinungsbild; das iPhone bleibt dunkel. Die dunklen
Grundwerte stehen in `Shared/Palette.swift`, die Web-App führt dieselben Werte als CSS-Variablen (`Web/index.html`).
Eigene Hex-Werte nur für Dinge mit eigener Umgebung: die Notch (echtes Schwarz der Hardware), der Report-Zettel und die
Zeichen-Overlays.

| Token | Hell | Dunkel | Wofür |
| --- | --- | --- | --- |
| `Theme.background` | #FCFCFC | #0A0A0A | Fensterfläche |
| `Theme.panel` | #F9F9FA | #111111 | Seitenleisten |
| `Theme.surface` | #F4F4F5 | #171717 | ruhige Flächen und Eingaben |
| `Theme.raised` | #FFFFFF | #1C1C1C | Karten, Composer, gewählte Zeile |
| `Theme.line` | #E4E4E7 | #2A2A2A | Haarlinien |
| `Theme.text` / `soft` | #18181B / #71717A | #F5F5F5 / #A3A3A3 | Text / Nebentext |
| `Theme.accent` / `accentLight` | #1B4ED8 | #346BF1 / #8FB0FF | Hauptaktion / Links und Auswahl |
| `Theme.red`, `green`, `yellow`, `peach` | | | Aufnahme, läuft, Warnung, Fehler |

Pro Ansicht gibt es **eine** gefüllte blaue Aktion. Alles andere ist Text, Symbol oder ein Knopf mit Haarlinie.

## Schrift und Namen

`Font.ui`, `Font.code` und `Font.heading` (`App/BlobShape.swift`): auf dem Mac die Systemschrift, auf dem iPhone IBM Plex und
Fredoka. Überschriften klein und mittelfett, keine Großbuchstaben-Labels, Monospace nur für Code und Zeiten.

Die Oberfläche ist Deutsch, die Bereiche heißen überall gleich: Chats, Aufgaben, Notizen, Meetings, Pomodoro, Statistik.

Leerzustände: pro Bildschirm ein Keramik. Ist eine Liste leer, zeigt sie eine Textzeile und der Inhalt den Leerzustand.
