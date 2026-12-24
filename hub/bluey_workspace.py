"""The workspace the Keramik apps and Hermes share: tasks, notes, the pomodoro and meeting notes.

workspace.json keeps every item the way the apps write it (Shared/Workspace.swift); the newest version wins. `seq` counts
the changes, so an app only asks for what came after the last number it saw. Of a deleted item only its id stays.

Before this, notes were files (notes/<id>.md) and tasks a list (todos.json). They are taken over once, the first time
the workspace is opened, and then kept in before-workspace/. Their old ids still work.
"""
import fcntl
import json
import os
import re
import secrets
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

from bluey_bots import write_atomic

HOME = Path(os.environ.get("BLUEY_HUB_HOME", Path.home() / "bluey-hub"))
FILE, LOCK = HOME / "workspace.json", HOME / ".lock"
OLD_NOTES, OLD_TODOS, KEPT = HOME / "notes", HOME / "todos.json", HOME / "before-workspace"

LISTS = ("todos", "notes", "pomodoroLog")
SINGLES = ("pomodoro", "sorting", "meetings")  # the last two belong to the Mac
OLD_IDS = uuid.UUID("5d0f7a5e-6f0b-4c51-9d0c-3f6a4c1f7e21")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


# ---------------------------------------------------------------- the file

def ensure_home():
    HOME.mkdir(parents=True, exist_ok=True)
    os.chmod(HOME, 0o700)


