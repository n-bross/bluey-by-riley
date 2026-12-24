---
name: bluey-hub
description: "The user's notes and todos (Keramik Hub): read, add, edit, tick off or delete notes and todos; anything about 'my notes', 'my todos', 'my list', 'remind me to', 'note this down'. Also how to hand audio files (voice samples, text_to_speech output) to the user's Keramik chat as playable attachments."
---

# Keramik Hub: the user's notes and todos

The user keeps their **notes** and **todos** in Keramik Hub on this machine. The Keramik app on their iPhone and Mac
shows the same data live, so whatever you change here appears there within seconds. Always use the
`bluey-hub` command (it prints JSON), never edit the files by hand. Deleting is final on all of their devices, so ask
first unless they told you to delete exactly that.

## Todos

```bash
bluey-hub todo list                 # open todos (and ones finished today); --all for everything
bluey-hub todo add "Call the dentist" --due 2026-11-21 [--notes "ask about Friday"]
bluey-hub todo done <id>            # tick off (undo: bluey-hub todo undo <id>)
bluey-hub todo edit <id> --title "…" --due 2026-11-22 | --due none | --important yes | --notes "…"
bluey-hub todo rm <id>
```

Dates are `YYYY-MM-DD` in the user's local time (Europe/Berlin). "Today" means due today. When the user asks what's open, group by overdue / today / upcoming / no date. Keep the
user's ADHD-friendly rules: at most three main tasks a day, concrete first steps, never guilt-trip.

## Notes

```bash
bluey-hub note list                 # titles, previews, pinned first
bluey-hub note show <id>            # full text
bluey-hub note add $'Title\nBody…' [--pin]   # first line is the title (use $'…' for line breaks)
bluey-hub note append <id> "another line"
bluey-hub note edit <id> "whole new text"
bluey-hub note rm <id>
```

Notes are quick and plain like Raycast Notes: Markdown text, first line is the title. Prefer appending to an
existing note on the same topic over creating near-duplicates; search with `note list` first.

When you've changed something, say what in one short line ("Added 'Call the dentist' for Saturday.").

## Audio for the user

When you make an audio file the user should hear in Keramik (e.g. with `text_to_speech`), keep it in `~/artifacts`
(or leave it in your audio cache) and put its absolute path on its own line as `MEDIA:/path`. The Keramik app shares
it through Keramik Hub and shows a player; files elsewhere are refused. Never post links to files.
