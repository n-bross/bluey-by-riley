# Leerlauf-CPU und RAM

Gemessen auf einem MacBook Pro (M-Serie, nur interner Bildschirm, kein iPhone verbunden), Release-Build, App-Bundle wie aus `scripts/build-mac.sh`, Maus ruht. Gemessen wird die CPU-Zeit des Prozesses zwischen Sekunde 20 und 50 nach dem Start (`ps -o cputime`), also ohne den Start selbst.

| Stand | CPU im Leerlauf | RSS |
|---|---|---|
| vorher (`origin/main`, 002ebea) | 8,6–12,6 % | 80–86 MB |
| nachher, Notch-Augen an | 0,8 % | 72 MB |
| nachher, Notch-Augen aus | 0,5 % | 66 MB |

Messung nachstellen: App bauen, dann `Keramik.app/Contents/MacOS/GooglyMac -showNotchEyes '<false/>'` (Argument-Domäne, ändert die gespeicherten Einstellungen nicht) und die CPU-Zeit mit `ps -o cputime= -p <pid>` im Abstand von 30 s ablesen.

## Gefundene Ursachen und was geändert wurde

1. **Notch-Gesicht als Dauer-Animation.** `KeramikFace` lief in einer `TimelineView(.animation)` mit 30 fps (Canvas mit Weichzeichner pro Auge), nur um alle 4,6 s zu blinzeln. Jetzt ist das Gesicht im Ruhezustand ein Standbild; ein Timer schaltet alle 3–6 s für 0,12 s `model.blink` um. Animiert wird nur noch, solange er spricht. Das war der größte Einzelposten (~6 % CPU).
2. **Gesichtsdaten jedes Display-Frame in SwiftUI.** `CursorOverlay` meldet 60–120-mal pro Sekunde den Gesichtszustand; `NotchController.face` schrieb jedes Mal vier `@Published`-Werte und löste damit jedes Mal ein komplettes Neuzeichnen der Notch aus. Jetzt werden nur echte Änderungen geschrieben, und gar nichts, solange die Notch nicht sichtbar ist.
3. **Overlay-DisplayLink immer mit voller Bildrate.** Der Cursor-Overlay lief permanent mit der Display-Frequenz (bis 120 Hz), auch wenn der Zeiger versteckt war. Jetzt: volle Rate nur beim Zeigen, Fliegen, Sprechen oder bei Sprechblasen; im Leerlauf 30 fps, solange sich die Maus bewegt (Augen folgen), sonst 10 fps (`CursorOverlay.setFrameRate`, `CursorEngine.isResting`, `CursorView.isQuiet`).
4. **Notch-Hover-Timer mit 20 Hz, auch unsichtbar.** Lief immer, auch wenn die Notch wegen iPhone oder externem Monitor ausgeblendet war, und schrieb jedes Mal `inputLevel`. Jetzt läuft er nur, wenn das Panel sichtbar ist (10 Hz eingeklappt, 20 Hz offen), schreibt nur Änderungen, und die Bildschirmgeometrie wird bis zur nächsten Bildschirmänderung zwischengespeichert. Der Fenster-Scan nach anderen Notch-Apps läuft alle 5 statt 2 s.
5. **Fokus-Heartbeat veröffentlichte jede Sekunde alles.** Im Notch-Modus ruft ein 1-s-Timer `focus.heartbeat()`. Ohne laufende Session wurde dabei jedes Mal der komplette Zustand inklusive Verlauf an iPhone, Web-App und alle offenen SwiftUI-Ansichten gesendet. Jetzt nur noch, wenn sich die Verbindung ändert (Test: `IdlePerformanceTests`).
6. **3D-Avatar (three.js) mit voller Display-Rate.** Das schwebende Avatarfenster rendert die WebGL-Szene jetzt höchstens mit 30 fps (`window.KA_MAX_FPS`); auf 120-Hz-Displays ist das ein Viertel der GPU-Arbeit, ohne sichtbaren Unterschied.
7. **Kleinkram.** Statusdatei der Berechtigungen alle 30 s statt alle 3 s (und nur bei Änderung), Toleranzen auf den 1-s- und 3-s-Timern, damit macOS Aufwachvorgänge bündeln kann.

## Start (2026-12-23)

Die App ist komplett in Swift und war nach 0,6 s bereit. Trotzdem wirkte der Start lang: Als Menüleisten-App öffnete sie kein Fenster, im Systemprotokoll eines echten Starts kam es erst nach 24,8 s, als man es selbst aufrief.

