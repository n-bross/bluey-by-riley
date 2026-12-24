"""Hermes' bots for Keramik Hub: who they are, everything about each of them, and making, changing and deleting them.

Bots are Hermes' named profiles (~/.hermes/profiles/<bot>); "default" is Hermes itself. Reading and small texts come
from the profile's own files. Everything Hermes has rules for (making and deleting a bot, its model, skills, tools,
schedules) goes through Hermes: the dashboard on this machine (the one named in `hermes_screen` of the hub's config),
its API server, or the `hermes` command. The apps never see keys, server addresses or paths.
"""
import base64
import fcntl
import json
import os
import re
import secrets
import shutil
import subprocess
import threading
import time
import unicodedata
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path
from urllib.parse import quote, urlencode, urlsplit
from zoneinfo import ZoneInfo

BOT_ID_RE = re.compile(r"[a-z0-9][a-z0-9_-]{0,63}")
AVATAR_MAX_BYTES = 200_000
TEXT_MAX = 200_000
PNG = b"\x89PNG"
MEMORY_FILES = {"notes": "MEMORY.md", "user": "USER.md"}
DIRECT = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # this machine only, never through a proxy


_CHANGE_LOCKS = {}
_CHANGE_LOCKS_GUARD = threading.Lock()


def change_lock(bot):
    """One save per bot at a time, so two saves from the same `was` can't both pass the check."""
    with _CHANGE_LOCKS_GUARD:
        return _CHANGE_LOCKS.setdefault(bot, threading.Lock())


class BotError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def write_atomic(path, text, mode=0o600):
    data = text if isinstance(text, bytes) else text.encode("utf-8")
    tmp = path.with_name("%s.%s.tmp" % (path.name, secrets.token_hex(4)))
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def hermes_home():
    return Path.home() / ".hermes"


def hermes_env(home=None):
    """Hermes' own API server settings (or a bot's), so the hub needs no copy of its key."""
    env = {}
    path = (home or hermes_home()) / ".env"
    if path.exists():
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            m = re.match(r"\s*(?:export\s+)?([A-Z0-9_]+)\s*=\s*(.*)\s*$", line)
            if m:
                env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


def read_yaml(path):
    try:
        import yaml  # comes with Hermes; without it a bot only has its id and picture
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
    except Exception:  # no such file, or not readable as YAML
        return {}
    return data if isinstance(data, dict) else {}


def read_text(path):
    try:
        return path.read_text(encoding="utf-8-sig", errors="replace")[:TEXT_MAX]
    except OSError:
        return ""


def one_line(value):
    return " ".join(value.split()) if isinstance(value, str) else ""


# ---------------------------------------------------------------- the list

def bot_home(bot):
    """The folder of one of Hermes' named profiles. None if there's no such bot (any more)."""
    profiles = hermes_home() / "profiles"
    if not BOT_ID_RE.fullmatch(bot) or (profiles / ".deleted" / bot).exists():
        return None
    home = profiles / bot
    return home if any((home / f).is_file() for f in ("profile.yaml", "SOUL.md", "config.yaml")) else None


def bot_name(bot, meta):
    if bot == "default":
        return "Hermes"
    return one_line(meta.get("display_name"))[:60] or "-".join(p[:1].upper() + p[1:] for p in re.split("[-_]", bot) if p)


def bot_info(bot, home):
    meta = read_yaml(home / "profile.yaml")
    about = one_line(meta.get("description"))
    avatar = home / "assets" / "avatar.png"
    try:
        picture = avatar.read_bytes() if avatar.stat().st_size <= AVATAR_MAX_BYTES else b""
    except OSError:
        picture = b""
    return {"id": bot, "name": bot_name(bot, meta), "about": about if len(about) <= 200 else about[:199] + "\u2026",
            "avatar": base64.b64encode(picture).decode() if picture.startswith(PNG) else None}


def list_bots():
    try:
        ids = sorted(p.name for p in (hermes_home() / "profiles").iterdir())
    except OSError:
        return []
    return [bot_info(bot, home) for bot, home in ((b, bot_home(b)) for b in ids) if home]


