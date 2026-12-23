"""Keramik Hub artifact sharing over real HTTP on 127.0.0.1.  Run: python3 -m unittest discover -s hub/tests"""
import http.client
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

TMP = tempfile.mkdtemp(prefix="bluey-hub-test-")
os.environ["BLUEY_HUB_HOME"] = os.path.join(TMP, "hub-home")
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bluey_hub  # noqa: E402

KEY = "test-key-" + "x" * 20
FAKE_MP3 = b"ID3\x04\x00\x00\x00\x00\x00\x00" + b"\xff\xfb\x90\x00" * 64


class ArtifactTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = Path(TMP) / "artifacts"
        cls.root.mkdir()
        cls.outside = Path(TMP) / "secret"
        cls.outside.mkdir()
        (cls.outside / "private.mp3").write_bytes(FAKE_MP3)
        cfg = {"key": KEY, "artifact_dirs": [str(cls.root)], "hermes_url": "http://127.0.0.1:9", "hermes_key": ""}
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), bluey_hub.Handler)
        cls.httpd.cfg = cfg
        cls.base = "http://127.0.0.1:%d" % cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def call(self, method, path, body=None, key=KEY, headers=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method)
        if key:
            req.add_header("Authorization", "Bearer " + key)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), e.read()

    def share(self, path, **kw):
        status, _, raw = self.call("POST", "/artifacts", {"path": str(path)}, **kw)
        return status, json.loads(raw or b"{}")

    def test_share_and_download(self):
        f = self.root / "elevenlabs-probe.mp3"
        f.write_bytes(FAKE_MP3)
        status, meta = self.share(f)
        self.assertEqual(status, 201)
        self.assertEqual(meta["name"], "elevenlabs-probe.mp3")
        self.assertEqual(meta["mime"], "audio/mpeg")
        self.assertEqual(meta["size"], len(FAKE_MP3))
        self.assertNotIn("path", meta)  # the server path never leaves the hub
        self.assertRegex(meta["id"], bluey_hub.ARTIFACT_ID_RE)
        status, headers, body = self.call("GET", "/artifacts/" + meta["id"])
        self.assertEqual(status, 200)
        self.assertEqual(body, FAKE_MP3)
        self.assertEqual(headers["Content-Type"], "audio/mpeg")
        self.assertEqual(headers["Cache-Control"], "private, no-store")
        # Sharing the unchanged file again gives the same stable id.
        self.assertEqual(self.share(f)[1]["id"], meta["id"])

    def test_tailnet_login_is_enough(self):
        f = self.root / "tailnet.mp3"
        f.write_bytes(FAKE_MP3)
        self.httpd.cfg["tailnet_logins"] = ["me@example.com"]
        try:
            status, meta = self.share(f, key=None, headers={"Tailscale-User-Login": "me@example.com"})
            self.assertEqual(status, 201)
            status, _, body = self.call("GET", "/artifacts/" + meta["id"], key=None,
                                        headers={"Tailscale-User-Login": "me@example.com"})
            self.assertEqual((status, body), (200, FAKE_MP3))
        finally:
            self.httpd.cfg.pop("tailnet_logins")

    def test_missing_authorization(self):
        f = self.root / "auth.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        for key in (None, "wrong"):
            self.assertEqual(self.share(f, key=key)[0], 401)
            status, _, body = self.call("GET", "/artifacts/" + meta["id"], key=key)
            self.assertEqual(status, 401)
            self.assertNotIn(FAKE_MP3, body)
        status, _, _ = self.call("GET", "/artifacts/" + meta["id"], key=None,
                                 headers={"Tailscale-User-Login": "stranger@example.com"})
        self.assertEqual(status, 401)

    def test_refused_body_does_not_leak_into_next_request(self):
        # A kept-alive connection (like the screen proxy's) must not glue an unread body onto the next request.
        f = self.root / "keepalive.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        conn = http.client.HTTPConnection("127.0.0.1", self.httpd.server_address[1], timeout=5)
        try:
            body = json.dumps({"path": str(f)})
            conn.request("POST", "/artifacts", body=body, headers={"Content-Type": "application/json"})
            first = conn.getresponse(); first.read()
            self.assertEqual(first.status, 401)
            try:
                conn.request("GET", "/artifacts/" + meta["id"])
                second = conn.getresponse(); second.read()
                status = second.status
            except (http.client.RemoteDisconnected, ConnectionError, BrokenPipeError):
                status = "closed"  # also fine: the server dropped the dirty connection
            self.assertIn(status, (401, "closed"))
        finally:
            conn.close()

    def test_outside_root_and_traversal_refused(self):
        self.assertEqual(self.share(self.outside / "private.mp3")[0], 403)
        self.assertEqual(self.share(str(self.root) + "/../secret/private.mp3")[0], 403)
        # Missing files outside the folder answer 403 too: no probing of the file system.
        self.assertEqual(self.share(self.outside / "nope.mp3")[0], 403)
        self.assertEqual(self.share("relative/x.mp3")[0], 400)
        link = self.root / "sneaky.mp3"
        link.symlink_to(self.outside / "private.mp3")
        self.assertEqual(self.share(link)[0], 403)

    def test_only_audio(self):
        f = self.root / "notes.txt"
        f.write_text("hello")
        self.assertEqual(self.share(f)[0], 415)

    def test_missing_file(self):
        self.assertEqual(self.share(self.root / "never-made.mp3")[0], 404)
        f = self.root / "deleted-later.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        f.unlink()
        status, _, body = self.call("GET", "/artifacts/" + meta["id"])
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(body)["error"], "file not found")

    def test_unknown_or_malformed_id(self):
        self.assertEqual(self.call("GET", "/artifacts/00000000-0000-4000-8000-000000000000")[0], 404)
        self.assertEqual(self.call("GET", "/artifacts/..%2F..%2Fetc%2Fpasswd")[0], 404)
        self.assertEqual(self.call("GET", "/artifacts/not-an-id")[0], 404)

    def test_symlink_swapped_after_sharing_is_refused(self):
        f = self.root / "swap.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        f.unlink()
        f.symlink_to(self.outside / "private.mp3")
        status, _, body = self.call("GET", "/artifacts/" + meta["id"])
        self.assertEqual(status, 403)
        self.assertNotIn(FAKE_MP3, body)


    def test_explicit_empty_artifact_dirs_shares_nothing(self):
        self.assertEqual(bluey_hub.artifact_roots({"artifact_dirs": []}), [])
        f = self.root / "off.mp3"
        f.write_bytes(FAKE_MP3)
        with self.assertRaises(bluey_hub.ArtifactError) as e:
            bluey_hub.check_artifact_file(str(f), {"artifact_dirs": []})
        self.assertEqual(e.exception.status, 403)

    def test_file_replaced_between_check_and_open_is_refused(self):
        f = self.root / "race.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        original = bluey_hub.check_artifact_file

        def check_then_swap(path, cfg):
            result = original(path, cfg)
            f.unlink()
            f.write_bytes(b"other" * 10)  # a new inode at the same path, after the check
            return result

        bluey_hub.check_artifact_file = check_then_swap
        try:
            with self.assertRaises(bluey_hub.ArtifactError) as e:
                bluey_hub.open_artifact(meta["id"], self.httpd.cfg)
        finally:
            bluey_hub.check_artifact_file = original
        self.assertEqual(e.exception.status, 403)

    def test_parent_dir_swapped_for_symlink_is_refused(self):
        # Simulates the race where a parent folder becomes a symlink between resolve() and stat(): stat() and
        # a path-based open() would then agree on the out-of-root file. The open must start from the root.
        sub = self.root / "sub"
        sub.mkdir()
        f = sub / "inner.mp3"
        f.write_bytes(FAKE_MP3)
        _, meta = self.share(f)
        original = bluey_hub.check_artifact_file
        outside_dir = self.outside / "sub"
        outside_dir.mkdir()
        (outside_dir / "inner.mp3").write_bytes(b"SECRET" * 10)

        def check_then_swap(path, cfg):
            real, mime, _ = original(path, cfg)
            f.unlink()
            sub.rmdir()
            sub.symlink_to(outside_dir)
            return real, mime, os.stat(real)  # stat() raced onto the outside file

        bluey_hub.check_artifact_file = check_then_swap
        try:
            with self.assertRaises(bluey_hub.ArtifactError) as e:
                bluey_hub.open_artifact(meta["id"], self.httpd.cfg)
        finally:
            bluey_hub.check_artifact_file = original
        self.assertEqual(e.exception.status, 403)

if __name__ == "__main__":
    unittest.main()