- Beim Öffnen geht das Keramik-Fenster jetzt sofort auf. Beim automatischen Start mit dem Mac bleibt es zu.
- Notch, Huion, Roboter und Codex starten erst, wenn das Fenster gezeichnet ist (`AppDelegate.startExtras`).
- Nachmessen: `Keramik.app/Contents/MacOS/GooglyMac --launch-times`, oder im Systemprotokoll die Kategorie `launch`.

| Echter Start aus `/Applications` | vorher | jetzt |
| --- | --- | --- |
| bereit | 0,6 s | 0,17 s |
| Fenster gezeichnet | 24,8 s (von Hand geöffnet) | 1,1 s |
| alles läuft | – | 1,2 s |

## Notch-Augen ausschalten

*Einstellungen ▸ Notch & Roboter ▸ Notch-Augen anzeigen.* Aus: Das Notch-Panel wird abgebaut (`NotchController.setEyesEnabled(false)`), Hover-, Blinzel- und Feder-Timer laufen nicht, das Gesicht bekommt keine Daten mehr. Wirkt sofort und bleibt über Neustarts gespeichert (`showNotchEyes` in den UserDefaults). Sprechen per Kurzbefehl, Fokus und Pomodoro laufen weiter; „Keramik schreiben“ öffnet dann den Chat im Keramik-Fenster.

## Nachmessung nach M3–M7 (2026-12-09)

Release-Build aller Meilensteine, gleiche Methode (t = 20–50 s, kein Eingriff), neben dem laufenden Keramik:

| Build | CPU Augen an | CPU Augen aus | Physical footprint |
| --- | --- | --- | --- |
| nach M1 (`06bc0f5`) | 1,0 % | – | – |
| alle Meilensteine (`40b2d8a`) | 0,9–1,3 % | 0,5 % | 36 MB |

Die Schwankung kommt vom Mauszeiger (das Overlay läuft mit 30 fps, solange sich die Maus bewegt).
Ein `sample` zeigt dieselben Posten wie nach M1 (Cursor-Overlay, Notch-Hover) und nichts Neues. Die
neuen Teile laufen im Leerlauf nicht: Mac-Tools reagiert nur auf CoreAudio-Ereignisse und startet erst
beim ersten Gebrauch, den Teams-Status liest es nur auf Anfrage, und das Meeting-Archiv lädt erst,
wenn Meetings geöffnet wird.

## Hänger und CPU-Last in Meetings behoben (2026-12-09)

Die App hing beim Öffnen von Meetings und brach in der Notiz-Funktion für Meetings ab.

1. **Screenshots blockierten den Hauptthread (`eaec292`).** Screenshots wurden in voller Größe auf dem Hauptthread geladen. Die Meeting-Daten liegen in `~/Documents/Keramik Notizen/` in iCloud mit optimiertem Speicher; nicht lokal vorhandene Dateien blockierten den Hauptthread, bis iCloud sie geladen hatte. Zusätzlich wurde pro Screenshot der ganze Notizordner aufgelistet. Jetzt werden Vorschaubilder im Hintergrund mit ImageIO verkleinert geladen und zwischengespeichert (`MeetingThumbnailCache`, max. 300 Bilder). Der Meeting-Ordner wird einmal gesucht und gecacht. Das Meeting-Archiv lädt nur geänderte `mac-call.json` neu (Abgleich über Änderungsdatum und Größe), und die Zeitlog-Datei wird nur geschrieben, wenn sich ihr Inhalt geändert hat.
2. **Weiterlaufender Timer nach Absturz (`eaec292`).** Nach einem Absturz lief der Timer eines Meetings weiter (Anzeige ~24 h). Beim ersten Laden wird ein unterbrochener Timer jetzt beim letzten Audio-Abschnitt geschlossen (`closeInterruptedTimer`).
3. **Ca. 50 % CPU während der Aufnahme (`9c48b60`).** Das pulsierende Aufnahme-Symbol in der Leiste „Audio wird laufend gesichert“ (`symbolEffect(.pulse)`) ließ SwiftUI die komplette Meeting-Ansicht bei jedem Animationsbild neu layouten. Gemessen in der Vorschau: 18 % CPU mit Puls, 1,8 % ohne. Das Symbol ist während der Aufnahme jetzt statisch rot.
4. **Layout in schmalen Spalten (`30f9164`, `9c48b60`).** Filter-Chips in Notizen brechen nicht mehr mitten im Wort um und scrollen horizontal. Die Meeting-Tableiste zeigt in schmalen Spalten nur den Namen des gewählten Tabs, die Audio-Sicherungsleiste hat eine Kurzform, und die Laufzeit im Meeting-Kopf wird nicht mehr abgeschnitten (stattdessen kürzt sich der Titel).

Tests: 65 ausgeführt, 1 übersprungen, 0 Fehler.
