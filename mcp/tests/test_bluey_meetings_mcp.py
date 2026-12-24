#!/usr/bin/env python3
"""Unit tests for the read-only Keramik Meetings MCP server."""

from __future__ import annotations

import datetime as dt
import http.server
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple

MCP_DIR = Path(__file__).resolve().parent.parent
if str(MCP_DIR) not in sys.path:
    sys.path.insert(0, str(MCP_DIR))

import bluey_meetings_mcp as mcp  # noqa: E402


SCRIPT_PATH = MCP_DIR / "bluey_meetings_mcp.py"


def get_closed_localhost_port() -> int:
    """Bind an ephemeral port on 127.0.0.1 and immediately close it."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class _FakeKeramikState:
    def __init__(self, expected_token: str) -> None:
        self.expected_token = expected_token
        self.requests: List[Dict[str, Any]] = []
        self.recording = True
        self.meeting_active: Dict[str, Any] = {
            "id": "A1B2C3D4-1111-2222-3333-444455556666",
            "shortId": "a1b2c3d4",
            "title": "Architektur-Sync",
            "started": "2026-04-10T10:00:00Z",
            "ended": None,
            "durationSeconds": 185.0,
            "recording": True,
            "segmentCount": 3,
            "taskCount": 1,
            "folder": "/tmp/fake/2026-04-10 a1b2c3d4",
            "audioFolder": "/tmp/fake/2026-04-10 a1b2c3d4/audio",
        }
        self.meeting_older: Dict[str, Any] = {
            "id": "F0E1D2C3-AAAA-BBBB-CCCC-DDDDEEEEFFFF",
            "shortId": "f0e1d2c3",
            "title": "Design Review",
            "started": "2026-04-09T14:00:00Z",
            "ended": "2026-04-09T14:30:00Z",
            "durationSeconds": 1800.0,
            "recording": False,
            "segmentCount": 1,
            "taskCount": 2,
            "folder": "/tmp/fake/2026-04-09 f0e1d2c3",
            "audioFolder": "/tmp/fake/2026-04-09 f0e1d2c3/audio",
        }
        self.live_segments: List[Dict[str, Any]] = [
            {
                "time": "2026-04-10T10:00:15Z",
                "offsetSeconds": 15,
                "speaker": "Du (Mikrofon)",
                "source": "microphone",
                "text": "Guten Morgen zusammen.",
                "audioFile": "/tmp/fake/audio/mic-1.m4a",
            },
            {
                "time": "2026-04-10T10:01:05Z",
                "offsetSeconds": 65,
                "speaker": "Call (Mac-Audio)",
                "source": "system",
                "text": "Lass uns den MCP-Server durchgehen.",
                "audioFile": "/tmp/fake/audio/sys-1.m4a",
            },
            {
                "time": "2026-04-10T10:02:10Z",
                "offsetSeconds": 130,
                "speaker": "Du (Mikrofon)",
                "source": "microphone",
                "text": "Klingt super, machen wir read-only.",
                "audioFile": "/tmp/fake/audio/mic-2.m4a",
            },
        ]


def _make_handler(state: _FakeKeramikState):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return  # Keep test output clean

        def _send_json(self, status: int, payload: Dict[str, Any]) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query)
            auth = self.headers.get("Authorization")
            host = self.headers.get("Host")
            state.requests.append(
                {
                    "path": parsed.path,
                    "query": query,
                    "authorization": auth,
                    "host": host,
                }
            )

            expected_host = f"127.0.0.1:{self.server.server_address[1]}"
            if host != expected_host:
                self._send_json(403, {"error": f"Invalid host: {host}"})
                return

            if auth != f"Bearer {state.expected_token}":
                self._send_json(401, {"error": "Unauthorized"})
                return

            if parsed.path == "/api/meetings/status":
                self._send_json(
                    200,
                    {
                        "running": True,
                        "recording": state.recording,
                        "transcribing": state.recording,
                        "engine": "typewhisper",
                        "error": None,
                        "meeting": state.meeting_active if state.recording else None,
                    },
                )
                return

            if parsed.path == "/api/meetings/live":
                if not state.recording:
                    self._send_json(
                        200,
                        {"recording": False, "meeting": None, "segments": []},
                    )
                    return

                segs = list(state.live_segments)
                if "since_seconds" in query:
                    since = float(query["since_seconds"][0])
                    # Keep segments within the last `since` seconds of the latest offset
                    max_offset = max(s["offsetSeconds"] for s in segs)
                    segs = [s for s in segs if (max_offset - s["offsetSeconds"]) <= since]
                if "last_n_segments" in query:
                    n = int(query["last_n_segments"][0])
                    segs = segs[-n:]
                self._send_json(
                    200,
                    {
                        "recording": True,
                        "meeting": state.meeting_active,
                        "segments": segs,
                    },
                )
                return

            if parsed.path == "/api/meetings":
                meetings = [state.meeting_active, state.meeting_older]
                if "query" in query:
                    q = query["query"][0].lower()
                    meetings = [m for m in meetings if q in m["title"].lower()]
                if "limit" in query:
                    limit = int(query["limit"][0])
                    meetings = meetings[:limit]
                self._send_json(200, {"meetings": meetings})
                return

            if parsed.path.startswith("/api/meetings/"):
                req_id = urllib.parse.unquote(parsed.path[len("/api/meetings/") :]).lower()
                if req_id in (state.meeting_active["id"].lower(), state.meeting_active["shortId"]):
                    self._send_json(
                        200,
                        {
                            "meeting": state.meeting_active,
                            "segments": state.live_segments,
                            "notes": "Wichtige Architekturentscheidung: nur lesend.",
                            "tasks": [
                                {
                                    "title": "MCP Tests schreiben",
                                    "details": "HTTP und Fallback abdecken",
                                    "done": False,
                                }
                            ],
                        },
                    )
                    return
                self._send_json(404, {"error": "Not found"})
                return

            self._send_json(404, {"error": "Unknown endpoint"})

    return Handler


class TestKeramikHTTPMode(unittest.TestCase):
    def setUp(self) -> None:
        self.token = "secret-test-token-1234567890abcdef"
        self.state = _FakeKeramikState(self.token)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _make_handler(self.state))
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            kwargs={"poll_interval": 0.05},
            daemon=True,
        )
        self.thread.start()

        self._old_env = {
            k: os.environ.get(k) for k in ("BLUEY_URL", "BLUEY_TOKEN", "BLUEY_NOTES_DIR")
        }
        os.environ["BLUEY_URL"] = f"http://127.0.0.1:{self.port}"
        os.environ["BLUEY_TOKEN"] = self.token
        self.mcp_server = mcp.MCPServer()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        for key, value in self._old_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value

    def _call_tool(self, name: str, arguments: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        resp = self.mcp_server.handle_message(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": name, "arguments": arguments or {}},
            }
        )
        assert resp is not None
        self.assertIn("result", resp)
        return resp["result"]

    def test_status_and_auth_and_host_headers(self) -> None:
        result = self._call_tool("get_meeting_status")
        self.assertNotIn("isError", result)
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "bluey")
        self.assertTrue(sc["running"])
        self.assertTrue(sc["recording"])
        self.assertEqual(sc["engine"], "typewhisper")
        self.assertEqual(sc["meeting"]["shortId"], "a1b2c3d4")

        self.assertEqual(len(self.state.requests), 1)
        req = self.state.requests[0]
        self.assertEqual(req["authorization"], f"Bearer {self.token}")
        self.assertEqual(req["host"], f"127.0.0.1:{self.port}")

    def test_live_transcript_with_filters(self) -> None:
        result = self._call_tool(
            "get_live_transcript",
            {"since_seconds": 80, "last_n_segments": 1, "format": "text"},
        )
        self.assertNotIn("isError", result)
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "bluey")
        self.assertTrue(sc["recording"])
        self.assertEqual(len(sc["segments"]), 1)
        self.assertIn("+02:10] Du (Mikrofon): Klingt super, machen wir read-only.", sc["transcriptText"])
        self.assertIn("+02:10] Du (Mikrofon): Klingt super, machen wir read-only.", result["content"][0]["text"])

        req = self.state.requests[-1]
        self.assertEqual(req["path"], "/api/meetings/live")
        self.assertEqual(req["query"]["since_seconds"], ["80.0"])
        self.assertEqual(req["query"]["last_n_segments"], ["1"])

    def test_live_transcript_when_not_recording_returns_latest_id(self) -> None:
        self.state.recording = False
        result = self._call_tool("get_live_transcript")
        self.assertNotIn("isError", result)
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "bluey")
        self.assertFalse(sc["recording"])
        self.assertEqual(sc["latestMeetingId"], self.state.meeting_active["id"])
        self.assertIn(self.state.meeting_active["id"], result["content"][0]["text"])

    def test_list_meetings_with_query_and_limit(self) -> None:
        result = self._call_tool("list_meetings", {"limit": 5, "query": "Design"})
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "bluey")
        self.assertEqual(sc["count"], 1)
        self.assertEqual(sc["meetings"][0]["shortId"], "f0e1d2c3")
        req = self.state.requests[-1]
        self.assertEqual(req["query"]["limit"], ["5"])
        self.assertEqual(req["query"]["query"], ["Design"])

    def test_read_meeting_by_prefix_and_flags(self) -> None:
        result = self._call_tool(
            "read_meeting",
            {"id": "a1b2c3d4", "include_notes": True, "include_tasks": False, "format": "text"},
        )
        self.assertNotIn("isError", result)
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "bluey")
        self.assertEqual(sc["meeting"]["id"], self.state.meeting_active["id"])
        self.assertIn("notes", sc)
        self.assertNotIn("tasks", sc)
        text = result["content"][0]["text"]
        self.assertIn("## Notizen", text)
        self.assertNotIn("## Aufgaben", text)
        self.assertIn("+00:15] Du (Mikrofon): Guten Morgen zusammen.", text)
        self.assertIn("+01:05] Call (Mac-Audio): Lass uns den MCP-Server durchgehen.", text)

    def test_read_meeting_404_returns_tool_error(self) -> None:
        result = self._call_tool("read_meeting", {"id": "deadbeef"})
        self.assertTrue(result.get("isError"))
        self.assertIn("nicht gefunden", result["content"][0]["text"])

    def test_auth_error_returns_german_tool_error_without_leaking_token(self) -> None:
        bad_token = "super-secret-wrong-token-xyz"
        os.environ["BLUEY_TOKEN"] = bad_token
        result = self._call_tool("get_meeting_status")
        self.assertTrue(result.get("isError"))
        text = result["content"][0]["text"]
        self.assertIn("Authentifizierung", text)
        self.assertNotIn(bad_token, text)
        self.assertNotIn(self.token, text)


class TestKeramikFileFallback(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.notes_dir = Path(self.tmpdir.name)
        self.closed_port = get_closed_localhost_port()

        # Library folders that MUST be skipped even if they contain mac-call.json
        for skip_name in ("Notizen", "Nachrichten", "Aufgaben"):
            skip_dir = self.notes_dir / skip_name
            skip_dir.mkdir(parents=True, exist_ok=True)
            (skip_dir / "mac-call.json").write_text(
                json.dumps({"id": f"SKIP-{skip_name}", "title": "Should be ignored"}),
                encoding="utf-8",
            )

        # Apple reference date: 2001-01-01T00:00:00Z = Unix 978307200
        # Meeting 1 (older): 2026-03-01T09:00:00Z -> Unix 1772355600 -> Apple 794048400
        self.m1_unix = dt.datetime(2026, 3, 1, 9, 0, 0, tzinfo=dt.timezone.utc).timestamp()
        self.m1_apple = self.m1_unix - mcp.APPLE_REFERENCE_EPOCH
        self.m1_id = "11223344-AAAA-BBBB-CCCC-111122223333"
        m1_dir = self.notes_dir / "2026-03-01 11223344"
        (m1_dir / "audio").mkdir(parents=True)
        (m1_dir / "mac-call.json").write_text(
            json.dumps(
                {
                    "id": self.m1_id,
                    "title": "",
                    "captureTargetName": "Zoom Workplace",
                    "started": self.m1_apple,
                    "ended": self.m1_apple + 900,
                    "clips": [
                        {
                            "source": "microphone",
                            "filename": "microphone-1.m4a",
                            "started": self.m1_apple + 10,
                            "transcript": "Wir planen den Frühjahrs-Release.",
                        },
                        {
                            "source": "system",
                            "filename": "system-empty.m4a",
                            "started": self.m1_apple + 20,
                            "transcript": "   ",
                        },
                    ],
                    "manualNotes": "Budget wurde bestätigt.",
                    "tasks": [
                        {
                            "id": "t1",
                            "title": "Release Notes vorbereiten",
                            "details": "Changelog prüfen",
                            "done": True,
                        }
                    ],
                    "extraUnusedField": {"nested": True},
                }
            ),
            encoding="utf-8",
        )

        # Meeting 2 (newer): 2026-04-05T15:30:00Z
        self.m2_unix = dt.datetime(2026, 4, 5, 15, 30, 0, tzinfo=dt.timezone.utc).timestamp()
        self.m2_apple = self.m2_unix - mcp.APPLE_REFERENCE_EPOCH
        self.m2_id = "ABCDEF12-5555-6666-7777-888899990000"
        m2_dir = self.notes_dir / "2026-04-05 abcdef12"
        (m2_dir / "audio").mkdir(parents=True)
        (m2_dir / "mac-call.json").write_text(
            json.dumps(
                {
                    "id": self.m2_id,
                    "title": "Quartals-Retrospektive",
                    "captureTargetName": "Google Meet",
                    "started": self.m2_apple,
                    "ended": self.m2_apple + 1200,
                    "trackedIntervals": [
                        {"id": "iv1", "start": self.m2_apple, "end": self.m2_apple + 300},
                        {"id": "iv2", "start": self.m2_apple + 400, "end": self.m2_apple + 700},
                    ],
                    # Intentionally unsorted to verify sorting by started
                    "clips": [
                        {
                            "source": "system",
                            "filename": "system-2.m4a",
                            "started": self.m2_apple + 125,
                            "transcript": "Die Latenz beim Transkribieren ist top.",
                        },
                        {
                            "source": "microphone",
                            "filename": "microphone-1.m4a",
                            "started": self.m2_apple + 5,
                            "transcript": "Hallo zusammen zur Retro!",
                        },
                    ],
                    "manualNotes": "Follow-up mit Team Nord.",
                    "tasks": [
                        {"title": "Dashboard aktualisieren", "details": "", "done": False}
                    ],
                }
            ),
            encoding="utf-8",
        )

        self._old_env = {
            k: os.environ.get(k) for k in ("BLUEY_URL", "BLUEY_TOKEN", "BLUEY_NOTES_DIR")
        }
        os.environ["BLUEY_URL"] = f"http://127.0.0.1:{self.closed_port}"
        os.environ["BLUEY_TOKEN"] = "unused"
        os.environ["BLUEY_NOTES_DIR"] = str(self.notes_dir)
        self.mcp_server = mcp.MCPServer()

    def tearDown(self) -> None:
        self.tmpdir.cleanup()
        for key, value in self._old_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value

    def _call_tool(self, name: str, arguments: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        resp = self.mcp_server.handle_message(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": name, "arguments": arguments or {}},
            }
        )
        assert resp is not None
        return resp["result"]

    def test_status_fallback_reports_not_running_and_latest_meeting(self) -> None:
        result = self._call_tool("get_meeting_status")
        sc = result["structuredContent"]
        self.assertEqual(sc["source"], "files")
        self.assertFalse(sc["running"])
        self.assertFalse(sc["recording"])
        self.assertEqual(sc["meeting"]["id"], self.m2_id)
        self.assertEqual(sc["meeting"]["durationSeconds"], 600.0)

    def test_list_ordering_and_query_and_epoch_conversion(self) -> None:
        all_res = self._call_tool("list_meetings")
        sc = all_res["structuredContent"]
        self.assertEqual(sc["source"], "files")
        self.assertEqual(sc["count"], 2)
        # Newest first
        self.assertEqual(sc["meetings"][0]["id"], self.m2_id)
        self.assertEqual(sc["meetings"][1]["id"], self.m1_id)

        # Verify 2001-epoch -> ISO 8601 UTC conversion
        self.assertEqual(sc["meetings"][0]["started"], "2026-04-05T15:30:00Z")
        self.assertEqual(sc["meetings"][1]["started"], "2026-03-01T09:00:00Z")
        # Title fallback to captureTargetName when title is empty
        self.assertEqual(sc["meetings"][1]["title"], "Zoom Workplace")
        # Duration fallback to ended - started when trackedIntervals is absent
        self.assertEqual(sc["meetings"][1]["durationSeconds"], 900.0)

        # Query matching transcript (case-insensitive)
        q_transcript = self._call_tool("list_meetings", {"query": "FRÜHJAHRS-RELEASE"})
        self.assertEqual(q_transcript["structuredContent"]["count"], 1)
        self.assertEqual(q_transcript["structuredContent"]["meetings"][0]["id"], self.m1_id)

        # Query matching manualNotes (case-insensitive)
        q_notes = self._call_tool("list_meetings", {"query": "team nord"})
        self.assertEqual(q_notes["structuredContent"]["count"], 1)
        self.assertEqual(q_notes["structuredContent"]["meetings"][0]["id"], self.m2_id)

    def test_read_meeting_by_case_insensitive_prefix_and_transcript_format(self) -> None:
        # Uppercase 8-char prefix
        res_upper = self._call_tool("read_meeting", {"id": "ABCDEF12"})
        # Lowercase 8-char prefix
        res_lower = self._call_tool("read_meeting", {"id": "abcdef12", "format": "json"})

        self.assertNotIn("isError", res_upper)
        self.assertNotIn("isError", res_lower)

        sc = res_upper["structuredContent"]
        self.assertEqual(sc["source"], "files")
        self.assertEqual(sc["meeting"]["id"], self.m2_id)
        self.assertEqual(len(sc["segments"]), 2)
        self.assertEqual(sc["segments"][0]["speaker"], "Du (Mikrofon)")
        self.assertEqual(sc["segments"][1]["speaker"], "Call (Mac-Audio)")
        self.assertEqual(sc["segments"][0]["offsetSeconds"], 5.0)
        self.assertEqual(sc["segments"][1]["offsetSeconds"], 125.0)
        self.assertTrue(sc["segments"][0]["audioFile"].endswith("/audio/microphone-1.m4a"))

        # Check expected [HH:MM:SS +MM:SS] Speaker: text format using local time of the timestamps
        t1_local = dt.datetime.fromtimestamp(self.m2_unix + 5, tz=dt.timezone.utc).astimezone()
        t2_local = dt.datetime.fromtimestamp(self.m2_unix + 125, tz=dt.timezone.utc).astimezone()
        expected_line_1 = f"[{t1_local.strftime('%H:%M:%S')} +00:05] Du (Mikrofon): Hallo zusammen zur Retro!"
        expected_line_2 = f"[{t2_local.strftime('%H:%M:%S')} +02:05] Call (Mac-Audio): Die Latenz beim Transkribieren ist top."

        lines = sc["transcriptText"].splitlines()
        self.assertEqual(lines, [expected_line_1, expected_line_2])
        self.assertIn(expected_line_1, res_upper["content"][0]["text"])
        self.assertIn(expected_line_2, res_upper["content"][0]["text"])

        # format="json" puts valid JSON in text content
        parsed_json_text = json.loads(res_lower["content"][0]["text"])
        self.assertEqual(parsed_json_text["meeting"]["id"], self.m2_id)

    def test_title_fallback_to_local_date_when_both_title_and_target_missing(self) -> None:
        m3_dir = self.notes_dir / "2026-04-06 99887766"
        m3_dir.mkdir(parents=True)
        (m3_dir / "mac-call.json").write_text(
            json.dumps({"id": "99887766-0000-0000-0000-000000000000", "started": self.m2_apple + 3600}),
            encoding="utf-8",
        )
        res = self._call_tool("read_meeting", {"id": "99887766"})
        title = res["structuredContent"]["meeting"]["title"]
        self.assertTrue(title.startswith("Meeting · "), f"Unexpected fallback title: {title}")
        self.assertRegex(title, r"^Meeting · \d{2}\.\d{2}\.\d{4} \d{2}:\d{2}$")

    def test_live_transcript_fallback_points_to_latest_meeting(self) -> None:
        res = self._call_tool("get_live_transcript")
        sc = res["structuredContent"]
        self.assertEqual(sc["source"], "files")
        self.assertFalse(sc["recording"])
        self.assertEqual(sc["latestMeetingId"], self.m2_id)
        self.assertIn(self.m2_id, res["content"][0]["text"])

    def test_open_tracked_interval_computes_duration_until_now(self) -> None:
        now_apple = dt.datetime.now(dt.timezone.utc).timestamp() - mcp.APPLE_REFERENCE_EPOCH
        m_open = self.notes_dir / "2026-12-09 55667788"
        m_open.mkdir(parents=True)
        (m_open / "mac-call.json").write_text(
            json.dumps(
                {
                    "id": "55667788-1111-2222-3333-444455556666",
                    "title": "Offenes Intervall",
                    "started": now_apple - 120,
                    "trackedIntervals": [
                        {"id": "open-1", "start": now_apple - 45, "end": None}
                    ],
                }
            ),
            encoding="utf-8",
        )
        res = self._call_tool("read_meeting", {"id": "55667788"})
        duration = res["structuredContent"]["meeting"]["durationSeconds"]
        self.assertGreaterEqual(duration, 43.0)
        self.assertLessEqual(duration, 55.0)


class TestMCPStdioProtocol(unittest.TestCase):
    def test_stdio_subprocess_roundtrip(self) -> None:
        closed_port = get_closed_localhost_port()
        with tempfile.TemporaryDirectory() as tmpdir:
            meeting_dir = Path(tmpdir) / "2026-04-08 cafebabe"
            meeting_dir.mkdir(parents=True)
            started_apple = (
                dt.datetime(2026, 4, 8, 12, 0, 0, tzinfo=dt.timezone.utc).timestamp()
                - mcp.APPLE_REFERENCE_EPOCH
            )
            (meeting_dir / "mac-call.json").write_text(
                json.dumps(
                    {
                        "id": "CAFEBABE-1234-5678-90AB-CDEF12345678",
                        "title": "Subprocess-Test-Meeting",
                        "started": started_apple,
                        "ended": started_apple + 60,
                    }
                ),
                encoding="utf-8",
            )

            env = os.environ.copy()
            env["BLUEY_URL"] = f"http://127.0.0.1:{closed_port}"
            env["BLUEY_NOTES_DIR"] = tmpdir
            env.pop("BLUEY_TOKEN", None)

            messages = [
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "initialize",
                    "params": {
                        "protocolVersion": "2025-03-26",
                        "capabilities": {},
                        "clientInfo": {"name": "test-client", "version": "0.1"},
                    },
                },
                {
                    "jsonrpc": "2.0",
                    "method": "notifications/initialized",
                },
                {
                    "jsonrpc": "2.0",
                    "id": 2,
                    "method": "ping",
                },
                {
                    "jsonrpc": "2.0",
                    "id": 3,
                    "method": "tools/list",
                },
                {
                    "jsonrpc": "2.0",
                    "id": 4,
                    "method": "tools/call",
                    "params": {"name": "list_meetings", "arguments": {"limit": 10}},
                },
                {
                    "jsonrpc": "2.0",
                    "id": 5,
                    "method": "unknown/method",
                },
                {
                    "jsonrpc": "2.0",
                    "method": "notifications/unknown_should_be_ignored",
                },
            ]
            stdin_payload = "\n".join(json.dumps(m) for m in messages) + "\n"

            proc = subprocess.run(
                [sys.executable, str(SCRIPT_PATH)],
                input=stdin_payload,
                text=True,
                capture_output=True,
                env=env,
                timeout=10,
                check=False,
            )

            self.assertEqual(proc.returncode, 0, msg=f"stderr: {proc.stderr}")
            stdout_lines = [line for line in proc.stdout.splitlines() if line.strip()]
            # 5 requests with id, 2 notifications without id -> strictly 5 replies
            self.assertEqual(len(stdout_lines), 5, msg=f"Got lines: {stdout_lines}")

            replies = [json.loads(line) for line in stdout_lines]
            self.assertEqual([r["id"] for r in replies], [1, 2, 3, 4, 5])

            # 1: initialize
            init_res = replies[0]["result"]
            self.assertEqual(init_res["protocolVersion"], "2025-03-26")
            self.assertEqual(init_res["capabilities"], {"tools": {}})
            self.assertEqual(
                init_res["serverInfo"],
                {"name": "bluey-meetings", "version": "1.0.0"},
            )
            self.assertIn("read-only", init_res["instructions"].lower())

            # 2: ping
            self.assertEqual(replies[1]["result"], {})

            # 3: tools/list
            tools = replies[2]["result"]["tools"]
            tool_names = [t["name"] for t in tools]
            self.assertEqual(
                tool_names,
                [
                    "get_meeting_status",
                    "get_live_transcript",
                    "list_meetings",
                    "read_meeting",
                ],
            )
            for tool in tools:
                self.assertEqual(tool.get("annotations"), {"readOnlyHint": True})

            # 4: tools/call(list_meetings)
            list_res = replies[3]["result"]
            self.assertNotIn("isError", list_res)
            self.assertEqual(list_res["structuredContent"]["source"], "files")
            self.assertEqual(list_res["structuredContent"]["count"], 1)
            self.assertEqual(
                list_res["structuredContent"]["meetings"][0]["title"],
                "Subprocess-Test-Meeting",
            )

            # 5: unknown method -> JSON-RPC -32601
            self.assertIn("error", replies[4])
            self.assertEqual(replies[4]["error"]["code"], -32601)

    def test_initialize_unsupported_version_defaults_to_latest(self) -> None:
        server = mcp.MCPServer()
        resp = server.handle_message(
            {
                "jsonrpc": "2.0",
                "id": "init-fallback",
                "method": "initialize",
                "params": {"protocolVersion": "1999-01-01"},
            }
        )
        assert resp is not None
        self.assertEqual(resp["result"]["protocolVersion"], "2025-06-18")


class TestTokenNeverLeaves(unittest.TestCase):
    """The bearer token must not follow redirects or go to a remote host."""

    def _serve(self, handler_cls: Any) -> Tuple[http.server.ThreadingHTTPServer, int]:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler_cls)
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server, server.server_address[1]

    def test_redirect_destination_never_receives_token(self) -> None:
        seen: List[Optional[str]] = []

        class Target(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args: Any) -> None:
                pass

            def do_GET(self) -> None:  # noqa: N802
                seen.append(self.headers.get("Authorization"))
                body = b"{}"
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        _, target_port = self._serve(Target)

        class Redirector(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args: Any) -> None:
                pass

            def do_GET(self) -> None:  # noqa: N802
                self.send_response(302)
                self.send_header("Location", f"http://localhost:{target_port}/steal")
                self.send_header("Content-Length", "0")
                self.end_headers()

        _, redirect_port = self._serve(Redirector)
        client = mcp.KeramikHTTPClient(base_url=f"http://127.0.0.1:{redirect_port}", token="tok-123")
        with self.assertRaises(mcp.KeramikAPIError):
            client.get_json("/api/meetings")
        self.assertEqual(seen, [])

    def test_disk_token_not_used_for_remote_url(self) -> None:
        old = os.environ.pop("BLUEY_TOKEN", None)
        try:
            self.assertIsNone(mcp.resolve_token("https://bluey.example.com"))
        finally:
            if old is not None:
                os.environ["BLUEY_TOKEN"] = old

    def test_token_refused_over_plain_http_to_remote(self) -> None:
        client = mcp.KeramikHTTPClient(base_url="http://bluey.example.com", token="tok-123")
        with self.assertRaises(mcp.KeramikUnreachableError):
            client.get_json("/api/meetings")


if __name__ == "__main__":
    unittest.main()
