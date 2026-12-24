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
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

os.environ.setdefault("BLUEY_HUB_HOME", tempfile.mkdtemp(prefix="bluey-hub-test-"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bluey_bots  # noqa: E402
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
        for patch in (mock.patch.object(bluey_bots, "hermes_home", lambda: self.home),):
            patch.start()
            self.addCleanup(patch.stop)
        hermes, hub = (ThreadingHTTPServer(("127.0.0.1", 0), h) for h in (FakeHermes, bluey_hub.Handler))
        hub.cfg = {"key": KEY, "hermes_url": "http://127.0.0.1:%d" % hermes.server_address[1], "hermes_key": MAIN}
        self.cfg = hub.cfg
        self.base = "http://127.0.0.1:%d" % hub.server_address[1]
        for server in (hermes, hub):
            threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True).start()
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
        return self.ask("GET", path, headers={"Authorization": "Bearer " + key})

    def ask(self, method, path, body=None, headers={}):
        request = urllib.request.Request(self.base + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                         headers={"Authorization": "Bearer " + KEY, **headers})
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
                                          "avatar": base64.b64encode(PNG).decode()}], "manage": False})
        self.assertEqual(self.get("/bots", key="wrong")[0], 401)

    def test_no_bots_at_all(self):
        self.assertEqual(self.get("/bots"), (200, {"bots": [], "manage": False}))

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

    def test_without_a_dashboard_you_see_what_the_files_say(self):
        home = self.bot("planer")
        (home / "memories").mkdir()
        (home / "memories" / "MEMORY.md").write_text("Mag Tee.")
        status, bot = self.get("/bots/planer")
        self.assertEqual((status, bot["soul"], bot["memory"]["notes"], bot["skills"]), (200, "# planer", "Mag Tee.", None))
        self.assertIn("Dashboard", bot["problem"])
        self.assertEqual(self.ask("POST", "/bots", {"name": "Neu"})[0], 503)


class FakeDashboard(BaseHTTPRequestHandler):
    """Just enough of Hermes' dashboard. Remembers what it was asked."""
    log_message = FakeHermes.log_message

    def answer(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size)) if size else None
        path = self.path.split("?")[0]
        self.server.asked.append((self.command, self.path, body))
        status, out = 200, {"ok": True}
        if self.headers.get("X-Hermes-Session-Token") != "dash-token":
            status, out = 401, {"detail": "no"}
        elif (self.command, path) == ("POST", "/api/profiles"):
            if body["name"] == "schlecht":
                status, out = 400, {"detail": "Bad name"}
            else:
                (self.server.home / "profiles" / body["name"]).mkdir(parents=True)
                (self.server.home / "profiles" / body["name"] / "SOUL.md").write_text(body.get("soul", "kopiert"))
        elif path.endswith("/export"):
            if self.server.exports:
                Path(body["output"]).write_bytes(b"archive")
            out = {"archive": body["output"]}
        elif self.command == "GET" and path == "/api/skills":
            out = [{"name": "wetter", "description": "Wie wird  es?", "enabled": True, "usage": 3, "provenance": "agent"}]
        elif path == "/api/mcp/servers":
            out = {"servers": [{"name": "t3", "transport": "http", "enabled": True, "url": "https://geheim/?key=1", "env": {"K": "1"}}]}
        elif path == "/api/cron/jobs":
            row = {"id": "a1", "name": "Früh", "prompt": "Wetter", "schedule_display": "0 7 * * *", "enabled": True}
            out = [row] if self.command == "GET" else row
        elif path.endswith("/mobile_device"):
            status, out = 400, {"detail": "Unknown toolset: mobile_device"}
        elif path == "/api/analytics/usage":
            status, out = 500, {"detail": "kaputt"}
        data = json.dumps(out).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = answer


