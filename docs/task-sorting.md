# Aufgaben verteilen

Keramik nimmt dir Aufgaben ab. Hermes entscheidet, wer eine Aufgabe macht, du gibst das Go.

| Ziel | Was passiert bei „Los“ |
|---|---|
| Hermes | Ein neuer Chat mit Hermes. Er steht in Keramik und in der Historie von Hermes. |
| Ein Bot | Ein neuer Chat mit diesem Bot aus deinem Hermes (z. B. T3-Coder). Er steht in der Historie des Bots. |
| T3 Code · Projekt | Ein neuer Thread im Projekt, gestartet über die `t3`-CLI auf dem Mac. |
| Für mich | Nichts. Die Aufgabe zeigt einen kleinen ersten Schritt. |

## Ablauf

1. **Aufschreiben.** In Aufgaben (⌃⌥E), per „Ja“ in einem Meeting, aus einer Chat-Nachricht, auf dem iPhone oder im Web.
2. **Sortieren.** Der Mac sammelt zwei Sekunden lang neue Aufgaben und fragt Hermes einmal für bis zu zwölf Stück. Hermes bekommt Titel, Notizen (gekürzt), die Liste deiner T3-Code-Projekte, deine Bots mit ihrer Beschreibung und deine letzten Entscheidungen. Ein Bot ohne Beschreibung wird nicht vorgeschlagen, du kannst ihn aber selbst wählen. Es darf dabei nichts ausführen.
3. **Entscheiden.** Der Vorschlag steht an der Aufgabe. Ein Klick darauf ändert das Ziel.
4. **Starten.** „Los“ startet. Der Mac verfolgt den Thread oder Chat und zeigt „läuft“, „braucht deine Antwort“ oder das Ergebnis. Abhaken tust du selbst.
5. **Lernen.** Was du anders entschieden hast und wie es ausging, geht gesammelt an Hermes zurück. Hermes pflegt damit seinen Skill `aufgaben-verteilen`. Der letzte gelernte Satz steht unter der Liste.

Gefragt wird das Hermes hinter dem Keramik Hub (wie bei den Chats), ohne Hub das Hermes auf dem Mac. Alles läuft in einer Unterhaltung mit dem Namen „Keramik · Aufgaben verteilen“, die du in Hermes nachlesen kannst.

## Einstellungen

*Einstellungen ▸ Hermes, KI & MCP ▸ Aufgaben*

- **Hermes sortiert neue Aufgaben** (an). Aus: Du wählst das Ziel selbst.
- **Ohne Nachfrage starten** (aus). An: Neu sortierte Aufgaben starten sofort, höchstens drei gleichzeitig. Vorschläge aus Meetings brauchen trotzdem erst dein „Ja“.

## Historie in Hermes

- Jeder Hermes-Chat aus Keramik ist eine eigene Unterhaltung in Hermes (`bluey-mac-<Chat>`; der Name bleibt, damit alte Chats ihren Kontext behalten).
- Ein Chat mit einem Bot liegt in der Historie dieses Bots, nicht in der von Hermes.
- Titel werden abgeglichen: Hast du keinen vergeben, übernimmt Keramik den von Hermes. Dein eigener Name geht an Hermes.
- Kennt Hermes einen alten Chat nicht, geht der bisherige Verlauf mit deiner nächsten Nachricht mit.
- Hermes archiviert alles, was eine Woche still war. Keramik holt seine Chats beim Start und alle sechs Stunden zurück. Gelöschte Chats bleiben unberührt.
- Kurze Hilfsfragen (Texterkennung, Fokus-Hinweise, Aufgabensuche) werden in Hermes ausgeblendet, damit sie die Historie nicht zumüllen.

## Im Code

- `Shared/TaskRoute.swift`: Ziel und Stand einer Aufgabe, wird mit allen Geräten abgeglichen.
- `Mac/Sources/GooglyMac/TaskRouter.swift`: Sortieren, Starten, Verfolgen, Lernen. Nur der Mac tut das.
- `Mac/Sources/GooglyMac/HermesHistory.swift`: Titel und Archiv.
- `Shared/HermesBot.swift`, `App/BotViews.swift`: die Bots und ihre Auswahl. Die Liste kommt vom Hub (`GET /bots`), der Mac holt sie alle fünf Minuten. Hermes schlägt einen Bot nur vor, wenn er eine Beschreibung hat; die trägst du unter *Bots* ein.
- `App/TaskDestination.swift`: die Bedienung an der Aufgabe, auch im Meeting.
- Tests: `TaskRouterTests`, `TaskRouteTests`. Mit echtem Hermes und erfundenen Aufgaben: `BLUEY_LIVE_TASKS=1 swift test --filter testRealHermesSortsAndLearns`. Ein echter Bot: `HermesBotLiveTests`.