@contextmanager
def locked():
    ensure_home()
    with open(LOCK, "a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


@contextmanager
def workspace():
    """The workspace, alone; saved when something changed."""
    with locked():
        new = not FILE.exists()
        ws = take_over() if new else json.loads(FILE.read_text(encoding="utf-8"))
        before = ws["seq"]
        yield ws
        if new or ws["seq"] != before:
            write_atomic(FILE, json.dumps(ws, ensure_ascii=False, separators=(",", ":")))
        if new:
            for old in (OLD_NOTES, OLD_TODOS):
                if old.exists():
                    KEPT.mkdir(mode=0o700, exist_ok=True)
                    old.rename(KEPT / old.name)


def take_over():
    ws = {"store": secrets.token_hex(8), "seq": 0, "old": [], "single": {}, **{kind: {} for kind in LISTS}}
    for path in sorted(OLD_NOTES.glob("*.md")):
        raw, meta = path.read_text(encoding="utf-8"), {}
        if raw.startswith("<!--bluey ") and "-->\n" in raw:
            head, raw = raw.split("-->\n", 1)
            try:
                meta = json.loads(head[len("<!--bluey "):])
            except ValueError:
                pass
        changed = path.stat().st_mtime
        title, body = split_text(raw)
        put(ws, "notes", {"id": item_id(path.stem), "title": title, "body": body, "pinned": bool(meta.get("pinned")),
                          "createdAt": iso(meta.get("created", changed)), "updatedAt": iso(meta.get("updated", changed)), "deleted": False})
        ws["old"].append(item_id(path.stem))
    for t in json.loads(OLD_TODOS.read_text(encoding="utf-8")) if OLD_TODOS.exists() else []:
        todo = {"id": item_id(t["id"]), "title": t["title"], "notes": t.get("notes") or "", "done": bool(t.get("done")), "important": False,
                "createdAt": iso(t["created"]), "updatedAt": iso(t["updated"]), "deleted": False}
        if t.get("due"):
            todo["due"] = noon(t["due"])
        if t.get("completed"):
            todo["completedAt"] = iso(t["completed"])
        put(ws, "todos", todo)
    return ws


# ---------------------------------------------------------------- items

def item_id(value):
    """Swift's way to write an id; ids from before the workspace always become the same new one."""
    try:
        return str(uuid.UUID(str(value))).upper()
    except ValueError:
        return str(uuid.uuid5(OLD_IDS, str(value))).upper()


def iso(seconds=None):
    moment = datetime.fromtimestamp(time.time() if seconds is None else seconds, timezone.utc)
    return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def seconds(text):
    try:
        return datetime.fromisoformat(str(text).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def noon(day):
    """A day as a time that is on that day everywhere in Europe."""
    return day + "T12:00:00.000Z"


def stamp(item):
    return seconds(item.get("updatedAt"))


def put(ws, kind, item):
    if item.get("deleted") and kind != "pomodoroLog":
        item = {k: item[k] for k in ("id", "createdAt", "updatedAt", "deleted") if k in item}
    ws["seq"] += 1
    ws[kind][item["id"]] = {"seq": ws["seq"], "item": item}


def sync(body):
    """An app sends what it changed and what it saw last, and gets everything newer."""
    if not isinstance(body, dict):
        raise ValueError("expected a JSON object")
    with workspace() as ws:
        after = int(body.get("after") or 0)
        if body.get("store") != ws["store"] or after > ws["seq"]:
            after = 0  # another store, or one from a backup: start over
        sent = set()
        for kind in LISTS:
            for item in body.get(kind) or []:
                item["id"] = str(uuid.UUID(item["id"])).upper()
                old = ws[kind].get(item["id"])
                if stamp(item) <= (stamp(old["item"]) if old else 0):
                    continue
                if kind == "notes" and item.get("hubNoteID"):
                    same_note(ws, item)
                put(ws, kind, item)
                sent.add(item["id"])
        single = ws["single"]
        for name in SINGLES:
            new, old = body.get(name), single.get(name)
            if new is None or (old and new == old["item"]) or (name == "pomodoro" and old and stamp(new) <= stamp(old["item"])):
                continue
            ws["seq"] += 1
            single[name] = {"seq": ws["seq"], "item": new}
            sent.add(name)
        answer = {"store": ws["store"], "seq": ws["seq"]}
        for kind in LISTS:
            answer[kind] = [e["item"] for k, e in ws[kind].items() if e["seq"] > after and k not in sent]
        answer.update({name: e["item"] for name, e in single.items() if e["seq"] > after and name not in sent})
        return answer


def same_note(ws, item):
    """The Mac used to copy a note here by hand (hubNoteID). Such a copy goes when the note itself arrives,
    unless its text was changed here since."""
    twin = item_id(item["hubNoteID"])
    if twin in ws["old"]:
        ws["old"].remove(twin)
        copy = ws["notes"].get(twin, {}).get("item")
        if twin != item["id"] and copy and not copy.get("deleted") and stamp(copy) <= stamp(item) + 60:
            put(ws, "notes", {**copy, "deleted": True, "updatedAt": iso()})


def find(ws, kind, wanted):
    entry = ws[kind].get(item_id(wanted))
    return dict(entry["item"]) if entry and not entry["item"].get("deleted") else None


def change(ws, kind, item, **fields):
    item.update(fields, updatedAt=iso(max(time.time(), stamp(item) + 0.001)))
    put(ws, kind, item)
    return item


def remove(kind, wanted):
    with workspace() as ws:
        item = find(ws, kind, wanted)
        if item:
            change(ws, kind, item, deleted=True)
        return bool(item)


def visible(ws, kind):
    return [e["item"] for e in ws[kind].values() if not e["item"].get("deleted")]


# ---------------------------------------------------------------- notes, for Hermes and Quick Notes: one text, the first line is the title

def split_text(text):
    first, _, rest = text.partition("\n")
    title = first.strip().lstrip("#").strip()
    return (title, rest) if title else ("", text)


def show_note(n, full=True):
    title, body = n.get("title") or "", n.get("body") or ""
    text = title + "\n" + body if title and body else title or body
    first = next((line.strip().lstrip("#").strip() for line in text.splitlines() if line.strip(" #")), "")
    note = {"id": n["id"], "title": first[:120] or ("Handschrift" if n.get("drawing") else "Untitled"), "pinned": bool(n.get("pinned")),
            "created": seconds(n.get("createdAt")), "updated": stamp(n)}
    if n.get("drawing"):
        note["handwriting"] = True
    if full:
        note["body"] = text
    else:
        note["preview"] = " ".join(line.strip() for line in text.splitlines()[1:] if line.strip())[:140]
    return note


def list_notes():
    with workspace() as ws:
        return sorted((show_note(n, full=False) for n in visible(ws, "notes")), key=lambda n: (not n["pinned"], -n["updated"]))


def read_note(nid):
    with workspace() as ws:
        note = find(ws, "notes", nid)
        return show_note(note) if note else None


def create_note(text, pinned=False):
    title, body = split_text(text)
    with workspace() as ws:
        note = {"id": item_id(uuid.uuid4()), "createdAt": iso(), "deleted": False}
        return show_note(change(ws, "notes", note, title=title, body=body, pinned=bool(pinned)))


def update_note(nid, text=None, pinned=None):
    with workspace() as ws:
        note = find(ws, "notes", nid)
        if not note:
            return None
        fields = {}
        if text is not None:
            fields["title"], fields["body"] = split_text(text)
        if pinned is not None:
            fields["pinned"] = bool(pinned)
        return show_note(change(ws, "notes", note, **fields))


def delete_note(nid):
    return remove("notes", nid)


# ---------------------------------------------------------------- tasks

def clean_due(due):
    if due in (None, "", "none", "null"):
        return None
    if not DATE_RE.match(str(due)):
        raise ValueError("due must be YYYY-MM-DD")
    return noon(str(due))


def show_todo(t):
    due, done = t.get("due"), bool(t.get("done"))
    return {"id": t["id"], "title": t.get("title", ""), "notes": t.get("notes", ""), "important": bool(t.get("important")),
            "due": datetime.fromtimestamp(seconds(due)).strftime("%Y-%m-%d") if due else None,
            "done": done, "created": seconds(t.get("createdAt")), "updated": stamp(t),
            "completed": seconds(t["completedAt"]) if done and t.get("completedAt") else None,
            "list": "Inbox"}  # iPhone apps from before the workspace need it


def list_todos(include_done=False):
    with workspace() as ws:
        todos = [show_todo(t) for t in visible(ws, "todos")]
    if not include_done:
        cutoff = time.time() - 86400  # done items stay visible for a day
        todos = [t for t in todos if not t["done"] or (t["completed"] or 0) > cutoff]
    return sorted(todos, key=lambda t: (t["done"], t["due"] or "9999", t["created"]))


def create_todo(title, notes="", due=None):
    title = (title or "").strip()
    if not title:
        raise ValueError("title is required")
    due = clean_due(due)
    with workspace() as ws:
        todo = {"id": item_id(uuid.uuid4()), "done": False, "important": False, "createdAt": iso(), "deleted": False}
        if due:
            todo["due"] = due
        return show_todo(change(ws, "todos", todo, title=title[:300], notes=notes or ""))


def update_todo(tid, **changes):
    with workspace() as ws:
        todo = find(ws, "todos", tid)
        if not todo:
            return None
        if changes.get("title") is not None:
            todo["title"] = str(changes["title"]).strip()[:300] or todo["title"]
        if changes.get("notes") is not None:
            todo["notes"] = str(changes["notes"])
        if changes.get("important") is not None:
            todo["important"] = bool(changes["important"])
        if "due" in changes:
            todo["due"] = clean_due(changes["due"])
        if changes.get("done") is not None:
            todo["done"] = bool(changes["done"])
            todo["completedAt"] = iso() if todo["done"] else None
        return show_todo(change(ws, "todos", {k: v for k, v in todo.items() if v is not None}))


def delete_todo(tid):
    return remove("todos", tid)


def changes():
    """The newest change of each kind, for iPhone apps from before the workspace."""
    with workspace() as ws:
        return {kind: max([stamp(e["item"]) for e in ws[kind].values()] or [0]) for kind in ("notes", "todos")}
