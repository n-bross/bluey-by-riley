"""Hermes' bots through Keramik Hub, against a stand-in for Hermes.  Run: python3 -m unittest discover -s hub/tests"""
import base64
import json
import os
import stat
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

os.environ.setdefault("BLUEY_HUB_HOME", tempfile.mkdtemp(prefix="bluey-hub-test-"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bluey_hub  # noqa: E402

try:
    import yaml  # noqa: F401
except ImportError:
    yaml = None

KEY, MAIN = "test-key-" + "x" * 20, "main-key-" + "y" * 20
PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 40


class FakeHermes(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        body = json.dumps({"path": self.path, "auth": self.headers.get("Authorization")}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class BotTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="bluey-hub-bots-"))
        for patch in (mock.patch.object(bluey_hub, "hermes_home", lambda: self.home),):
            patch.start()
            self.addCleanup(patch.stop)
        hermes, hub = (ThreadingHTTPServer(("127.0.0.1", 0), h) for h in (FakeHermes, bluey_hub.Handler))
        hub.cfg = {"key": KEY, "hermes_url": "http://127.0.0.1:%d" % hermes.server_address[1], "hermes_key": MAIN}
        self.base = "http://127.0.0.1:%d" % hub.server_address[1]
        for server in (hermes, hub):
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)

    def bot(self, name, **files):
        home = self.home / "profiles" / name
        (home / "assets").mkdir(parents=True)
        (home / "SOUL.md").write_text("# " + name)
        for file, text in files.items():
            (home / {"env": ".env", "profile": "profile.yaml"}[file]).write_text(text, encoding="utf-8")
        return home

    def get(self, path, key=KEY):
        request = urllib.request.Request(self.base + path, headers={"Authorization": "Bearer " + key})
        try:
            with urllib.request.urlopen(request, timeout=5) as resp:
                return resp.status, json.loads(resp.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read())

    def test_lists_living_bots_only(self):
        (self.bot("t3-coder") / "assets" / "avatar.png").write_bytes(PNG)
        self.bot("alt")
        (self.home / "profiles" / ".deleted").mkdir()
        (self.home / "profiles" / ".deleted" / "alt").write_text("deleted\n")
        (self.home / "profiles" / "logs").mkdir()  # not a bot
        status, body = self.get("/bots")
        self.assertEqual(status, 200)
        self.assertEqual(body, {"bots": [{"id": "t3-coder", "name": "T3-Coder", "about": "",
                                          "avatar": base64.b64encode(PNG).decode()}]})
        self.assertEqual(self.get("/bots", key="wrong")[0], 401)

    def test_no_bots_at_all(self):
        self.assertEqual(self.get("/bots"), (200, {"bots": []}))

    @unittest.skipUnless(yaml, "needs PyYAML")
    def test_name_and_description(self):
        self.bot("planer", profile='display_name: Bot-Architekt\ndescription: "Dein Planer f\\xFCr\n  Bots."\n')
        self.bot("kaputt", profile="a: [")
        bots = {b["id"]: b for b in self.get("/bots")[1]["bots"]}
        self.assertEqual((bots["planer"]["name"], bots["planer"]["about"]), ("Bot-Architekt", "Dein Planer für Bots."))
        self.assertEqual((bots["kaputt"]["name"], bots["kaputt"]["avatar"]), ("Kaputt", None))

    def test_every_bot_is_asked_with_its_own_key(self):
        own = "own-key-" + "z" * 20
        self.bot("mit", env="A=1\nAPI_SERVER_KEY='%s'\n" % own)
        ohne = self.bot("ohne", env="A=1\nAPI_SERVER_KEY=\nB=2")
        self.assertEqual(self.get("/hermes/v1/models")[1], {"path": "/v1/models", "auth": "Bearer " + MAIN})
        self.assertEqual(self.get("/hermes/p/default/v1/models")[1]["auth"], "Bearer " + MAIN)
        self.assertEqual(self.get("/hermes/p/mit/v1/models?a=1")[1], {"path": "/p/mit/v1/models?a=1", "auth": "Bearer " + own})
        first = self.get("/hermes/p/ohne/v1/models")[1]["auth"]
        self.assertRegex(first, r"^Bearer [0-9a-f]{64}$")
        self.assertEqual(self.get("/hermes/p/ohne/v1/models")[1]["auth"], first)  # made once, then kept
        self.assertEqual((ohne / ".env").read_text(), "A=1\nB=2\nAPI_SERVER_KEY=%s\n" % first[7:])
        self.assertEqual(stat.S_IMODE((ohne / ".env").stat().st_mode), 0o600)

    def test_unknown_bots_get_nothing(self):
        (self.home / "profiles").mkdir()
        for name in ("nope", "..", "%2e%2e", "Gross"):
            self.assertEqual(self.get("/hermes/p/%s/v1/models" % name)[0], 404, name)
        self.assertEqual(list((self.home / "profiles").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