class BotChangeTests(BotTests):
    """The same hub with a dashboard: making, changing and deleting bots."""

    def setUp(self):
        super().setUp()
        self.dashboard = ThreadingHTTPServer(("127.0.0.1", 0), FakeDashboard)
        self.dashboard.asked, self.dashboard.home, self.dashboard.exports = [], self.home, True
        threading.Thread(target=self.dashboard.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(self.dashboard.server_close)
        self.addCleanup(self.dashboard.shutdown)
        (self.home / "token").write_text("dash-token\n")
        self.cfg["hermes_screen"] = {"dashboard_url": "http://127.0.0.1:%d" % self.dashboard.server_address[1],
                                     "token_file": str(self.home / "token")}

    def writes(self):
        return [(m, p, b) for m, p, b in self.dashboard.asked if m != "GET"]

    # The list says that bots can be changed here; everything else in BotTests stays as it is.
    def test_lists_living_bots_only(self):
        self.assertEqual(self.get("/bots"), (200, {"bots": [], "manage": True}))

    test_no_bots_at_all = test_without_a_dashboard_you_see_what_the_files_say = test_lists_living_bots_only

    def test_everything_about_a_bot_but_no_secrets(self):
        self.bot("planer", env="API_SERVER_KEY=" + "k" * 20)
        bot = self.get("/bots/planer")[1]
        self.assertEqual(bot["skills"], [{"name": "wetter", "about": "Wie wird es?", "category": None, "enabled": True,
                                          "uses": 3, "origin": "agent"}])
        self.assertEqual(bot["servers"], [{"name": "t3", "kind": "http", "enabled": True}])
        self.assertEqual((bot["jobs"][0]["when"], bot["jobs"][0]["enabled"]), ("0 7 * * *", True))
        self.assertIsNone(bot["usage"])  # one broken part doesn't take the others with it
        self.assertTrue(bot["problem"])
        self.assertNotIn("geheim", json.dumps(bot))
        self.assertNotIn("k" * 20, json.dumps(bot))
        self.assertTrue(all("profile=planer" in p for m, p, _ in self.dashboard.asked))
        self.assertEqual(self.get("/bots/default")[1]["name"], "Hermes")

    def test_schedules_go_by_the_bots_own_clock(self):
        self.assertEqual(bluey_bots.utc_offset({"timezone": "Asia/Kolkata"}), 19800)
        here = datetime.now().astimezone().utcoffset().total_seconds()
        for config in ({}, {"timezone": ""}, {"timezone": "Nirgendwo/Hier"}, {"timezone": 3}):
            self.assertEqual(bluey_bots.utc_offset(config), here)

    @unittest.skipUnless(yaml, "needs PyYAML")
    def test_a_new_bot(self):
        picture = base64.b64encode(PNG).decode()
        status, bot = self.ask("POST", "/bots", {"name": " Reise-Planer  Größe ", "about": "Plant Reisen.", "avatar": picture})
        self.assertEqual((status, bot), (201, {"id": "reise-planer-groesse", "name": "Reise-Planer Größe", "about": "", "avatar": picture}))
        self.assertEqual(self.writes(), [("POST", "/api/profiles", {
            "name": "reise-planer-groesse", "description": "Plant Reisen.", "soul": "Du bist Reise-Planer Größe. Plant Reisen."})])
        self.assertRegex((self.home / "profiles" / bot["id"] / ".env").read_text(), "^API_SERVER_KEY=[0-9a-f]{64}\n$")
        self.assertEqual(self.ask("POST", "/bots", {"name": "Reise Planer größe"})[0], 409)
        self.assertEqual(self.ask("POST", "/bots", {"name": "Zwei", "from": bot["id"]})[0], 201)
        self.assertEqual(self.writes()[-1][2], {"name": "zwei", "description": "", "clone_from": bot["id"]})  # keeps its soul
        for wrong in ({}, {"name": "x" * 61}, {"name": "A", "avatar": "abc"}, {"name": "A", "soul": 3}, {"name": "Schlecht"}):
            self.assertEqual(self.ask("POST", "/bots", wrong)[0], 400, wrong)
        self.assertEqual(self.ask("POST", "/bots", {"name": "A", "from": "nope"})[0], 404)

    def test_names_become_ids(self):
        for name, bot in {"T3-Coder": "t3-coder", "Übersetzer!": "uebersetzer", "Hermes": "bot-hermes", "日本": "bot", "a" * 60: "a" * 40}.items():
            self.assertEqual(bluey_bots.new_id(name), bot)
            self.assertTrue(bluey_bots.BOT_ID_RE.fullmatch(bot))

    @unittest.skipUnless(yaml, "needs PyYAML")
    def test_changes_only_what_you_ask_for(self):
        home = self.bot("planer", profile="display_name: Alt\nui_meta: {hermes-bots: {shape: cloud}}\n")
        self.assertEqual(self.ask("PATCH", "/bots/planer", {"name": "Neu", "notes": "Mag Kaffee."})[0], 200)
        self.assertEqual(self.writes(), [])
        self.assertEqual(yaml.safe_load((home / "profile.yaml").read_text()),
                         {"display_name": "Neu", "ui_meta": {"hermes-bots": {"shape": "cloud"}}})
        self.assertEqual((home / "memories" / "MEMORY.md").read_text(), "Mag Kaffee.")
        self.ask("PATCH", "/bots/planer", {"about": "A", "soul": "S", "model": "m", "provider": "p", "was": {"soul": "# planer"}})
        self.assertEqual(self.writes(), [("PUT", "/api/profiles/planer/description", {"description": "A"}),
                                         ("PUT", "/api/profiles/planer/soul", {"content": "S"}),
                                         ("PUT", "/api/profiles/planer/model", {"provider": "p", "model": "m"})])
        # The bot wrote something in the meantime: nothing at all is changed.
        status, _ = self.ask("PATCH", "/bots/planer", {"name": "X", "notes": "Weg", "was": {"notes": "Mag Tee."}})
        self.assertEqual((status, (home / "memories" / "MEMORY.md").read_text()), (409, "Mag Kaffee."))
        self.assertEqual(self.get("/bots")[1]["bots"][0]["name"], "Neu")
        self.assertEqual(self.ask("PATCH", "/bots/default", {"name": "X"})[0], 400)
        (home / "profile.yaml").write_text("a: [")
        self.assertEqual(self.ask("PATCH", "/bots/planer", {"name": "X"})[0], 409)
        self.assertEqual((home / "profile.yaml").read_text(), "a: [")

    def test_two_saves_from_the_same_text_dont_both_win(self):
        home = self.bot("planer")
        (home / "memories").mkdir()
        (home / "memories" / "MEMORY.md").write_text("Alt")
        slow_write = bluey_bots.write_atomic

        def write(*a, **k):
            threading.Event().wait(0.2)  # both saves are now past their check, if nothing holds them back
            slow_write(*a, **k)

        with mock.patch.object(bluey_bots, "write_atomic", write):
            results = []
            saves = [threading.Thread(target=lambda n=n: results.append(
                self.ask("PATCH", "/bots/planer", {"notes": n, "was": {"notes": "Alt"}})[0])) for n in ("A", "B")]
            for s in saves:
                s.start()
            for s in saves:
                s.join()
        self.assertEqual(sorted(results), [200, 409])

    def test_deleting_needs_a_backup(self):
        self.bot("planer")
        self.dashboard.exports = False
        self.assertEqual(self.ask("DELETE", "/bots/planer")[0], 502)
        self.assertNotIn("DELETE", [m for m, _, _ in self.writes()])
        self.dashboard.exports = True
        status, answer = self.ask("DELETE", "/bots/planer")
        self.assertEqual(status, 200)
        self.assertTrue((bluey_hub.HOME / "deleted-bots" / answer["backup"]).is_file())
        self.assertEqual(self.writes()[-1][:2], ("DELETE", "/api/profiles/planer"))
        self.assertEqual(self.ask("DELETE", "/bots/default")[0], 400)
        self.assertEqual(self.ask("DELETE", "/bots/nope")[0], 404)

    def test_switches_and_schedules(self):
        self.bot("planer")
        self.assertEqual(self.ask("PUT", "/bots/planer/skills/wetter", {"enabled": False})[0], 200)
        self.assertEqual(self.ask("PUT", "/bots/planer/skills/nope", {"enabled": False})[0], 404)
        self.assertEqual(self.ask("PUT", "/bots/planer/servers/t3", {"enabled": False})[0], 200)
        self.assertEqual(self.ask("PUT", "/bots/planer/servers/t3", {})[0], 400)
        self.assertEqual(self.ask("POST", "/bots/planer/jobs", {"name": "N", "prompt": "P", "when": "every 2h"})[0], 201)
        self.assertEqual(self.ask("POST", "/bots/planer/jobs", {"prompt": "P"})[0], 400)
        self.assertEqual(self.ask("POST", "/bots/planer/jobs/a1/run", {})[0], 200)
        self.assertEqual(self.ask("POST", "/bots/planer/jobs/a1/explode", {})[0], 404)
        self.assertEqual(self.ask("DELETE", "/bots/planer/jobs/a1")[0], 200)
        self.assertEqual([(m, p) for m, p, _ in self.writes()], [
            ("PUT", "/api/skills/toggle?profile=planer"), ("PUT", "/api/mcp/servers/t3/enabled?profile=planer"),
            ("POST", "/api/cron/jobs?profile=planer"), ("POST", "/api/cron/jobs/a1/trigger?profile=planer"),
            ("DELETE", "/api/cron/jobs/a1?profile=planer")])

    def test_tool_switches_count_in_the_apps_too(self):
        self.bot("planer")
        with mock.patch.object(bluey_bots, "api", lambda *a: {"data": [{"name": "web", "enabled": True}]}), \
                mock.patch.object(bluey_bots, "command") as command:
            self.assertEqual(self.ask("PUT", "/bots/planer/tools/web", {"enabled": False})[0], 200)
            self.assertEqual(self.ask("PUT", "/bots/planer/tools/--help", {"enabled": False})[0], 404)
            self.assertEqual([c.args[1:] for c in command.call_args_list], [("planer", "tools", "disable", "web", "--platform", "api_server")])
        self.assertEqual(self.writes(), [("PUT", "/api/tools/toolsets/web?profile=planer", {"enabled": False, "profile": "planer"})])
        # One that only the apps have: the dashboard says 400, it's switched all the same.
        with mock.patch.object(bluey_bots, "api", lambda *a: {"data": [{"name": "mobile_device", "enabled": True}]}), \
                mock.patch.object(bluey_bots, "command"):
            self.assertEqual(self.ask("PUT", "/bots/planer/tools/mobile_device", {"enabled": False})[0], 200)

    @unittest.skipUnless(yaml, "needs PyYAML")
    def test_memory_needs_its_tool(self):
        home, tools = self.bot("planer"), [{"name": "memory", "enabled": False}]
        with mock.patch.object(bluey_bots, "api", lambda *a: {"data": tools}), mock.patch.object(bluey_bots, "command") as command:
            self.assertIs(self.get("/bots/planer")[1]["memory"]["on"], False)
            self.ask("PATCH", "/bots/planer", {"memory_on": True})
            self.assertIn("enable", command.call_args.args)
            tools[0]["enabled"] = True
            self.assertIs(self.get("/bots/planer")[1]["memory"]["on"], True)
            (home / "config.yaml").write_text("memory: {memory_enabled: false, user_profile_enabled: 'no'}")
            self.assertIs(self.get("/bots/planer")[1]["memory"]["on"], False)

    def test_other_websites_change_nothing(self):
        self.bot("planer")
        for site, status in (("cross-site", 403), ("same-site", 403), ("same-origin", 200), ("none", 200)):
            self.assertEqual(self.ask("PUT", "/bots/planer/servers/t3", {"enabled": True}, {"Sec-Fetch-Site": site})[0], status)

    def test_the_dashboard_must_be_on_this_machine(self):
        self.cfg["hermes_screen"]["dashboard_url"] = "http://example.com"
        self.assertEqual(self.ask("POST", "/bots", {"name": "A"})[0], 503)


if __name__ == "__main__":
    unittest.main()
