# Aufgaben aus dem Gespräch

Keramik findet Aufgaben im Transkript selbst und fragt nach: **Ja** setzt sie auf die Liste, **Nein** lehnt sie ab. Abgelehnte
kommen nicht wieder und lassen sich unten unter „… abgelehnt“ zurückholen. Ein Klick auf das Zitat zeigt die Stelle im Transkript.

Mit **Ja** steht die Aufgabe auch unter Aufgaben. Dort und im Meeting siehst du dasselbe: wer sie macht, warum, und „Los“
(siehe `task-sorting.md`). Abhaken geht an beiden Stellen.

## Wann gesucht wird

- **Während der Aufnahme** alle paar Minuten, sobald genug Neues gesagt wurde (`MeetingTaskSearch.isDue`), und **am Ende** der Rest.
  Gesucht wird nur im neuen Text, mit ein paar Sätzen davor zum Verstehen.
- **„Im ganzen Gespräch suchen“** geht noch einmal über alles, auch über deine Notizen. Das ist der Weg für ältere Meetings:
  Sie nur zu öffnen schickt nichts ab.

## Was Keramik damit macht

- Der Text geht an die Standard-KI aus Einstellungen ▸ Hermes, KI & MCP. Abschalten: Einstellungen ▸ Meetings & Transkription ▸ Aufgaben.
- Vorschläge zählen nicht als Aufgaben: Sie fehlen in Exporten, T3 Code und der Meetings-API, bis du Ja sagst.
- Ein Zitat erscheint nur, wenn es wirklich im Transkript oder in den Notizen steht.
- Klappt eine Suche nicht, läuft die Aufnahme weiter. Der Grund steht in der Aufgabenspalte, die nächste Suche holt den Text nach.

Gespeichert wird in `mac-call.json` (`suggestions`, `rejected`, `searchedClips`). Code: `MeetingTaskSearch.swift`, Tests:
`MeetingTaskSearchTests` (mit echter KI: `BLUEY_LIVE_TASKS=1`).
