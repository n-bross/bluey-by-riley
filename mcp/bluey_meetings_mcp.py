#!/usr/bin/env python3
"""Read-only MCP server over stdio for Keramik's live and stored meetings.

Uses Python 3.9+ standard library only.
Prefers Keramik's local HTTP API (http://127.0.0.1:<port>) and falls back to
reading stored meeting folders from the notes folder in ~/Documents when Keramik is
not running or unreachable.
"""

from __future__ import annotations

import datetime as dt
import json
import os
from pathlib import Path
import re
import socket
import sys
import time
from typing import Any, Dict, List, Optional, Tuple
import urllib.error
import urllib.parse
import urllib.request


SERVER_NAME = "bluey-meetings"
SERVER_VERSION = "1.0.0"
SUPPORTED_PROTOCOL_VERSIONS = ("2025-06-18", "2025-03-26", "2024-11-05")
DEFAULT_PROTOCOL_VERSION = "2025-06-18"

DEFAULT_HTTP_PORT = 4777
HTTP_TIMEOUT_SECONDS = 3.0
APPLE_REFERENCE_EPOCH = 978307200  # 2001-01-01T00:00:00Z in Unix seconds

SKIP_FOLDER_NAMES = frozenset({"Notizen", "Nachrichten", "Aufgaben"})

SERVER_INSTRUCTIONS = (
    "Read-only MCP server for Keramik's live meeting transcript and stored meetings. "
    "Use get_meeting_status to check if Keramik is running and recording, "
    "get_live_transcript for the active meeting transcript, "
    "list_meetings to list or search stored meetings, and read_meeting to read "
    "a meeting's transcript, notes, and tasks. This server is strictly read-only "
    "and cannot modify or delete any data."
)