def bot_key(home):
    """The bot's own API key; Hermes reads it anew with every request. Makes one if it has none."""
    usable = lambda: (lambda key: key if len(key) >= 16 else None)(hermes_env(home).get("API_SERVER_KEY", ""))
    if usable():
        return usable()
    path = (home / ".env").resolve()
    with open(path.with_name(path.name + ".lock"), "a") as lock:  # the lock Hermes takes, too
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not usable():
            lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
            lines = [l for l in lines if not re.match(r"\s*(?:export\s+)?API_SERVER_KEY\s*=", l)]
            write_atomic(path, "\n".join(lines + ["API_SERVER_KEY=" + secrets.token_hex(32)]) + "\n")
    return usable()


# ---------------------------------------------------------------- talking to Hermes

def send(url, headers, method, body, timeout):
    request = urllib.request.Request(url, method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode("utf-8"))
    request.add_header("Content-Type", "application/json")
    try:
        with DIRECT.open(request, timeout=timeout) as resp:
            return json.loads(resp.read() or b"null")
    except urllib.error.HTTPError as e:
        try:
            answer = json.loads(e.read())
            detail = answer.get("detail") or answer.get("error") or ""
            detail = detail.get("message", "") if isinstance(detail, dict) else detail
        except Exception:
            detail = ""
        ours = e.code in (401, 403) or e.code >= 500  # not the app's fault
        raise BotError(502 if ours else e.code, detail if isinstance(detail, str) and detail
                       else "Hermes hat mit einem Fehler geantwortet (%d)." % e.code)
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise BotError(502, "Hermes antwortet gerade nicht (%s)." % type(e).__name__)


def can_manage(cfg):
    screen = cfg.get("hermes_screen") or {}
    return bool(screen.get("dashboard_url") and screen.get("token_file"))


def dashboard(cfg, method, path, body=None, timeout=45, **query):
    """One request to the Hermes dashboard on this machine."""
    if not can_manage(cfg):
        raise BotError(503, "Dafür braucht der Hub das Hermes-Dashboard (hermes_screen in seiner config.json).")
    screen = cfg["hermes_screen"]
    url = urlsplit(screen["dashboard_url"])
    if url.scheme != "http" or url.hostname not in ("127.0.0.1", "localhost", "::1") or url.username:
        raise BotError(503, "Das Hermes-Dashboard muss auf diesem Rechner laufen.")
    try:
        token = Path(screen["token_file"]).expanduser().read_text(encoding="utf-8").strip()
    except OSError:
        raise BotError(503, "Der Hub kann den Zugang zum Hermes-Dashboard nicht lesen.")
    address = "http://%s%s" % (url.netloc, path) + ("?" + urlencode(query) if query else "")
    return send(address, {"X-Hermes-Session-Token": token}, method, body, timeout)


def api(cfg, bot, home, path, timeout=30):
    """One read from Hermes' API server, as this bot."""
    if bot == "default":
        key, prefix = cfg.get("hermes_key"), ""
    else:
        key, prefix = bot_key(home), "/p/" + bot
    if not key:
        raise BotError(503, "Hermes' API-Server ist auf diesem Rechner nicht eingerichtet.")
    return send(cfg["hermes_url"].rstrip("/") + prefix + path, {"Authorization": "Bearer " + key}, "GET", None, timeout)


