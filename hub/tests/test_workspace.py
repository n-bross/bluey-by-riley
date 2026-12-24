"""The workspace the apps and Hermes share.  Run: python3 -m unittest discover -s hub/tests"""
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

os.environ.setdefault("BLUEY_HUB_HOME", tempfile.mkdtemp(prefix="bluey-hub-test-"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bluey_hub  # noqa: E402
import bluey_workspace as w  # noqa: E402

KEY = "test-key-" + "x" * 20


def item(at, **fields):
    return {"id": str(uuid.uuid4()).upper(), "createdAt": at, "updatedAt": at, "deleted": False, **fields}


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="bluey-hub-ws-"))
        patch = mock.patch.multiple(w, HOME=self.home, FILE=self.home / "workspace.json", LOCK=self.home / ".lock",
                                    OLD_NOTES=self.home / "notes", OLD_TODOS=self.home / "todos.json", KEPT=self.home / "before-workspace")
        patch.start()
        self.addCleanup(patch.stop)

    def old_files(self):
        (self.home / "notes").mkdir()
        meta = {"pinned": True, "created": 1_790_000_000, "updated": 1_790_000_100.25}
        (self.home / "notes" / "a7bdbe0689c0.md").write_text("<!--bluey %s-->\n# Einkauf\n\nMilch" % json.dumps(meta))
        (self.home / "todos.json").write_text(json.dumps([
            {"id": "3316a49216", "title": "Zahnarzt", "notes": "", "due": "2026-11-20", "list": "Inbox", "done": False,
             "created": 1_790_000_000, "updated": 1_790_000_000, "completed": None}]))

    def test_old_files_are_taken_over_once_and_kept(self):
        self.old_files()
        todo = w.list_todos()[0]
        self.assertEqual((todo["title"], todo["due"], todo["done"]), ("Zahnarzt", "2026-11-20", False))
        note = w.read_note("a7bdbe0689c0")  # the old id still finds it
        self.assertEqual((note["title"], note["body"], note["pinned"], note["updated"]), ("Einkauf", "Einkauf\n\nMilch", True, 1_790_000_100.25))
        self.assertEqual(note["id"], str(uuid.UUID(note["id"])).upper())
        self.assertFalse((self.home / "notes").exists() or (self.home / "todos.json").exists())
        self.assertTrue((self.home / "before-workspace" / "notes" / "a7bdbe0689c0.md").exists())
        self.assertTrue(w.update_todo("3316a49216", done=True)["done"])
        self.assertEqual(len(w.list_todos(include_done=True)), 1)

    def test_newest_version_wins_and_only_news_come_back(self):
        a = item("2026-12-24T10:00:00.000Z", title="A", done=False)
        first = w.sync({"todos": [a]})
        self.assertEqual(first["todos"], [])  # not what it just sent itself
        phone = w.sync({})
        self.assertEqual(phone["todos"], [a])
        newer, older = {**a, "title": "neu", "updatedAt": "2026-12-24T10:00:01.000Z"}, {**a, "title": "alt", "updatedAt": "2026-12-24T09:00:00.000Z"}
        w.sync({"store": phone["store"], "after": phone["seq"], "todos": [newer]})
        self.assertEqual(w.sync({"store": phone["store"], "after": phone["seq"], "todos": [older]})["todos"], [newer])
        last = w.sync({"store": phone["store"], "after": phone["seq"]})
        self.assertEqual(w.sync({"store": last["store"], "after": last["seq"]}), {"store": last["store"], "seq": last["seq"], "todos": [], "notes": [], "pomodoroLog": []})

    def test_another_store_starts_over(self):
        a = item("2026-12-24T10:00:00.000Z", title="A")
        w.sync({"todos": [a]})
        self.assertEqual(w.sync({"store": "other", "after": 1})["todos"], [a])
        self.assertEqual(w.sync({"store": w.sync({})["store"], "after": 99})["todos"], [a])

    def test_what_hermes_does_reaches_the_apps(self):
        seen = w.sync({})
        w.create_todo("Müll", due="2026-12-26")
        w.create_note("# Idee\nZeile")
        news = w.sync({"store": seen["store"], "after": seen["seq"]})
        self.assertEqual((news["todos"][0]["title"], news["todos"][0]["due"]), ("Müll", "2026-12-26T12:00:00.000Z"))
        self.assertEqual((news["notes"][0]["title"], news["notes"][0]["body"]), ("Idee", "Zeile"))

    def test_hermes_keeps_what_it_does_not_know(self):
        a = item("2026-12-24T10:00:00.000Z", title="A", notes="", done=False, important=True, route={"place": "me"}, due="2026-12-24T22:30:00.000Z")
        n = item("2026-12-24T10:00:00.000Z", title="Skizze", body="Text", drawing={"strokes": [1]})
        w.sync({"todos": [a], "notes": [n]})
        w.update_todo(a["id"].lower(), title="B", due="none")
        w.update_note(n["id"], "Skizze\nmehr Text")
        news = w.sync({})
        todo, note = news["todos"][0], news["notes"][0]
        self.assertEqual((todo["title"], todo["important"], todo["route"], "due" in todo), ("B", True, {"place": "me"}, False))
        self.assertEqual((note["body"], note["drawing"]), ("mehr Text", {"strokes": [1]}))
        self.assertNotIn("strokes", json.dumps(w.read_note(n["id"])))
        self.assertGreater(w.stamp(todo), w.stamp(a))

    def test_nothing_of_a_deleted_note_stays(self):
        n = item("2026-12-24T10:00:00.000Z", title="Geheim", body="ganz privat")
        w.sync({"notes": [n]})
        self.assertTrue(w.delete_note(n["id"]))
        self.assertFalse(w.delete_note(n["id"]))
        self.assertIsNone(w.update_note(n["id"], "wieder da"))
        self.assertEqual(w.list_notes(), [])
        self.assertTrue(w.sync({})["notes"][0]["deleted"])
        self.assertNotIn("privat", (self.home / "workspace.json").read_text())

    def test_a_copied_note_is_not_there_twice(self):
        self.old_files()
        mac = item("2026-09-21T14:15:00.100Z", title="Einkauf", body="Milch", hubNoteID="a7bdbe0689c0")
        self.assertLess(abs(w.stamp(mac) - 1_790_000_100.25), 1)
        w.sync({"notes": [mac]})
        self.assertEqual([n["id"] for n in w.list_notes()], [mac["id"]])

    def test_a_copy_changed_on_the_server_stays(self):
        self.old_files()
        mac = item("2026-09-20T10:00:00.000Z", title="Einkauf", body="Milch", hubNoteID="a7bdbe0689c0")
        w.sync({"notes": [mac]})
        self.assertEqual(len(w.list_notes()), 2)
        w.sync({"notes": [{**mac, "updatedAt": "2026-12-24T10:00:00.000Z"}]})  # and is never looked at again
        self.assertEqual(len(w.list_notes()), 2)

    def test_what_belongs_to_the_mac_is_replaced(self):
        w.sync({"meetings": [{"id": "1"}], "pomodoro": {"phase": "focus", "updatedAt": "2026-12-24T10:00:00.000Z"}})
        seen = w.sync({})
        self.assertEqual((seen["meetings"], seen["pomodoro"]["phase"]), ([{"id": "1"}], "focus"))
        w.sync({"meetings": [], "pomodoro": {"phase": "idle", "updatedAt": "2026-12-24T09:00:00.000Z"}})
        news = w.sync({"store": seen["store"], "after": seen["seq"]})
        self.assertEqual((news["meetings"], "pomodoro" in news), ([], False))

    def test_through_http_with_the_key(self):
        httpd = ThreadingHTTPServer(("127.0.0.1", 0), bluey_hub.Handler)
        httpd.cfg = {"key": KEY}
        threading.Thread(target=httpd.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)

        def post(body, key=KEY):
            request = urllib.request.Request("http://127.0.0.1:%d/workspace" % httpd.server_address[1], method="POST",
                                             data=json.dumps(body).encode(), headers={"Authorization": "Bearer " + key})
            try:
                with urllib.request.urlopen(request, timeout=5) as answer:
                    return answer.status, json.loads(answer.read())
            except urllib.error.HTTPError as e:
                return e.code, None

        self.assertEqual(post({"todos": [item("2026-12-24T10:00:00.000Z", title="A")]})[0], 200)
        self.assertEqual(len(post({})[1]["todos"]), 1)
        self.assertEqual(post({}, key="wrong")[0], 401)
        self.assertEqual(post({"todos": [{"id": "kaputt"}]})[0], 400)
        self.assertEqual(post([])[0], 400)


if __name__ == "__main__":
    unittest.main()