TOOL_DEFINITIONS: List[Dict[str, Any]] = [
    {
        "name": "get_meeting_status",
        "description": (
            "Prüft, ob Keramik läuft, ob gerade ein Meeting aufgenommen wird und liefert "
            "Infos zum aktiven (oder im Datei-Fallback zum letzten) Meeting."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "get_live_transcript",
        "description": (
            "Liefert das Live-Transkript des aktuell laufenden Meetings. Läuft gerade "
            "keine Aufnahme, wird dies gemeldet und die ID des letzten Meetings "
            "zurückgegeben, damit read_meeting aufgerufen werden kann."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "since_seconds": {
                    "type": "number",
                    "minimum": 0,
                    "description": "Optional: nur Segmente aus den letzten N Sekunden.",
                },
                "last_n_segments": {
                    "type": "integer",
                    "minimum": 1,
                    "description": "Optional: nur die letzten N Transkript-Segmente.",
                },
                "format": {
                    "type": "string",
                    "enum": ["text", "json"],
                    "default": "text",
                    "description": "Ausgabeformat: 'text' (Standard) oder 'json'.",
                },
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "list_meetings",
        "description": (
            "Listet gespeicherte Keramik-Meetings (neueste zuerst) auf und unterstützt "
            "optional eine Groß-/Kleinschreibung-unabhängige Suche in Titel, Notizen "
            "und Transkript."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 200,
                    "default": 20,
                    "description": "Maximale Anzahl zurückgegebener Meetings (Standard 20, max. 200).",
                },
                "query": {
                    "type": "string",
                    "description": "Optional: Suchbegriff (case-insensitive) für Titel, Notizen und Transkript.",
                },
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "read_meeting",
        "description": (
            "Liest ein vollständiges Meeting inkl. Transkript sowie optional Notizen "
            "und Aufgaben anhand der vollständigen UUID oder des 8-stelligen Präfixes."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {
                    "type": "string",
                    "minLength": 1,
                    "description": "Vollständige Meeting-UUID oder 8-stelliges Präfix.",
                },
                "include_notes": {
                    "type": "boolean",
                    "default": True,
                    "description": "Manuelle Notizen einbeziehen (Standard: true).",
                },
                "include_tasks": {
                    "type": "boolean",
                    "default": True,
                    "description": "Aufgaben einbeziehen (Standard: true).",
                },
                "format": {
                    "type": "string",
                    "enum": ["text", "json"],
                    "default": "text",
                    "description": "Ausgabeformat: 'text' (Standard) oder 'json'.",
                },
            },
            "required": ["id"],
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
]


def log(message: str) -> None:
    """Log diagnostic messages strictly to stderr (never stdout)."""
    try:
        sys.stderr.write(f"[bluey-meetings-mcp] {message}\n")
        sys.stderr.flush()
    except OSError:
        pass


class KeramikUnreachableError(Exception):
    """Raised when Keramik's local HTTP API cannot be reached."""


class KeramikAPIError(Exception):
    """Raised when Keramik's local HTTP API responds with an HTTP error."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


class ToolInputError(Exception):
    """Raised for invalid tool arguments or domain errors returned via isError."""


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def apple_to_unix(value: Any) -> Optional[float]:
    """Convert an Apple reference-date timestamp (seconds since 2001-01-01Z) to Unix seconds."""
    if _is_number(value):
        return float(value) + APPLE_REFERENCE_EPOCH
    if isinstance(value, str):
        parsed = parse_iso_datetime(value)
        if parsed is not None:
            return parsed.timestamp()
    return None


def unix_to_iso(unix_ts: Optional[float]) -> Optional[str]:
    """Format a Unix timestamp as an ISO 8601 UTC string."""
    if unix_ts is None:
        return None
    d = dt.datetime.fromtimestamp(unix_ts, tz=dt.timezone.utc)
    if d.microsecond == 0:
        return d.strftime("%Y-%m-%dT%H:%M:%SZ")
    return d.isoformat().replace("+00:00", "Z")


def parse_iso_datetime(value: Any) -> Optional[dt.datetime]:
    """Parse an ISO 8601 timestamp string (Python 3.9+ compatible with trailing Z)."""
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    if text.endswith("Z") or text.endswith("z"):
        text = text[:-1] + "+00:00"
    try:
        return dt.datetime.fromisoformat(text)
    except ValueError:
        return None


def format_offset(offset_seconds: float) -> str:
    """Format an offset in seconds from meeting start as +MM:SS."""
    total = max(0, int(round(offset_seconds)))
    minutes, seconds = divmod(total, 60)
    return f"+{minutes:02d}:{seconds:02d}"


def format_duration_human(seconds: Any) -> str:
    """Format a duration in seconds into a compact human-readable string."""
    if not _is_number(seconds) or seconds < 0:
        return "0s"
    total = int(round(float(seconds)))
    hours, rem = divmod(total, 3600)
    minutes, secs = divmod(rem, 60)
    if hours > 0:
        return f"{hours}h {minutes:02d}m {secs:02d}s"
    if minutes > 0:
        return f"{minutes}m {secs:02d}s"
    return f"{secs}s"


def format_segment_line(
    segment: Dict[str, Any],
    meeting_started: Optional[dt.datetime] = None,
) -> str:
    """Format one transcript segment as `[HH:MM:SS +MM:SS] Speaker: text`."""
    seg_dt = parse_iso_datetime(segment.get("time"))
    if seg_dt is not None:
        local_dt = seg_dt.astimezone() if seg_dt.tzinfo is not None else seg_dt
        clock = local_dt.strftime("%H:%M:%S")
    else:
        clock = "--:--:--"

    raw_offset = segment.get("offsetSeconds")
    if _is_number(raw_offset):
        offset_seconds = float(raw_offset)
    elif seg_dt is not None and meeting_started is not None:
        offset_seconds = (seg_dt - meeting_started).total_seconds()
    else:
        offset_seconds = 0.0

    speaker = str(segment.get("speaker") or "Unbekannt").strip() or "Unbekannt"
    raw_text = str(segment.get("text") or "")
    clean_text = re.sub(r"\s+", " ", raw_text).strip()
    return f"[{clock} {format_offset(offset_seconds)}] {speaker}: {clean_text}"


def format_transcript_text(
    segments: List[Dict[str, Any]],
    meeting: Optional[Dict[str, Any]] = None,
) -> str:
    """Format a list of segments as newline-delimited transcript lines."""
    meeting_started = (
        parse_iso_datetime(meeting.get("started"))
        if isinstance(meeting, dict)
        else None
    )
    lines = [format_segment_line(seg, meeting_started) for seg in segments]
    return "\n".join(lines)


def _googly_support_dir() -> Path:
    return Path.home() / "Library" / "Application Support" / "Googly"


def resolve_base_url() -> str:
    """Determine Keramik's base URL from BLUEY_URL or web-port file (fallback 4777)."""
    env_url = os.environ.get("BLUEY_URL", "").strip()
    if env_url:
        return env_url.rstrip("/")

    port = DEFAULT_HTTP_PORT
    port_file = _googly_support_dir() / "web-port"
    try:
        raw = port_file.read_text(encoding="utf-8").strip()
        if raw:
            parsed_port = int(raw)
            if 1 <= parsed_port <= 65535:
                port = parsed_port
    except (OSError, ValueError):
        pass
    return f"http://127.0.0.1:{port}"


def _is_loopback_host(hostname: Optional[str]) -> bool:
    return hostname in ("127.0.0.1", "localhost", "::1")


def resolve_token(base_url: Optional[str] = None) -> Optional[str]:
    """Read Keramik auth token from BLUEY_TOKEN or web-token file. Never log this value.

    The on-disk token only ever goes to a loopback Keramik. A remote base URL
    needs an explicit BLUEY_TOKEN (and HTTPS, enforced by the client).
    """
    if "BLUEY_TOKEN" in os.environ:
        token = os.environ["BLUEY_TOKEN"].strip()
        return token or None

    if base_url is not None and not _is_loopback_host(urllib.parse.urlparse(base_url).hostname):
        return None

    token_file = _googly_support_dir() / "web-token"
    try:
        token = token_file.read_text(encoding="utf-8").strip()
        return token or None
    except OSError:
        return None


def resolve_notes_dir() -> Path:
    """Determine the notes directory from BLUEY_NOTES_DIR or default location."""
    env_dir = os.environ.get("BLUEY_NOTES_DIR", "").strip()
    if env_dir:
        return Path(env_dir).expanduser()
    documents = Path.home() / "Documents"
    before_rename = documents / "Bluey Notes"
    return before_rename if before_rename.exists() else documents / "Keramik Notizen"


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse redirects so the bearer token never follows them to another origin."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # type: ignore[override]
        return None


class KeramikHTTPClient:
    """Minimal read-only HTTP client for Keramik's local API."""

    def __init__(
        self,
        base_url: Optional[str] = None,
        token: Optional[str] = None,
        timeout: float = HTTP_TIMEOUT_SECONDS,
    ) -> None:
        self._explicit_base_url = base_url
        self._explicit_token = token
        self.timeout = timeout
        self._opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), _NoRedirectHandler()
        )

    def _current_base_url(self) -> str:
        if self._explicit_base_url is not None:
            return self._explicit_base_url.rstrip("/")
        return resolve_base_url()

    def _current_token(self, base_url: str) -> Optional[str]:
        if self._explicit_token is not None:
            return self._explicit_token.strip() or None
        return resolve_token(base_url)

    def get_json(
        self,
        path: str,
        params: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        base_url = self._current_base_url()
        parsed = urllib.parse.urlparse(base_url)
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        if parsed.hostname in ("127.0.0.1", "localhost"):
            host_header = f"127.0.0.1:{port}"
        else:
            host_header = parsed.netloc or f"127.0.0.1:{port}"

        url = f"{base_url}{path}"
        if params:
            filtered = {k: v for k, v in params.items() if v is not None}
            if filtered:
                url = f"{url}?{urllib.parse.urlencode(filtered)}"

        headers: Dict[str, str] = {
            "Accept": "application/json",
            "Host": host_header,
        }
        token = self._current_token(base_url)
        if token and not _is_loopback_host(parsed.hostname) and parsed.scheme != "https":
            raise KeramikUnreachableError(
                "Entfernte BLUEY_URL ohne HTTPS: Token wird nicht unverschlüsselt gesendet."
            )
        if token:
            headers["Authorization"] = f"Bearer {token}"

        request = urllib.request.Request(url, headers=headers, method="GET")
        try:
            with self._opener.open(request, timeout=self.timeout) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as exc:
            body_text = ""
            try:
                body_text = exc.read().decode("utf-8", errors="replace").strip()
            except OSError:
                pass
            finally:
                try:
                    exc.close()
                except OSError:
                    pass
            raise KeramikAPIError(exc.code, body_text or exc.reason or f"HTTP {exc.code}") from exc
        except (urllib.error.URLError, TimeoutError, socket.timeout, OSError) as exc:
            raise KeramikUnreachableError(f"Keramik HTTP nicht erreichbar: {exc}") from exc

        try:
            data = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise KeramikAPIError(502, f"Ungültige JSON-Antwort von Keramik: {exc}") from exc

        if not isinstance(data, dict):
            raise KeramikAPIError(502, "Unerwartetes Antwortformat von Keramik (kein JSON-Objekt).")
        return data


def _speaker_for_source(source: Any) -> str:
    if source == "microphone":
        return "Du (Mikrofon)"
    if source == "system":
        return "Call (Mac-Audio)"
    if isinstance(source, str) and source.strip():
        return source.strip()
    return "Unbekannt"


def _compute_duration_seconds(
    raw: Dict[str, Any],
    started_unix: Optional[float],
    ended_unix: Optional[float],
    now_unix: Optional[float] = None,
) -> float:
    intervals = raw.get("trackedIntervals")
    if isinstance(intervals, list) and intervals:
        now = time.time() if now_unix is None else now_unix
        total = 0.0
        has_valid = False
        for item in intervals:
            if not isinstance(item, dict):
                continue
            start_ts = apple_to_unix(item.get("start"))
            if start_ts is None:
                continue
            has_valid = True
            end_ts = apple_to_unix(item.get("end"))
            effective_end = now if end_ts is None else end_ts
            if effective_end > start_ts:
                total += effective_end - start_ts
        if has_valid:
            return round(total, 3)

    if started_unix is not None and ended_unix is not None:
        return round(max(0.0, ended_unix - started_unix), 3)
    return 0.0


def _resolve_title(
    raw: Dict[str, Any],
    started_unix: Optional[float],
) -> str:
    title = raw.get("title")
    if isinstance(title, str) and title.strip():
        return title.strip()

    capture_target = raw.get("captureTargetName")
    if isinstance(capture_target, str) and capture_target.strip():
        return capture_target.strip()

    if started_unix is not None:
        local_dt = dt.datetime.fromtimestamp(started_unix, tz=dt.timezone.utc).astimezone()
        return f"Meeting · {local_dt.strftime('%d.%m.%Y %H:%M')}"
    return "Meeting"


def _load_meeting_from_folder(
    folder: Path,
    now_unix: Optional[float] = None,
) -> Optional[Dict[str, Any]]:
    json_path = folder / "mac-call.json"
    if not json_path.is_file():
        return None
    try:
        raw = json.loads(json_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        log(f"Überspringe ungültige Datei {json_path}: {exc}")
        return None

    if not isinstance(raw, dict):
        return None

    raw_id = raw.get("id")
    meeting_id = str(raw_id).strip() if isinstance(raw_id, str) and raw_id.strip() else folder.name
    short_id = meeting_id[:8].lower()

    started_unix = apple_to_unix(raw.get("started"))
    ended_unix = apple_to_unix(raw.get("ended"))
    if started_unix is None:
        try:
            started_unix = json_path.stat().st_mtime
        except OSError:
            started_unix = None

    title = _resolve_title(raw, started_unix)
    duration_seconds = _compute_duration_seconds(raw, started_unix, ended_unix, now_unix=now_unix)

    audio_dir = (folder / "audio").resolve()
    raw_clips = raw.get("clips")
    clip_records: List[Tuple[float, int, Dict[str, Any]]] = []
    if isinstance(raw_clips, list):
        for idx, clip in enumerate(raw_clips):
            if not isinstance(clip, dict):
                continue
            transcript = clip.get("transcript")
            if not isinstance(transcript, str) or not transcript.strip():
                continue
            clip_unix = apple_to_unix(clip.get("started"))
            sort_ts = clip_unix if clip_unix is not None else (started_unix or 0.0)
            source = clip.get("source")
            source_str = str(source).strip() if isinstance(source, str) and source.strip() else "unknown"
            filename = clip.get("filename")
            audio_file = (
                str(audio_dir / filename.strip())
                if isinstance(filename, str) and filename.strip()
                else None
            )
            offset_seconds = (
                max(0.0, round(clip_unix - started_unix, 3))
                if clip_unix is not None and started_unix is not None
                else 0.0
            )
            segment = {
                "time": unix_to_iso(clip_unix),
                "offsetSeconds": offset_seconds,
                "speaker": _speaker_for_source(source_str),
                "source": source_str,
                "text": transcript.strip(),
                "audioFile": audio_file,
            }
            clip_records.append((sort_ts, idx, segment))

    clip_records.sort(key=lambda item: (item[0], item[1]))
    segments = [item[2] for item in clip_records]

    raw_notes = raw.get("manualNotes")
    notes = raw_notes if isinstance(raw_notes, str) else ""

    raw_tasks = raw.get("tasks")
    tasks: List[Dict[str, Any]] = []
    if isinstance(raw_tasks, list):
        for task in raw_tasks:
            if not isinstance(task, dict):
                continue
            tasks.append(
                {
                    "title": str(task.get("title") or ""),
                    "details": str(task.get("details") or ""),
                    "done": bool(task.get("done", False)),
                }
            )

    meeting = {
        "id": meeting_id,
        "shortId": short_id,
        "title": title,
        "started": unix_to_iso(started_unix),
        "ended": unix_to_iso(ended_unix),
        "durationSeconds": duration_seconds,
        "recording": False,
        "segmentCount": len(segments),
        "taskCount": len(tasks),
        "folder": str(folder.resolve()),
        "audioFolder": str(audio_dir),
    }

    return {
        "meeting": meeting,
        "segments": segments,
        "notes": notes,
        "tasks": tasks,
        "_started_unix": started_unix if started_unix is not None else -1.0,
        "_capture_target": str(raw.get("captureTargetName") or ""),
        "_folder_name": folder.name,
    }


class KeramikFileStore:
    """Fallback reader for Keramik's stored meeting directories on disk."""

    def __init__(self, notes_dir: Optional[Path] = None) -> None:
        self._explicit_dir = notes_dir

    def _root(self) -> Path:
        if self._explicit_dir is not None:
            return self._explicit_dir
        return resolve_notes_dir()

    def load_all(self) -> List[Dict[str, Any]]:
        root = self._root()
        if not root.is_dir():
            return []

        records: List[Dict[str, Any]] = []
        try:
            entries = list(root.iterdir())
        except OSError as exc:
            log(f"Kann Verzeichnis {root} nicht lesen: {exc}")
            return []

        now_unix = time.time()
        for entry in entries:
            if not entry.is_dir():
                continue
            if entry.name in SKIP_FOLDER_NAMES or entry.name.startswith("."):
                continue
            loaded = _load_meeting_from_folder(entry, now_unix=now_unix)
            if loaded is not None:
                records.append(loaded)

        records.sort(
            key=lambda item: (item["_started_unix"], item["_folder_name"]),
            reverse=True,
        )
        return records

    def list_meetings(self, limit: int = 20, query: Optional[str] = None) -> List[Dict[str, Any]]:
        records = self.load_all()
        needle = query.strip().lower() if isinstance(query, str) and query.strip() else ""
        if needle:
            filtered: List[Dict[str, Any]] = []
            for rec in records:
                haystack_parts = [
                    rec["meeting"]["title"],
                    rec["_capture_target"],
                    rec["notes"],
                ]
                haystack_parts.extend(seg["text"] for seg in rec["segments"])
                if needle in "\n".join(haystack_parts).lower():
                    filtered.append(rec)
            records = filtered
        return [rec["meeting"] for rec in records[:limit]]

    def find_meeting(self, meeting_id: str) -> Tuple[Optional[Dict[str, Any]], List[Dict[str, Any]]]:
        needle = meeting_id.strip().lower()
        records = self.load_all()

        for rec in records:
            if rec["meeting"]["id"].lower() == needle:
                return rec, []

        matches = [
            rec
            for rec in records
            if rec["meeting"]["id"].lower().startswith(needle)
            or rec["meeting"]["shortId"].lower() == needle
        ]
        if len(matches) == 1:
            return matches[0], []
        if len(matches) > 1:
            return None, matches
        return None, []


class KeramikMeetingsService:
    """Implements the four read-only Keramik MCP tools with HTTP + file fallback."""

    def __init__(
        self,
        http_client: Optional[KeramikHTTPClient] = None,
        file_store: Optional[KeramikFileStore] = None,
    ) -> None:
        self.http = http_client or KeramikHTTPClient()
        self.files = file_store or KeramikFileStore()

    def _handle_api_error(self, exc: KeramikAPIError, context: str) -> ToolInputError:
        if exc.status in (401, 403):
            return ToolInputError(
                f"Authentifizierung bei Keramik fehlgeschlagen (HTTP {exc.status}). "
                "Bitte prüfe das Token in ~/Library/Application Support/Googly/web-token "
                "oder die Umgebungsvariable BLUEY_TOKEN."
            )
        return ToolInputError(f"Fehler beim Abruf von Keramik ({context}, HTTP {exc.status}): {exc.message}")

    def get_meeting_status(self, arguments: Dict[str, Any]) -> Tuple[str, Dict[str, Any]]:
        try:
            data = self.http.get_json("/api/meetings/status")
            structured: Dict[str, Any] = {
                "source": "bluey",
                "running": bool(data.get("running", True)),
                "recording": bool(data.get("recording", False)),
                "transcribing": bool(data.get("transcribing", False)),
                "engine": data.get("engine"),
                "error": data.get("error"),
                "meeting": data.get("meeting"),
            }
            return json.dumps(structured, ensure_ascii=False, indent=2), structured
        except KeramikAPIError as exc:
            raise self._handle_api_error(exc, "Status") from exc
        except KeramikUnreachableError:
            meetings = self.files.list_meetings(limit=1)
            latest = meetings[0] if meetings else None
            structured = {
                "source": "files",
                "running": False,
                "recording": False,
                "transcribing": False,
                "engine": None,
                "error": None,
                "meeting": latest,
                "note": (
                    "Keramik ist lokal nicht erreichbar; Status basiert auf gespeicherten "
                    "Dateien (eine laufende Aufnahme kann so nicht erkannt werden)."
                ),
            }
            return json.dumps(structured, ensure_ascii=False, indent=2), structured

    def get_live_transcript(self, arguments: Dict[str, Any]) -> Tuple[str, Dict[str, Any]]:
        since_seconds = arguments.get("since_seconds")
        if since_seconds is not None:
            if not _is_number(since_seconds) or float(since_seconds) < 0:
                raise ToolInputError("Der Parameter 'since_seconds' muss eine Zahl >= 0 sein.")
            since_seconds = float(since_seconds)

        last_n_segments = arguments.get("last_n_segments")
        if last_n_segments is not None:
            if not _is_int(last_n_segments) or last_n_segments < 1:
                raise ToolInputError("Der Parameter 'last_n_segments' muss eine ganze Zahl >= 1 sein.")

        fmt = arguments.get("format", "text")
        if fmt not in ("text", "json"):
            raise ToolInputError("Der Parameter 'format' muss 'text' oder 'json' sein.")

        params: Dict[str, Any] = {}
        if since_seconds is not None:
            params["since_seconds"] = since_seconds
        if last_n_segments is not None:
            params["last_n_segments"] = last_n_segments

        try:
            data = self.http.get_json("/api/meetings/live", params=params)
            recording = bool(data.get("recording", False))
            meeting = data.get("meeting")
            segments = data.get("segments")
            if not isinstance(segments, list):
                segments = []

            if not recording:
                latest_meeting = meeting if isinstance(meeting, dict) else None
                if latest_meeting is None:
                    try:
                        listing = self.http.get_json("/api/meetings", params={"limit": 1})
                        items = listing.get("meetings")
                        if isinstance(items, list) and items:
                            latest_meeting = items[0]
                    except (KeramikUnreachableError, KeramikAPIError):
                        pass

                latest_id = latest_meeting.get("id") if isinstance(latest_meeting, dict) else None
                latest_short_id = latest_meeting.get("shortId") if isinstance(latest_meeting, dict) else None
                latest_title = latest_meeting.get("title") if isinstance(latest_meeting, dict) else None

                if latest_id:
                    msg = (
                        f"Aktuell wird kein Meeting aufgenommen. Das letzte gespeicherte Meeting ist "
                        f"„{latest_title or latest_id}“ (ID: {latest_id}, Kurz-ID: {latest_short_id or latest_id[:8].lower()}). "
                        f"Rufe read_meeting mit id=\"{latest_id}\" auf, um es zu lesen."
                    )
                else:
                    msg = "Aktuell wird kein Meeting aufgenommen und es sind keine gespeicherten Meetings vorhanden."

                structured: Dict[str, Any] = {
                    "source": "bluey",
                    "recording": False,
                    "meeting": None,
                    "latestMeeting": latest_meeting,
                    "latestMeetingId": latest_id,
                    "segments": [],
                    "message": msg,
                }
                text = json.dumps(structured, ensure_ascii=False, indent=2) if fmt == "json" else msg
                return text, structured

            transcript_text = format_transcript_text(segments, meeting=meeting)
            structured = {
                "source": "bluey",
                "recording": True,
                "meeting": meeting,
                "segments": segments,
                "transcriptText": transcript_text,
            }
            if fmt == "json":
                return json.dumps(structured, ensure_ascii=False, indent=2), structured

            title = meeting.get("title", "Aktives Meeting") if isinstance(meeting, dict) else "Aktives Meeting"
            meeting_id = meeting.get("id", "") if isinstance(meeting, dict) else ""
            header = f"# Live-Transkript · {title}"
            if meeting_id:
                header += f" ({meeting_id[:8].lower()})"
            body = transcript_text if transcript_text else "_Noch keine Transkript-Segmente vorhanden._"
            return f"{header}\n\n{body}", structured

        except KeramikAPIError as exc:
            raise self._handle_api_error(exc, "Live-Transkript") from exc
        except KeramikUnreachableError:
            meetings = self.files.list_meetings(limit=1)
            latest_meeting = meetings[0] if meetings else None
            latest_id = latest_meeting["id"] if latest_meeting else None
            if latest_meeting:
                msg = (
                    "Keramik ist aktuell nicht erreichbar, daher ist kein Live-Transkript verfügbar. "
                    f"Das zuletzt gespeicherte Meeting ist „{latest_meeting['title']}“ "
                    f"(ID: {latest_meeting['id']}, Kurz-ID: {latest_meeting['shortId']}). "
                    f"Rufe read_meeting mit id=\"{latest_meeting['id']}\" auf, um es zu lesen."
                )
            else:
                msg = (
                    "Keramik ist aktuell nicht erreichbar, daher ist kein Live-Transkript verfügbar. "
                    "Es wurden auch keine gespeicherten Meetings gefunden."
                )
            structured = {
                "source": "files",
                "recording": False,
                "meeting": None,
                "latestMeeting": latest_meeting,
                "latestMeetingId": latest_id,
                "segments": [],
                "message": msg,
            }
            text = json.dumps(structured, ensure_ascii=False, indent=2) if fmt == "json" else msg
            return text, structured

    def list_meetings(self, arguments: Dict[str, Any]) -> Tuple[str, Dict[str, Any]]:
        limit = arguments.get("limit", 20)
        if not _is_int(limit) or limit < 1:
            raise ToolInputError("Der Parameter 'limit' muss eine ganze Zahl >= 1 sein.")
        limit = min(limit, 200)

        query = arguments.get("query")
        if query is not None and not isinstance(query, str):
            raise ToolInputError("Der Parameter 'query' muss eine Zeichenkette sein.")
        clean_query = query.strip() if isinstance(query, str) and query.strip() else None

        params: Dict[str, Any] = {"limit": limit}
        if clean_query is not None:
            params["query"] = clean_query

        try:
            data = self.http.get_json("/api/meetings", params=params)
            meetings = data.get("meetings")
            if not isinstance(meetings, list):
                meetings = []
            structured: Dict[str, Any] = {
                "source": "bluey",
                "count": len(meetings),
                "meetings": meetings,
            }
            return json.dumps(structured, ensure_ascii=False, indent=2), structured
        except KeramikAPIError as exc:
            raise self._handle_api_error(exc, "Meeting-Liste") from exc
        except KeramikUnreachableError:
            meetings = self.files.list_meetings(limit=limit, query=clean_query)
            structured = {
                "source": "files",
                "count": len(meetings),
                "meetings": meetings,
            }
            return json.dumps(structured, ensure_ascii=False, indent=2), structured

    def read_meeting(self, arguments: Dict[str, Any]) -> Tuple[str, Dict[str, Any]]:
        raw_id = arguments.get("id")
        if not isinstance(raw_id, str) or not raw_id.strip():
            raise ToolInputError("Der Parameter 'id' ist erforderlich und darf nicht leer sein.")
        meeting_id = raw_id.strip()
        if "/" in meeting_id or "\\" in meeting_id or ".." in meeting_id:
            raise ToolInputError("Ungültige Meeting-ID: Pfad-Trennzeichen sind nicht erlaubt.")

        include_notes = arguments.get("include_notes", True)
        if not isinstance(include_notes, bool):
            raise ToolInputError("Der Parameter 'include_notes' muss ein Boolean sein.")

        include_tasks = arguments.get("include_tasks", True)
        if not isinstance(include_tasks, bool):
            raise ToolInputError("Der Parameter 'include_tasks' muss ein Boolean sein.")

        fmt = arguments.get("format", "text")
        if fmt not in ("text", "json"):
            raise ToolInputError("Der Parameter 'format' muss 'text' oder 'json' sein.")

        source = "bluey"
        try:
            encoded_id = urllib.parse.quote(meeting_id, safe="")
            data = self.http.get_json(f"/api/meetings/{encoded_id}")
            meeting = data.get("meeting")
            if not isinstance(meeting, dict):
                raise ToolInputError(f"Ungültige Meeting-Antwort für ID '{meeting_id}'.")
            segments = data.get("segments") if isinstance(data.get("segments"), list) else []
            notes = data.get("notes") if isinstance(data.get("notes"), str) else ""
            tasks = data.get("tasks") if isinstance(data.get("tasks"), list) else []
        except KeramikAPIError as exc:
            if exc.status == 404:
                raise ToolInputError(f"Meeting mit ID '{meeting_id}' wurde nicht gefunden.") from exc
            raise self._handle_api_error(exc, f"Meeting {meeting_id}") from exc
        except KeramikUnreachableError:
            source = "files"
            found, ambiguous = self.files.find_meeting(meeting_id)
            if ambiguous:
                ids = ", ".join(rec["meeting"]["id"] for rec in ambiguous[:5])
                raise ToolInputError(
                    f"Das Präfix '{meeting_id}' ist nicht eindeutig. Passende Meetings: {ids}"
                )
            if found is None:
                raise ToolInputError(f"Meeting mit ID '{meeting_id}' wurde nicht gefunden.")
            meeting = found["meeting"]
            segments = found["segments"]
            notes = found["notes"]
            tasks = found["tasks"]

        transcript_text = format_transcript_text(segments, meeting=meeting)
        structured: Dict[str, Any] = {
            "source": source,
            "meeting": meeting,
            "segments": segments,
            "transcriptText": transcript_text,
        }
        if include_notes:
            structured["notes"] = notes
        if include_tasks:
            structured["tasks"] = tasks

        if fmt == "json":
            return json.dumps(structured, ensure_ascii=False, indent=2), structured

        lines: List[str] = [
            f"# {meeting.get('title', 'Meeting')}",
            f"- ID: {meeting.get('id', '')} ({meeting.get('shortId', '')})",
        ]
        if meeting.get("started"):
            lines.append(f"- Beginn: {meeting['started']}")
        if meeting.get("ended"):
            lines.append(f"- Ende: {meeting['ended']}")
        lines.append(f"- Dauer: {format_duration_human(meeting.get('durationSeconds'))}")
        if meeting.get("recording"):
            lines.append("- Status: Aufnahme läuft")
        lines.append(f"- Quelle: {source}")

        if include_notes:
            lines.append("")
            lines.append("## Notizen")
            clean_notes = notes.strip()
            lines.append(clean_notes if clean_notes else "_Keine Notizen vorhanden._")

        if include_tasks:
            lines.append("")
            lines.append("## Aufgaben")
            if tasks:
                for task in tasks:
                    if not isinstance(task, dict):
                        continue
                    mark = "x" if task.get("done") else " "
                    title_part = str(task.get("title") or "").strip() or "(Ohne Titel)"
                    details_part = str(task.get("details") or "").strip()
                    if details_part:
                        lines.append(f"- [{mark}] {title_part} — {details_part}")
                    else:
                        lines.append(f"- [{mark}] {title_part}")
            else:
                lines.append("_Keine Aufgaben vorhanden._")

        lines.append("")
        lines.append("## Transkript")
        lines.append(transcript_text if transcript_text else "_Kein Transkript vorhanden._")

        return "\n".join(lines), structured


class MCPServer:
    """JSON-RPC 2.0 MCP server over stdio (newline-delimited JSON)."""

    def __init__(self, service: Optional[KeramikMeetingsService] = None) -> None:
        self.service = service or KeramikMeetingsService()
        self._tool_handlers = {
            "get_meeting_status": self.service.get_meeting_status,
            "get_live_transcript": self.service.get_live_transcript,
            "list_meetings": self.service.list_meetings,
            "read_meeting": self.service.read_meeting,
        }

    def _result(self, req_id: Any, result: Dict[str, Any]) -> Dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "result": result}

    def _error(self, req_id: Any, code: int, message: str) -> Dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}

    def _tool_error(self, message: str) -> Dict[str, Any]:
        return {
            "isError": True,
            "content": [{"type": "text", "text": message}],
            "structuredContent": {"error": message},
        }

    def handle_message(self, msg: Any) -> Optional[Dict[str, Any]]:
        if not isinstance(msg, dict):
            return self._error(None, -32600, "Invalid Request: expected JSON object")

        is_notification = "id" not in msg
        req_id = msg.get("id")
        method = msg.get("method")
        params = msg.get("params")

        if not isinstance(method, str):
            if is_notification:
                return None
            return self._error(req_id, -32600, "Invalid Request: missing string 'method'")

        if method == "notifications/initialized" or is_notification:
            return None

        if method == "initialize":
            req_version = params.get("protocolVersion") if isinstance(params, dict) else None
            version = (
                req_version
                if isinstance(req_version, str) and req_version in SUPPORTED_PROTOCOL_VERSIONS
                else DEFAULT_PROTOCOL_VERSION
            )
            return self._result(
                req_id,
                {
                    "protocolVersion": version,
                    "capabilities": {"tools": {}},
                    "serverInfo": {
                        "name": SERVER_NAME,
                        "version": SERVER_VERSION,
                    },
                    "instructions": SERVER_INSTRUCTIONS,
                },
            )

        if method == "ping":
            return self._result(req_id, {})

        if method == "tools/list":
            return self._result(req_id, {"tools": TOOL_DEFINITIONS})

        if method == "tools/call":
            if not isinstance(params, dict):
                return self._result(req_id, self._tool_error("Ungültige Tool-Parameter: Objekt erwartet."))
            name = params.get("name")
            arguments = params.get("arguments", {})
            if not isinstance(name, str) or not name:
                return self._result(req_id, self._tool_error("Tool-Name fehlt oder ist ungültig."))
            if arguments is None:
                arguments = {}
            if not isinstance(arguments, dict):
                return self._result(
                    req_id,
                    self._tool_error(f"Ungültige Argumente für Tool '{name}': JSON-Objekt erwartet."),
                )
            handler = self._tool_handlers.get(name)
            if handler is None:
                return self._result(req_id, self._tool_error(f"Unbekanntes Tool: '{name}'."))

            try:
                text, structured = handler(arguments)
                return self._result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": text}],
                        "structuredContent": structured,
                    },
                )
            except ToolInputError as exc:
                return self._result(req_id, self._tool_error(str(exc)))
            except Exception as exc:  # pragma: no cover - defensive guard
                log(f"Unerwarteter Fehler in Tool '{name}': {exc}")
                return self._result(
                    req_id,
                    self._tool_error(f"Interner Fehler beim Ausführen von '{name}': {exc}"),
                )

        return self._error(req_id, -32601, f"Method not found: {method}")

    def serve_stdio(self) -> None:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except json.JSONDecodeError as exc:
                response: Optional[Dict[str, Any]] = self._error(None, -32700, f"Parse error: {exc}")
            else:
                response = self.handle_message(msg)

            if response is not None:
                try:
                    sys.stdout.write(json.dumps(response, ensure_ascii=False) + "\n")
                    sys.stdout.flush()
                except BrokenPipeError:
                    return


def main() -> int:
    server = MCPServer()
    try:
        server.serve_stdio()
    except KeyboardInterrupt:
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