def command(cfg, bot, *args):
    """The `hermes` command for one bot, for what no API offers."""
    tool = cfg.get("hermes_command") or shutil.which("hermes") or str(Path.home() / ".local/bin/hermes")
    try:
        done = subprocess.run([tool, "-p", bot, *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise BotError(502, "Der Befehl hermes ging nicht (%s)." % type(e).__name__)
    if done.returncode:
        raise BotError(502, "Hermes hat das nicht übernommen.")


# ---------------------------------------------------------------- everything about one bot

def find(bot):
    home = hermes_home() if bot == "default" else bot_home(bot)
    if not home:
        raise BotError(404, "Diesen Bot gibt es in Hermes nicht mehr.")
    return home


def memory(config, home):
    config = config.get("memory")
    config = config if isinstance(config, dict) else {}
    off = lambda key: str(config.get(key, True)).lower() in ("false", "0", "no", "off")
    limit = lambda key, usual: config[key] if isinstance(config.get(key), int) else usual
    return {"notes": read_text(home / "memories" / "MEMORY.md"), "user": read_text(home / "memories" / "USER.md"),
            "on": not (off("memory_enabled") and off("user_profile_enabled")),
            "notes_limit": limit("memory_char_limit", 2200), "user_limit": limit("user_char_limit", 1375),
            "provider": one_line(config.get("provider")) or None}


def utc_offset(config):
    """Seconds between UTC and the clock its schedules go by: the bot's own time zone, or this machine's."""
    name = config.get("timezone")
    try:
        zone = ZoneInfo(name.strip()) if isinstance(name, str) and name.strip() else None
    except Exception:  # Hermes falls back as well
        zone = None
    return int((datetime.now(zone) if zone else datetime.now().astimezone()).utcoffset().total_seconds())


def job(j):
    schedule = j.get("schedule")
    return {"id": str(j.get("id")), "name": one_line(j.get("name")) or "Ohne Namen", "prompt": j.get("prompt") or "",
            "when": one_line(j.get("schedule_display") or (schedule.get("display") if isinstance(schedule, dict) else schedule)),
            "enabled": bool(j.get("enabled")) and not j.get("paused_at"), "next": j.get("next_run_at"),
            "last": j.get("last_run_at"), "status": j.get("last_status"),
            "error": one_line(j.get("last_error"))[:400] or None}


def details(bot, cfg):
    """Everything about a bot in one answer. A part Hermes can't give right now is null."""
    home = find(bot)
    meta = read_yaml(home / "profile.yaml")
    config = read_yaml(home / "config.yaml")
    model = config.get("model")
    model = model if isinstance(model, dict) else {"default": model}

    def skills():
        rows = dashboard(cfg, "GET", "/api/skills", profile=bot)
        return [{"name": s["name"], "about": one_line(s.get("description")), "category": s.get("category") or None,
                 "enabled": bool(s.get("enabled")), "uses": s.get("usage") or 0, "origin": s.get("provenance")} for s in rows]

    def tools():
        # Hermes keeps one list per place. What counts here is the one for the apps; the switches change both.
        rows = api(cfg, bot, home, "/v1/toolsets")["data"]
        return [{"name": t["name"], "label": re.sub(r"^[^\w]+", "", t.get("label") or t["name"]), "enabled": bool(t.get("enabled")),
                 "ready": bool(t.get("configured", True)), "tools": t.get("tools") or []} for t in rows]

    def servers():
        rows = dashboard(cfg, "GET", "/api/mcp/servers", profile=bot)["servers"]
        return [{"name": s["name"], "kind": s.get("transport") or "", "enabled": bool(s.get("enabled"))} for s in rows]

    def usage():
        totals = dashboard(cfg, "GET", "/api/analytics/usage", profile=bot, days=30)["totals"]
        return {"chats": totals.get("total_sessions") or 0, "calls": totals.get("total_api_calls") or 0,
                "tokens": sum(totals.get(k) or 0 for k in ("total_input", "total_output"))}

    parts = {"skills": skills, "tools": tools, "servers": servers, "usage": usage,
             "jobs": lambda: [job(j) for j in dashboard(cfg, "GET", "/api/cron/jobs", profile=bot)]}
    out, problem = {}, None
    with ThreadPoolExecutor(len(parts)) as pool:
        waiting = {name: pool.submit(part) for name, part in parts.items()}
        for name, part in waiting.items():
            try:
                out[name] = part.result()
            except (BotError, KeyError, TypeError, AttributeError) as e:
                out[name] = None
                problem = problem or (str(e) if isinstance(e, BotError) else "Hermes hat etwas Unerwartetes geantwortet.")
    remembers = memory(config, home)
    if any(t["name"] == "memory" and not t["enabled"] for t in out["tools"] or []):
        remembers["on"] = False  # it needs the tool, too
    return {"id": bot, "name": bot_name(bot, meta), "about": (meta.get("description") or "").strip(),
            "soul": read_text(home / "SOUL.md"), "model": one_line(model.get("default")) or None,
            "provider": one_line(model.get("provider")) or None, "memory": remembers, "utc_offset": utc_offset(config),
            "problem": problem, **out}


def chats(bot, cfg, offset=0):
    """Its chats, wherever they took place, 50 at a time."""
    rows = api(cfg, bot, find(bot), "/api/sessions?limit=50&offset=%d" % offset)["data"]
    found = [{"id": s["id"], "title": one_line(s.get("title")) or None, "preview": one_line(s.get("preview"))[:200],
              "source": s.get("source") or "", "messages": s.get("message_count") or 0,
              "last": s.get("last_active") or s.get("started_at") or 0}
             for s in rows if not s.get("hidden") and not s.get("is_internal_child")]
    return {"chats": found, "more": len(rows) == 50}


def chat(bot, cfg, session):
    rows = api(cfg, bot, find(bot), "/api/sessions/%s/messages?limit=200&order=latest" % quote(session, safe=""))["data"]
    out = []
    for m in rows:
        text = m.get("content")
        if isinstance(text, list):  # text next to pictures
            text = "\n".join(p.get("text", "") for p in text if isinstance(p, dict))
        if m.get("role") in ("user", "assistant") and (text or "").strip():
            out.append({"role": m["role"], "text": text[:20_000], "at": m.get("timestamp") or 0})
        elif m.get("role") == "tool":
            out.append({"role": "tool", "text": one_line(text or "")[:300], "tool": m.get("tool_name"), "at": m.get("timestamp") or 0})
    return sorted(out, key=lambda m: m["at"])


# ---------------------------------------------------------------- changing a bot

def picture(value):
    try:
        data = base64.b64decode(value, validate=True)
    except (ValueError, TypeError):
        data = b""
    if not data.startswith(PNG) or len(data) > AVATAR_MAX_BYTES:
        raise BotError(400, "Das Bild muss ein kleines PNG sein (höchstens 200 KB).")
    return data


def set_picture(home, data):
    folder = home / "assets"
    folder.mkdir(exist_ok=True)
    write_atomic(folder / "avatar.png", data, 0o644)
    for other in ("avatar.jpg", "avatar.jpeg", "avatar.webp"):  # Hermes wants one picture per bot
        (folder / other).unlink(missing_ok=True)


def clean_name(value):
    name = one_line(value)
    if not name or len(name) > 60:
        raise BotError(400, "Der Name braucht 1 bis 60 Zeichen.")
    return name


def set_name(home, name):
    """Only what it's called. Its id and folder stay, so chats, schedules and tasks still find it."""
    try:
        import yaml
    except ImportError:
        raise BotError(503, "Dafür fehlt PyYAML in der Python-Umgebung des Hubs.")
    path = home / "profile.yaml"
    meta = read_yaml(path)
    if path.exists() and not meta and path.read_text(encoding="utf-8").strip():
        raise BotError(409, "Die profile.yaml dieses Bots ist kaputt. Ich ändere sie lieber nicht.")
    meta["display_name"] = name
    write_atomic(path, yaml.safe_dump(meta, sort_keys=False, allow_unicode=True), 0o644)


def new_id(name):
    plain = name.lower().translate({ord(a): b for a, b in {"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"}.items()})
    plain = unicodedata.normalize("NFKD", plain).encode("ascii", "ignore").decode()
    plain = re.sub(r"[^a-z0-9]+", "-", plain).strip("-")[:40].strip("-")
    return plain if plain and plain not in ("hermes", "default", "test", "tmp", "root", "sudo") else ("bot-" + plain).strip("-")


def text_of(body, key):
    value = body.get(key)
    if value is not None and (not isinstance(value, str) or len(value) > TEXT_MAX):
        raise BotError(400, "Der Text ist zu lang.")
    return value


def create(body, cfg):
    name, about, soul = clean_name(body.get("name")), (text_of(body, "about") or "").strip(), (text_of(body, "soul") or "").strip()
    image = picture(body["avatar"]) if body.get("avatar") else None
    bot, source = new_id(name), body.get("from") or None
    if source:
        find(source)
    if (hermes_home() / "profiles" / bot).exists():
        raise BotError(409, "Einen Bot mit diesem Namen gibt es schon.")
    order = {"name": bot, "description": about}
    if source:
        order["clone_from"] = source
    if soul or not source:
        order["soul"] = soul or ("Du bist %s. %s" % (name, about)).strip()
    dashboard(cfg, "POST", "/api/profiles", order, timeout=300)  # copies skills and logins, that takes a while
    home = find(bot)
    if name != bot_name(bot, {}):
        set_name(home, name)
    if image:
        set_picture(home, image)
    bot_key(home)
    return bot_info(bot, home)


def change(bot, body, cfg):
    """Changes only what is in `body`. `was` holds the texts the app started from: if Hermes or the bot changed one in
    the meantime, nothing is overwritten."""
    home = find(bot)
    if bot == "default" and {"name", "avatar"} & set(body):
        raise BotError(400, "Name und Bild von Hermes selbst änderst du in Hermes.")
    files = {"soul": home / "SOUL.md", **{k: home / "memories" / f for k, f in MEMORY_FILES.items()}}
    was = body.get("was") if isinstance(body.get("was"), dict) else {}
    texts = {k: text_of(body, k) for k in ("about", *files) if k in body}
    if any(v is None for v in texts.values()):
        raise BotError(400, "Da fehlt der Text.")
    with change_lock(bot):
        _check_and_write(bot, body, cfg, home, files, was, texts)
    return details(bot, cfg)


def _check_and_write(bot, body, cfg, home, files, was, texts):
    for key in texts:
        if key in was and key in files and was[key] != read_text(files[key]):
            raise BotError(409, "Der Text hat sich inzwischen geändert. Lade die Seite neu und versuch es noch mal.")
    name = clean_name(body["name"]) if "name" in body else None
    image = picture(body["avatar"]) if body.get("avatar") else None
    if name:
        set_name(home, name)
    if image:
        set_picture(home, image)
    path = "/api/profiles/" + bot
    if "about" in texts:
        dashboard(cfg, "PUT", path + "/description", {"description": texts["about"].strip()})
    if "soul" in texts:
        dashboard(cfg, "PUT", path + "/soul", {"content": texts["soul"]})
    if body.get("model") and body.get("provider"):
        dashboard(cfg, "PUT", path + "/model", {"provider": str(body["provider"]), "model": str(body["model"])})
    for key in MEMORY_FILES:
        if key in texts:
            files[key].parent.mkdir(mode=0o700, exist_ok=True)
            write_atomic(files[key], texts[key])
    if "memory_on" in body:
        for key in ("memory_enabled", "user_profile_enabled"):
            command(cfg, bot, "config", "set", "memory." + key, "true" if body["memory_on"] else "false")
        if body["memory_on"]:
            switch(bot, cfg, "tools", "memory", True)


def delete(bot, cfg, folder):
    """Deletes a bot, after Hermes packed it into an archive in `folder` (without its keys and logins)."""
    if bot == "default":
        raise BotError(400, "Hermes selbst kann man hier nicht löschen.")
    find(bot)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    archive = folder / ("%s-%s.tar.gz" % (bot, time.strftime("%Y-%m-%d-%H%M%S")))
    made = dashboard(cfg, "POST", "/api/profiles/%s/export" % bot, {"output": str(archive)}, timeout=300)
    if not Path(str(made.get("archive"))).is_file():
        raise BotError(502, "Es gab keine Sicherung, deshalb habe ich den Bot nicht gelöscht.")
    dashboard(cfg, "DELETE", "/api/profiles/" + bot, timeout=300)
    return {"ok": True, "backup": archive.name}


def switch(bot, cfg, kind, name, on):
    home = find(bot)
    if not isinstance(on, bool):
        raise BotError(400, "enabled fehlt.")
    if kind == "skills":
        if name not in (s["name"] for s in dashboard(cfg, "GET", "/api/skills", profile=bot)):
            raise BotError(404, "Diesen Skill hat der Bot nicht.")
        dashboard(cfg, "PUT", "/api/skills/toggle", {"name": name, "enabled": on, "profile": bot}, profile=bot)
    elif kind == "servers":
        dashboard(cfg, "PUT", "/api/mcp/servers/%s/enabled" % quote(name, safe=""), {"enabled": on, "profile": bot}, profile=bot)
    else:
        if name not in (t["name"] for t in api(cfg, bot, home, "/v1/toolsets")["data"]):
            raise BotError(404, "Dieses Werkzeug kennt Hermes nicht.")
        command(cfg, bot, "tools", "enable" if on else "disable", name, "--platform", "api_server")  # chats in the apps
        try:
            dashboard(cfg, "PUT", "/api/tools/toolsets/" + quote(name, safe=""), {"enabled": on, "profile": bot}, profile=bot)
        except BotError as e:
            if e.status not in (400, 404):  # some tools only exist for the apps (mobile_device)
                raise
    return {"ok": True}


def jobs(method, bot, cfg, parts, body):
    find(bot)
    if method == "POST" and not parts:
        prompt, when = (text_of(body, "prompt") or "").strip(), one_line(body.get("when"))
        if not prompt or not when:
            raise BotError(400, "Ein Zeitplan braucht eine Aufgabe und eine Zeit.")
        return 201, job(dashboard(cfg, "POST", "/api/cron/jobs", {
            "prompt": prompt, "schedule": when, "name": one_line(body.get("name"))[:80]}, profile=bot))
    if not parts or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", parts[0]):
        raise BotError(404, "Diesen Zeitplan gibt es nicht.")
    path = "/api/cron/jobs/" + parts[0]
    if method == "DELETE" and len(parts) == 1:
        dashboard(cfg, "DELETE", path, profile=bot)
        return 200, {"ok": True}
    action = {"pause": "pause", "resume": "resume", "run": "trigger"}.get(parts[1]) if len(parts) == 2 else None
    if method != "POST" or not action:
        raise BotError(404, "Das kann ein Zeitplan nicht.")
    dashboard(cfg, "POST", "%s/%s" % (path, action), profile=bot)
    return 200, {"ok": True}


# ---------------------------------------------------------------- routes

def handle(method, parts, query, body, cfg, data):
    """(status, answer) for /bots and everything below it. `parts`: the path after /bots, `data`: the hub's folder."""
    if not parts:
        if method == "GET":
            return 200, {"bots": list_bots(), "manage": can_manage(cfg)}
        if method == "POST":
            return 201, create(body, cfg)
        raise BotError(405, "method not allowed")
    bot, rest = parts[0], parts[1:]
    if not rest:
        if method == "GET":
            return 200, details(bot, cfg)
        if method == "PATCH":
            return 200, change(bot, body, cfg)
        if method == "DELETE":
            return 200, delete(bot, cfg, data / "deleted-bots")
        raise BotError(405, "method not allowed")
    kind, rest = rest[0], rest[1:]
    if kind == "chats" and method == "GET" and len(rest) <= 1:
        if rest:
            return 200, {"messages": chat(bot, cfg, rest[0])}
        offset = query.get("offset", "0")
        return 200, chats(bot, cfg, int(offset) if offset.isdigit() else 0)
    if kind == "log" and method == "GET" and not rest:
        find(bot)
        file = "errors" if query.get("file") == "errors" else "agent"
        lines = dashboard(cfg, "GET", "/api/logs", profile=bot, file=file, lines=200).get("lines") or []
        return 200, {"lines": [str(l).rstrip("\n")[:2000] for l in lines]}
    if kind == "skills" and method == "GET" and len(rest) == 1:
        find(bot)
        return 200, {"content": dashboard(cfg, "GET", "/api/skills/content", profile=bot, name=rest[0])["content"][:TEXT_MAX]}
    if kind in ("skills", "tools", "servers") and method == "PUT" and len(rest) == 1:
        return 200, switch(bot, cfg, kind, rest[0], body.get("enabled"))
    if kind == "jobs":
        return jobs(method, bot, cfg, rest, body)
    raise BotError(404, "not found")
