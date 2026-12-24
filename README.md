# Keramik

Keramik takes tasks off your hands. Write one down, or let it find them in a call, and your [Hermes](https://hermes-agent.nousresearch.com) decides who does it: Hermes itself, an agent in one of your [T3 Code](https://github.com/pingdotgg/t3code) projects, or you. You say go, Keramik starts it, follows it and brings the result back to the task. Hermes learns from every decision you change.

It is also your chats with Hermes, notes, meetings with transcript, a pomodoro that keeps you on task, and a small assistant in the Mac's notch. It runs on Mac, iPhone and in the browser.

## Tasks: who does what

- **Write it down** in **Aufgaben** (⌃⌥E from any app), answer **Ja** to a task found in a meeting, or turn a chat message into a task.
- **Hermes sorts it.** Each task shows where it goes and why. Click the place to send it somewhere else; tasks that stay with you come with a first small step.
- **Los** starts it: with Hermes as a chat, or as a new thread in the T3 Code project. The task shows when it's running, when somebody needs your answer, and what came out. You tick it off yourself.
- **Hermes learns.** What you change and how things ended go back to Hermes, which keeps its own skill `aufgaben-verteilen` up to date. The last lesson is shown under the list.
- *Settings ▸ Hermes, KI & MCP ▸ Aufgaben* turns the sorting off, or lets tasks start without asking (at most three at once).

Your chats show up in Hermes' own history under the same name. How it works: `docs/task-sorting.md`.

### Hermes' bots

If your Hermes has bots (its named profiles), they are in Keramik too, on Mac, iPhone and in the browser. A new chat asks who you want to talk to: Hermes or one of the bots, with their picture and description. The chat stays with that bot and is kept in the bot's own history. Tasks can go to a bot as well: Hermes suggests one when its description fits, or you pick it from the task's place. New bots show up by themselves within a few minutes; nothing to set up in the app.

The **Bots** section (Mac: sidebar, iPhone: *Menü ▸ Bots*) shows everything about each bot and lets you change it right in Hermes: name, picture, description, instructions, model, skills, tools and connected servers, schedules, memory, all its chats and its log. **Neuer Bot** makes one, from scratch or as a copy of another (model, skills, tools and memory come along; chats and schedules don't). Deleting packs the bot into an archive on the server first. Hermes itself is in the list too, but can't be deleted. By voice, name the bot: "ask the builder to …". The web app can chat with bots, but not manage them.

## Start focusing

1. Run Keramik on your Mac and iPhone on the same local network.
2. On Mac, choose **Pair iPhone (QR)…** from Keramik's menu. On iPhone choose **Pair Mac**, then scan the code. Treat this code as a private pairing credential.
3. Add your OpenAI API key through **OpenAI Key…** in the Mac menu. It stays in `~/Library/Application Support/Googly/keys.json`, with private file permissions. It never goes to the phone or into this repository.
4. Grant **Screen Recording** on Mac. If macOS requests it, quit and reopen Keramik after granting access. **Microphone** on iPhone enables voice; **Camera** is used only for QR pairing; **Local Network** lets the phone find the Mac. Accessibility is optional for the existing explicitly requested computer-control tools, and isn't needed for focus classification.
5. Hold Keramik's face and describe the task, optionally giving a duration: “I'm making a Codex video for 30 minutes.” Release to start. The microphone captures while held and buffers the beginning in memory while the voice connection starts. Only held audio is sent; no spoken audio output is played. The default is 30 minutes, with a 1–240 minute range. You can also tap **Focus**, type a task, and start there.

The task appears at the phone's top left, with a large white countdown at bottom right on both devices. Small pause/resume, end and Focus icons sit at the phone's bottom left, alongside the listening status icon. Hold Keramik's face to speak. Controls are also available in the Mac menu and through voice. **⌃⌥S** pauses focus and stops computer control. Pause, end, expiry, Mac lock/sleep, phone backgrounding or disconnect stops monitoring. Reconnection and unlocking never resume it automatically. A missing heartbeat is detected within five seconds; outstanding results are discarded.

**Developer Mode:** turn it on at the top of **Focus** on the phone or in *Settings ▸ Fokus* on the Mac. The countdown runs **4× faster**, and the Mac checks the screen every **10 real seconds**. Repeated majority off-task choices nudge after two or three checks (about **20–30 real seconds**, plus request time); cooldown is 30 real seconds. **Test a nudge** checks the Mac bubble and phone chirp immediately without taking a screenshot. Changes take effect immediately on both devices, including during a session. Test sessions are labelled in history with their real active time, and the setting is remembered on the Mac. A fresh installation defaults to normal speed. Turning it off restores the real-time clock, 15-second checks and a 15-to-60-second evidence span. Pause, lock and disconnect still stop capture normally.

## Call notes on Mac

On macOS 15 or later, choose **Call-Notizen …** in the Keramik menu. Allow screen and system audio recording and microphone access when macOS asks. Once the participants are informed, select **Aufnahme starten**. Keramik records Mac audio and microphone on separate tracks and sends audio chunks to OpenAI for transcription using your configured API key. Keramik can also offer to record when it recognizes a Teams meeting window in the foreground. The suggestion uses window titles or the meeting controls available through macOS Accessibility. Click **Aufzeichnen** to start the same call-note recording workflow.

Type a question during or after the call in **Private Rückfragen**. Keramik uses the transcript and can suggest a sentence to ask the other participants. Stop the recording when the call ends. You can reopen the call from the same window or open the audio and notes in Finder under `~/Documents/Keramik Notizen` (an existing `Bluey Notes` folder from before the rename stays in use). Keramik also looks for tasks in the transcript by itself and asks **Ja** or **Nein** for each one (see `docs/meeting-tasks.md`).

## The Keramik app: chat, tasks, notes, pomodoro, stats

The same app runs on iPhone, Mac and in the browser. Sections: **Chat**, **Aufgaben**, **Notizen**, **Meetings** (Mac), **Pomodoro** and **Statistik**.

- **iPhone:** opens on the tabs. Waking him (double tap, or ⌥Space on the Mac) brings up the sideways Keramik face, synced with the Mac; the grid button goes back. Tasks, notes and the pomodoro also work offline and sync once the Mac is reachable.
- **Mac:** **Keramik öffnen…** (⌃⌥O) in the menu opens a window with one sidebar: search across everything, the sections, and the list for the open one. **⌘N** new, **⌘F** search, **⌘B** hides the sidebar, **⌘1–⌘6** switch sections. It follows the system's light or dark look (*Settings ▸ Allgemein ▸ Erscheinungsbild*). While it is open, Keramik has a Dock icon. `--window` opens it at launch.
- **Web:** **Web-App öffnen** in the menu opens `http://127.0.0.1:4777` with a private token link. It is reachable only from this Mac. The token is stored as a cookie and kept in `~/Library/Application Support/Googly/web-token`.
- **Chat:** OpenAI Responses with streaming. Attach images, PDFs and text files (up to 10 MB). Pick a model from the models available to your key. **Web** turns on web search. The key stays on the Mac; phone and browser ask the Mac to chat for them.
- **Am Mac:** the switch next to **Web** lets Keramik do a task in your Mac apps in the background, without touching your pointer or front window. It uses the open-source [CuaDriver](https://github.com/trycua/cua) and your ChatGPT plan through Codex. Every step passes fixed rules first (no password apps, terminals or system settings), and **⌃⌥S** stops it. See `docs/computer-use.md`.
- **Pomodoro:** focus and break phases, linkable to a todo. With **Keramik schaut mit**, every focus phase also starts a Keramik focus session with screen checks. There is one rhythm for everything: the Pomodoro tab, the notch and Keramik's focus breaks share the lengths set in *Settings ▸ Fokus* (the Mac keeps them in step; on iPhone and web the tab's own settings change the same values).
- **Sync:** the Mac holds the source copy (`~/Library/Application Support/Googly/workspace.json`, attachments next to it). Every item carries `updatedAt`, and the newest version wins. Deletions sync as tombstones.

Shared SwiftUI screens live in `App/` (compiled into both apps), the data model in `Shared/Workspace.swift`, and the web app in `Web/index.html`.

For development next to a running Keramik: `swift run GooglyMac --workspace-preview` opens only the window and the web app (port 4787) with throwaway data (`--in-back` keeps it behind your windows), including its own meeting archive (pass `BLUEY_NOTES_DIR` to use a copy of real notes).

## Settings, shortcuts and look

**Settings…** (⌘, in Keramik's menu) has everything in one window: *General* (light or dark, pointer size, computer control, personality), *Shortcuts*, *Focus* (Pomodoro presets, times, cycle preview, auto-start, Developer Mode), *Hermes* (connection, risky-step approvals, ActivityWatch) and *Account* (OpenAI key, personality). Every option has exactly one home; other places only link there (see `docs/settings.md`). The menu itself only keeps what you use day to day.

| Shortcut | Default |
|---|---|
| Talk to Keramik (hold) | ⌃⌥Space |
| Type to Keramik | ⌃⌥B |
| New task | ⌃⌥E |
| Hide / show Keramik | ⌃⌥H |
| Start / stop listening | ⌃⌥W |
| Stop him (emergency brake) | ⌃⌥S |
| Point where my mouse is | ⌃⌥P |
| Eyes follow my mouse | ⌃⌥F |
| Stop pointing | ⌃⌥D |

Every shortcut can be changed or turned off in *Settings ▸ Shortcuts*: click it and press the new combination (Esc cancels, ⌫ turns it off). A combination already used by another Keramik action moves over; one macOS refuses gets a warning. **Hide** makes him disappear everywhere (notch, pointer, avatar window); focus and Pomodoro keep running, and their announcements still show briefly.

**Look:** Keramik is also the robot: he is on the phone, in the menu bar, and with his whole body on your desktop (*Settings ▸ Notch & Roboter ▸ Keramik auf dem Schreibtisch zeigen*; see `docs/robot.md`), his small face sits in the notch, and the **Keramik drone** pointer: when he points, the drone hovers above the target, lights it with a cone and frames it in cyan, with his bubble above the drone.

## The iPhone app

One app in T3 Code's mobile design (palette and layout ported from `pingdotgg/t3code` `apps/mobile`, MIT), with a menu on the left:

- **Chats**: everything with Hermes and its bots, with live answers, tool steps and approval cards. Chats that only the Mac has (other models, files, its apps) are in the same list and need the paired Mac to go on.
- **Aufgaben** and **Notizen**: the same ones as on the Mac. The folder **Meetings** in the notes holds what your meetings left behind: your own notes and the tasks. The transcript stays on the Mac and is loaded from there when it's connected. Recordings Keramik made on the iPhone are in the folder, too.
- **Pomodoro**, **Statistik** and **Bots**, as on the Mac.
- **Gesicht**: Keramik's face, sideways, for the place under your monitor. Turning the phone opens it, too.
- **Einstellungen**: hub, paired Mac and the face.

Everything except his face, calls and the Mac's own chats works without the Mac.

It talks to **Keramik Hub** (`hub/bluey_hub.py`), a small service next to Hermes on an always-on machine:

- is where tasks, notes, the pomodoro and meeting notes of the Mac and the iPhone meet (`hub/bluey_workspace.py`, `~/bluey-hub/workspace.json`): both send what changed to `POST /workspace` and get what's newer, and the newest version of each item wins. Meeting transcripts and audio never go there. Notes and todos of an older hub (`notes/*.md`, `todos.json`) are taken over at the first start and kept in `before-workspace/`;
- passes chats through to Hermes' API server (Hermes' key never leaves that machine);
- lists Hermes' bots (`GET /bots`: name, picture and description from `~/.hermes/profiles/<bot>/`) and passes chats on to them at `/hermes/p/<bot>/…`. A bot only answers to its own API key, so the hub adds a random `API_SERVER_KEY` to the bot's `.env` the first time it is needed. The names come from `profile.yaml`, which needs PyYAML in the hub's Python environment;
- makes, changes and deletes bots (`hub/bluey_bots.py`; the routes are listed at the top of `bluey_hub.py`). For that it uses the Hermes dashboard on the same machine, set up as for the live screen below (`hermes_screen` in `config.json`), and the `hermes` command (`hermes_command` in `config.json` if it isn't in the service's `PATH`). Without them, bots can only be read and chatted with. A deleted bot is kept as `~/bluey-hub/deleted-bots/<bot>-<time>.tar.gz`, without its keys;
- runs on `127.0.0.1` behind `tailscale serve`, so it's reachable only in your tailnet, and your Tailscale login is the authentication (`tailnet_logins` in `~/bluey-hub/config.json`; a bearer key works too);
- the `bluey-hub` command and the `bluey-hub` Hermes skill (`hub/SKILL.md`) let Hermes read and change the same notes and todos, so "add a todo…", "what's on my list?" or "note this down" work in any chat.

On the Mac, **⌃⌥N** opens floating **Quick Notes** (the same notes), and *Settings ▸ Hermes ▸ Keramik Hub* holds the hub address; a paired phone receives it automatically when it connects (or with *Send to iPhone*). The phone needs the Tailscale app on.

Setup on the server (as the Hermes user): copy `hub/` there, enable Hermes' API server (`API_SERVER_ENABLED=true`, a key, `127.0.0.1:8642`), run `bluey_hub.py serve --port 8766` as a user service, `tailscale serve --bg --https=8790 http://127.0.0.1:8766`, add your Tailscale login to `tailnet_logins`, and copy `hub/SKILL.md` to `~/.hermes/skills/personal/bluey-hub/`.

### Audio from Hermes in the chat

When Hermes makes an audio file on its server (an ElevenLabs voice sample, `text_to_speech` output), its answer only contains a server path such as `/home/hermes/artifacts/probe.mp3`. Keramik turns that into a playable attachment: after the run, the Mac asks Keramik Hub to share the path (`POST /artifacts`), and the hub agrees only for regular audio files (mp3, m4a, aac, wav, ogg/opus, flac, up to 10 MB) inside `artifact_dirs` (default `~/artifacts` and `~/.hermes/audio_cache`) that belong to the hub's OS user, after resolving symlinks and `..`. The hub answers with a stable id, name and MIME type, never a link; the Mac downloads `GET /artifacts/{id}` with the hub's usual authentication (Tailscale identity or bearer key in a header) and keeps the file with the chat, so it still plays after reopening, on the iPhone (through the paired link) and in the web app. The chat shows a compact player (play/pause, progress, duration, loading and error states) and never starts playing on its own. `bluey-hub artifact share <path>` and `bluey-hub artifact list` do the same from the server's shell. Hub tests: `python3 -m unittest discover -s hub/tests`.

### Hermes Live Screen

In Keramik's chat composer, select **Hermes** to choose a model from the gateway's configured providers and set its thinking level where supported. The default option uses the gateway's settings. Each Mac workspace chat has its own Hermes conversation.

Open **Live-Bildschirm** in a chat header or from an active Browser Use or Computer Use row. On Mac, the live screen opens in a resizable pane to the right of the conversation. Use **Abdocken** to move it to a native window. **Fenster anordnen** places it on either half of the current display or centers it. The floating window follows the active workspace chat and can be docked again with **Andocken**. On iPhone the viewer opens from the display icon in a chat with Hermes.

**Übernehmen** enables pointer and keyboard input. **Zurückgeben** returns control to Hermes. Closing the viewer releases its control lease. The live view shows activity, a stop action while a run is active, and pending decisions for the open chat. Computer Use and headed Chromium share the configured Hermes Bot Desktop.

Future design work includes a drop preview for docking the window by dragging it, scheduled Hermes routines, and additional inspector views for notes and focus.

Enable Bot Desktop and Computer Use on the Linux Hermes host first. Run the Hermes dashboard on loopback, with `HERMES_DASHBOARD_SESSION_TOKEN=file:/absolute/path/to/dashboard-token` in its service environment. That file should contain a randomly generated token and be readable by the OS user running Hermes and Keramik Hub. Use the same Hermes profile for the dashboard screen and the Hub's chat API.

Copy the updated `hub/` to the host, then install the viewer dependencies with `python3 -m pip install -r hub/screen/requirements.txt` in the Hub service's Python environment and `npm ci --prefix hub/screen`. Add the following to the Hub's existing `config.json` and restart the Hub. The screen uses the same Hub address and authentication over Tailscale HTTPS.

```json
{
  "hermes_screen": {
    "dashboard_url": "http://127.0.0.1:9119",
    "token_file": "/absolute/path/to/dashboard-token"
  }
}
```

Add `"profile": "your-profile"` inside `hermes_screen` if the dashboard serves multiple profiles and the chat API uses a named profile. The dashboard token stays on the host.

## Journal: what did I do?

Like Reclaim's time tracking, Keramik keeps a journal of every day in `~/Documents/Keramik Journal/YYYY-MM-DD.md` (or the existing `Bluey Journal`) (today's file is refreshed every 10 minutes): real active time, focus sessions with their on-task share, a timeline of work blocks (`09:12–09:47 **Xcode** (35m) — window titles`), away periods, what you asked Hermes, and app totals. Short glances (under 45 s) don't break a block.

- **Ask Keramik:** “what did I do today?”, “what did I do yesterday afternoon?”, “how long did I work on the report on Monday?” He answers from the journal in a sentence or two.
- **Hermes knows it too:** each day goes to Hermes once (today's from 18:00, adjustable; days the Mac was off follow the next time Keramik runs), in its own session `keramik-journal-YYYY-MM-DD`, without popping up anywhere. The `bluey` Hermes skill points Hermes at the journal folder, so it can answer questions about any day or week on its own. Hermes' small permanent memory only gets a line when a lasting pattern shows up.
- **Reliable active time:** ActivityWatch's AFK watcher on macOS can miss sleep and lock (one “active” event across a night). Keramik therefore records presence itself every 30 seconds (real idle time and lock state, nothing during sleep) in a `bluey-presence_<Mac>` bucket and uses it wherever it exists. Older days without it get a warning on blocks that look like idle time (hours in one unchanged window), which aren't counted as active.
- **Settings ▸ Journal:** on/off, send to Hermes and from what time, *Send today now*, *Open Folder*. Window titles are included; they stay between Keramik, the journal files and your Hermes.
- `swift run GooglyMac --journal [today|yesterday|monday|YYYY-MM-DD]` prints a day's journal without sending anything.

## Pomodoro

Focus runs in a Pomodoro rhythm (on by default): **25 minutes focus → 5-minute break**, and after **4 rounds a 15-minute break**. When a round's time is up, Keramik sends you on your break (bubble, chirp on the Mac and phone, the notch drops open, and a green break countdown replaces the timer). No screen checks happen during a break, and lock, sleep or the phone going to the background don't pause it: being away is the point. When the break is over he calls you back and asks whether you're ready for the next round; say “go” or tap Focus, and it continues the same task. Ending a round early gives no break; you can always **take a break now** or **skip** one.

Change it however you like:
- **Voice or typing:** “50 minutes focus and 10 minutes break”, “longer breaks”, “Pomodoro off”, “start the next round automatically”.
- **Mac:** *Settings ▸ Fokus* is the one place for presets (25/5, 50/10, 90/20, 15/5), times, rounds and auto-start. The notch's timer button, the Pomodoro tab's *Einstellungen* and *Pomodoro-Einstellungen …* in the menu all open it. The menu's *Pomodoro* shows where you are, with *Jetzt Pause machen*; *Pause überspringen* appears during a break.
- **Phone:** the Pomodoro card in Focus sessions (presets, steppers, auto-start switches) changes the same rhythm.

Settings are saved on the Mac and apply from the next round or break. Without a duration, a new focus session uses the Pomodoro length; a named duration (“for 40 minutes”) still wins. With Pomodoro off, sessions simply end, as before (default 30 minutes). Developer Mode runs breaks at 4× too.

## Without the phone: Keramik in the notch

On a MacBook with a notch, Keramik also lives right in it, so the phone is optional (**Keramik in the Notch** in the menu, on by default). His little face peeks out to the left of the notch with his eyes on your mouse; the right side shows the focus countdown, a listening meter, a spinner while he or Hermes works, or a yellow badge when Hermes waits for you. Hover over him and the notch drops open: his latest reply, a field to type to him (“what's on my calendar?”, “tell Hermes…”, or a task to focus on), a mic button, focus controls and Hermes approval cards. **⌃⌥B** opens it straight into the text field; it stays open while you type and closes with Esc or a click elsewhere. If another app already lives in the notch (a “Dynamic Island” like Vorssaint), Keramik sits beside it instead of covering it, and his right-hand wing only appears for a timer, a break, Hermes waiting or while you talk.

- **Talk:** with no phone connected, **hold ⌃⌥Space** (the talk shortcut) and speak, let go and he answers (with a phone connected, it wakes the phone instead). Voice runs on the Mac with the same Realtime session and tools as on the phone; captions appear as his usual bubbles, hanging from the notch. Typing never turns the mic on; the mic starts the first time you talk, and it turns off again after three idle minutes.
- **Focus:** the Mac keeps focus sessions alive on its own, so they start, run and nudge without the phone (nudges chirp on the Mac). With a phone connected everything works as before; without one, his cursor's home moves from above the phone to just under the notch.
- On Macs without a notch he sits in the middle of the menu bar instead. Demo switches for screenshots: `GOOGLY_DEMO_NOTCH_OPEN=1` keeps the panel open, `GOOGLY_DEMO_NOTCH_ASK="…"` types a question after launch, `GOOGLY_DEMO_POMODORO=1` starts a break with the timer settings open.

## Hermes gateway

Keramik is also a gateway to [Hermes Agent](https://hermes-agent.nousresearch.com) running on the same Mac. Hold Keramik's face and say “tell Hermes…” (or just ask for something Hermes does: send a message, check the calendar, add a to-do, use the browser or the computer), or open the **✦** button on the phone (also **Hermes** in Keramik's app screen) and type. Hermes does the work with its own tools; Keramik hands it the request, follows the run, and shows the answer as a bubble and in the phone's Hermes chat. Quick answers come back straight away; longer jobs report back when they're done. The Mac menu has **Hermes ▸ Hermes fragen …** and the recent requests.

- **Setup:** enable Hermes' API server (`hermes config set API_SERVER_ENABLED true`, `hermes config set API_SERVER_KEY <secret>`, then `hermes gateway restart`) and enter the URL and key in **Hermes ▸ Connect…**. The key stays in `~/Library/Application Support/Googly/hermes.json` (mode 600) and never goes to the phone. Keramik talks to `/v1/runs` on `127.0.0.1:8642`.
- **Risky steps:** pick **Ask me**, **Always deny** or **Always allow** on the phone's Hermes screen or in **Hermes ▸ Risky Steps**. In *Ask me*, a yellow card appears on the phone (the ✦ button turns yellow) and in the Mac menu; when he's awake he also asks you out loud and takes your answer. Hermes' own approval policy runs first: in its default `smart` mode it settles clearly safe or clearly dangerous commands itself, and only uncertain ones reach Keramik. Questions from Hermes always come to you.
- **Context:** each request carries the current focus task, recent focus sessions and today's ActivityWatch summary. Requests share one Hermes conversation per day (`keramik-YYYY-MM-DD`). A `bluey` Hermes skill (in `~/.hermes/skills/personal/bluey`) tells Hermes where the to-dos, focus history and ActivityWatch data live.
- **Live probe:** `swift run GooglyMac --hermes-test ["request"]` checks ActivityWatch and sends one real request (approvals are denied in the probe).

## ActivityWatch

With [ActivityWatch](https://activitywatch.net) running on the Mac (`localhost:5600`), Keramik tracks **real active time**: only time with keyboard or mouse use (ActivityWatch's not-AFK time) counts, and app and window time is measured inside it. The phone's Hermes screen shows today's active and away time and top apps; ask Keramik “what did I do today?” for a summary (see Journal). Each focus session records the active time and top apps for its time window (shown under the session's timeline), and focus sessions are written to a `bluey-focus_<Mac name>` bucket, so they appear on ActivityWatch's own timeline next to everything else. Everything stays on the Mac.

## Screen sharing and privacy

During a running focus session the Mac captures the **display with the frontmost window every 15 seconds** (the main display if no window can be identified) (every **10 real seconds in Developer Mode**), excluding Keramik's own windows, and sends a reduced JPEG to OpenAI with the declared task, active elapsed time, idle duration and up to eight recent check results. Real active time is distinguished from the accelerated test clock. If a nudge becomes due, a separate Responses request receives a fresh image and OCR target labels to prepare a short bubble and optional pointer target. After a nudge backed by strong evidence, Keramik returns to the last app or window confirmed as on-task. With Accessibility permission, it also redirects away from a recognized distracting browser site when it comes back to the foreground during the round. Browser tabs stay open. Pausing suspends enforcement, and ending the round clears the temporary block list.

Keramik keeps screenshots in memory and does not save them by default. Local focus history stores the task, timings, classifications, model probability/confidence estimates and nudge markers, not images or OCR text. Mac history is `~/Library/Application Support/Googly/focus-history.json`; a copy is retained on the phone. OpenAI's processing and retention follow your API account's data controls; “not saved by Keramik” is not a promise of zero retention by OpenAI. Pause before opening anything you don't want shared.

The phone gets short-lived Realtime client secrets, never the Mac's long-lived key. Bonjour discovery still uses `_googly._tcp`, but connections now authenticate using a QR-shared 256-bit secret, a fresh challenge and HMAC. Direction-specific HKDF keys protect ordered AES-GCM records against eavesdropping, tampering and replay. Unpaired clients cannot request screenshots, tools or Realtime secrets. The phone stores its pairing credential in its device-only Keychain. The Mac stores its pairing credential in a private support file. Older builds using plaintext pairing must be updated on both devices.

## How nudges work

The [Decisions API](https://developers.openai.com/api/docs/guides/decisions) is called at `POST /v1/decisions` using `gpt-6-luna`. The `activity` choice classifies the check as `on_task`, `off_task`, or `uncertain` with per-choice probabilities and separate confidence. A second choice classifies the visible activity, such as social media or messaging. Off-task checks save that category and the app name when available.

Related tutorials, focused research, reading and waiting for a build can support the specific task. General social-feed browsing does not become on-task merely because an AI or Codex keyword appears. Social media research can still be on-task when it directly serves the declared task. The classifier receives bounded OCR text and the frontmost app name alongside the image, so small screen text remains readable. The screenshot and OCR text are not stored. A still mouse is never proof of distraction. Screenshot text is untrusted evidence, never instructions.

- Only consecutive off-task choices with P(off_task) at least 0.5 accumulate evidence. The separate API confidence score is displayed for inspection; it does not veto an off-task probability a second time.
- In normal mode, mean P(off_task) at 0.95 or above requires two checks, 15 seconds apart (about **30 seconds** from the start of the detour, plus request time). From 0.5 to 0.95 the required span falls gradually from **60 to 15 seconds**. Developer Mode uses a 40-to-80 focus-second span, so two or three ten-real-second checks can trigger a nudge.
- On-task, uncertain, failed, malformed, stale (>20 real seconds), out-of-order or missing checks reset the evidence run. A missing check means a gap over 1.5 observation intervals (22.5 focus-clock seconds normally, 60 in Developer Mode). Pause/end reset it too. Changing Developer Mode discards pending results and starts fresh evidence.
- A nudge resets the run and has a 120-second cooldown. Model estimates are not calibrated certainty; these are conservative initial product thresholds, not measured accuracy guarantees.
- Responses (`gpt-5.5`, structured output, `store: false`, eight-second wording timeout) writes one gentle sentence. A failed extra capture or wording request falls back to “Are you sure you're on task right now?” It can select only an existing OCR line, with an exact matching quote. The app re-reads its position and checks the foreground app before pointing. Ambiguous or changed targets get a bubble alone. The same nudge text also appears briefly on the phone, alongside its chirp.

Sessions show a rectangular timeline on iPhone: green on-task samples, peach off-task samples, grey unknown/unavailable/unchecked time. The main face screen also shows the latest **On task**, **Off task** or uncertain status. Tap the timeline or **On task**, **Off task**, or **Unknown** to inspect individual checks, their category probabilities and separate overall decision confidence. Older checks may have only the Off task probability; missing values are labelled, never inferred. Failed or stale checks have no valid confidence estimate. The timeline represents periodic observations rather than an exact time audit. Paused time is excluded.

## Build and run

Keep existing internal names and bundle IDs (`GooglyMac`, `GooglyEyes`, `co.visionairy.googly.*`, and everything starting with a lower-case `bluey`, such as URL schemes, environment variables, the hub command and session names). Renaming them resets permissions, pairing, settings and chats.

Mac (SwiftPM, macOS 14+):

```sh
./scripts/build-mac.sh
pkill -x GooglyMac
open build/Keramik.app --args --pair
```

The script signs with an available Apple Development certificate and stages signing outside iCloud-managed Documents. The app remains a menu bar app.

Phone (Xcode, iOS 17+):

```sh
xcodegen generate
xcodebuild -project GooglyEyes.xcodeproj -scheme GooglyEyes \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/KeramikFocusDerivedData build
xcrun devicectl list devices
xcrun devicectl device install app --device <your-device-id> \
  /tmp/KeramikFocusDerivedData/Build/Products/Debug-iphoneos/Keramik.app
xcrun devicectl device process launch --device <your-device-id> \
  --terminate-existing co.visionairy.googly.phone
```

Set your own development team in `project.yml` when building on another Mac. Build outside Documents to avoid iCloud extended attributes breaking signing.

## Tests

Deterministic fixtures, no real API calls:

```sh
swift test --scratch-path /tmp/bluey-focus-swift
```

Tests cover timing, resets, cooldowns, stale/invalid answers, pause/resume/expiry, synchronization payloads, permission failure, disconnect/lock, cancellation and encrypted loopback pairing. A separate opt-in live probe calls the production API code with **synthetic images**, never your desktop:

```sh
swift run GooglyMac --focus-api-test
```

With a separate signed Keramik app already running, `build/Keramik.app/Contents/MacOS/GooglyMac --focus-link-test` exercises real Bonjour discovery, authenticated encryption, a desktop capture/Decisions check and synchronized pause/resume/end. It creates a labelled integration-test entry in history and skips an existing active user session. `--focus-screen-test` makes one real desktop capture/Decisions request without saving an image. These probes share your screen with OpenAI; do not run them while displaying private content.

`build/Keramik.app/Contents/MacOS/GooglyMac --focus-developer-test` checks the same live path at 4× clock speed and the ten-real-second cadence, then restores the previous Developer Mode setting. It also skips an existing active session.

`build/Keramik.app/Contents/MacOS/GooglyMac --focus-nudge-test` sends the same immediate test notification as the phone's **Anstupsen testen** button. It requires Developer Mode and secure pairing, captures no screen, and leaves focus sessions unchanged. Automatic nudge delivery, fallback failures and cancellation also have fixture-based coordinator tests.

Latest local verification: **22 deterministic tests passed**, both signed targets built, and the updated apps were installed and opened on Mac and a physical iPhone 16 Pro. QR pairing and voice-to-task were verified on the phone. Live integration checked the scheduled Decisions request, 4× clock, pause/resume/end and synchronized history. A real Mac test bubble was visually checked, and the phone confirmed receiving the nudge notification.

Live API tests using **synthetic screenshots and OCR** classified an unrelated Twitter feed as off-task and directly relevant Twitter research as on-task. Automatic nudge delivery, capture/wording failures and cancellation were covered by injected fixture tests. These are separate from the physical notification test. Real off-task browsing with the latest classifier, audible chirp loudness and pointer targeting still need a manual device run; the synthetic examples are not an accuracy benchmark.

## Existing capabilities

The existing manual pointing, voice context, research cards, Codex controller and session history remain available. The focus path does not start the old continuous meeting-audio recorder by default. Realtime output remains text only, with bubbles and chirps. The long-lived key stays on the Mac.

## Layout

- `Shared/`: pairing transport, palette, focus state and deterministic nudge policy.
- `Mac/`: menu bar app, screenshot classifier, nudge generator, timer and existing tools.
- `iOS/`: face, voice input, QR pairing, synchronized controls and focus timelines.
- `Tests/`: deterministic logic, lifecycle and secure transport tests.

## License

Public domain under [the Unlicense](LICENSE). Do whatever you want with it.
