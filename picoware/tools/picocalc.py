#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Put Pedal Workshop on a PicoCalc and keep it in step with the Mac app.

    python3 tools/picocalc.py install     copy the app to the SD card (card in the Mac)
    python3 tools/picocalc.py sync        merge changes both ways
    python3 tools/picocalc.py update      send a newer app over WiFi (after one install)

`sync` uses the SD card when it is in the Mac, else WiFi: on the PicoCalc open
Library > Applications > ftp-server, and press Back there when done (it has no login).

What sync does: edits, new records and deletions travel both ways. Stock is merged as a
difference (took 2 here, added 10 there = +8). If both sides changed the same text, the
PicoCalc's wins and it is reported. A record changed on one side and deleted on the other
is kept if the Mac changed it, deleted if the Mac deleted it. Clients, jobs, prices and
schematics stay on the Mac. The Mac's files are backed up before they change.
"""
import argparse
import datetime
import ftplib
import io
import json
import os
import shutil
import socket
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
APPS = os.path.join(HERE, "..", "apps")
sys.path.insert(0, APPS)
sys.path.insert(0, os.path.join(HERE, "..", "..", "python"))
from pedalworkshop.models import Component  # noqa: E402
from pedalworkshop.part_value import display_value  # noqa: E402
from pworks import stock as sk  # noqa: E402
from pworks.store import CLIPPED, FILES, FIRST_ID, lines_of, parse  # noqa: E402

CARD = "/Volumes/PICOCALC"
PORT = 2121
STATE = "picocalc_sync"
NAMES = ("components", "projects", "bom_items", "jobs", "supplier_listings")
KINDS = ("part", "project", "row")
TEXT_MAX = 300


class Stop(Exception):
    """A problem to report, with nothing changed."""


# ---- the card, in the Mac or over WiFi ---------------------------------------------
class Card:
    def __init__(self, root):
        self.root = root

    def read(self, rel):
        try:
            with open(os.path.join(self.root, rel), "rb") as f:
                return f.read()
        except FileNotFoundError:
            return None

    def write(self, rel, data):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        side = os.path.join(os.path.dirname(path), "._" + os.path.basename(path))
        if os.path.exists(side):  # macOS leaves these on FAT cards
            os.remove(side)


class Wifi:
    """Picoware's ftp-server app. It never gets a "make folder" command: folders the
    PicoCalc makes break when they fill up."""
    def __init__(self, host, port=PORT):
        self.ftp = ftplib.FTP()
        self.ftp.connect(host, port, timeout=15)
        self.ftp.login()
        self.ftp.set_pasv(True)
        self.ftp.voidcmd("TYPE I")

    def names(self, folder):
        """Names in a folder. None means the list could not be read."""
        try:
            return [n.rstrip("/").rsplit("/", 1)[-1] for n in self.ftp.nlst("/sd/picoware/" + folder)]
        except ftplib.error_perm:
            return None

    def read(self, rel):
        buf = io.BytesIO()
        try:
            self.ftp.retrbinary("RETR /sd/picoware/" + rel, buf.write)
        except ftplib.error_perm:
            return None
        return buf.getvalue()

    def write(self, rel, data):
        self.ftp.storbinary("STOR /sd/picoware/" + rel, io.BytesIO(data))


def put(card, rel, data):
    card.write(rel, data)
    if card.read(rel) != data:
        raise Stop("%s did not arrive intact on the card. Run this again." % rel)


def find_wifi(port=PORT):
    def probe(ip):
        try:
            with socket.create_connection((ip, port), timeout=0.6) as s:
                s.settimeout(1.0)
                return ip if b"Picoware" in s.recv(128) else None
        except OSError:
            return None
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.connect(("10.255.255.255", 1))
        base = s.getsockname()[0].rsplit(".", 1)[0]
    with ThreadPoolExecutor(64) as ex:
        hits = [h for h in ex.map(probe, ("%s.%d" % (base, i) for i in range(1, 255))) if h]
    return hits[0] if hits else None


def open_card(args):
    if not args.host and os.path.isdir(os.path.join(CARD, "picoware")):
        return Card(os.path.join(CARD, "picoware"))
    print("No SD card in the Mac. Looking for the PicoCalc on WiFi ...")
    host = args.host or find_wifi()
    if not host:
        raise Stop("No PicoCalc found. Put its SD card in the Mac, or open "
                   "Library > Applications > ftp-server on it.")
    return Wifi(host)


# ---- the Mac app's files ---------------------------------------------------------------
def data_dir():
    return os.environ.get("PEDALWORKSHOP_DATA_DIR") or os.path.expanduser(
        "~/Library/Application Support/PedalWorkshop")


def read_json(folder, name, default):
    path = os.path.join(folder, name + ".json")
    try:
        with open(path, encoding="utf-8") as f:
            got = json.load(f)
    except FileNotFoundError:
        return default
    except ValueError as e:
        raise Stop("Can't read %s (%s). Nothing was changed." % (path, e))
    if not isinstance(got, type(default)):
        raise Stop("Unexpected content in %s. Nothing was changed." % path)
    return got


def write_json(folder, changed):
    """Write several files, each swapped in whole, all at the last moment."""
    for name, data in changed.items():
        with open(os.path.join(folder, name + ".json.tmp"), "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, sort_keys=True, ensure_ascii=False)
    for name in changed:
        path = os.path.join(folder, name + ".json")
        os.replace(path + ".tmp", path)


def app_running():
    return subprocess.run(["pgrep", "-x", "Pedal Workshop"], stdout=subprocess.DEVNULL).returncode == 0


# ---- Mac records as the PicoCalc sees them ------------------------------------------------
def clip(text):
    """Long or many-line text is shortened; the PicoCalc then won't edit it."""
    text = text or ""
    if len(text) <= TEXT_MAX and "\n" not in text and "\r" not in text:
        return text
    return " ".join(text[:TEXT_MAX].split()) + CLIPPED


PART_KEYS = (None, "category", "value", "quantity", "min_quantity", "location", "description", "mpn")
PROJECT_KEYS = (None, "name", "effect_type", "status", "notes", "description")
ROW_KEYS = (None, "project_id", "component_id", "reference", "category", "value", "quantity",
            "is_optional", "notes")
KEYS = (PART_KEYS, PROJECT_KEYS, ROW_KEYS)
NUMBERS = ("quantity", "min_quantity", "is_optional", "project_id")


def view_one(kind, d):
    out = [d["id"]]
    for k in KEYS[kind][1:]:
        if k == "component_id":
            out.append(d.get(k))
        elif k in NUMBERS:
            out.append(int(d.get(k) or 0))
        elif k == "value" and kind == 0:
            out.append(clip(display_value(Component.from_dict(d))))
        else:
            out.append(clip(d.get(k)))
    return out


def view(mac):
    """(parts, projects, rows) for the PicoCalc. Leftover rows of deleted projects stay behind."""
    projects = {d["id"] for d in mac["projects"]}
    return [[view_one(0, d) for d in mac["components"]], [view_one(1, d) for d in mac["projects"]],
            [view_one(2, d) for d in mac["bom_items"] if d["project_id"] in projects]]


# ---- merge --------------------------------------------------------------------------------
def slug(name):
    return "-".join("".join(c if c.isalnum() else " " for c in name.lower()).split())


def merge(mac, base, card, known, now):
    """Bring the card's changes since `base` into `mac` (changed in place).
    `known` maps ids made on the PicoCalc to Mac ids, from an earlier sync whose result
    never reached the card. Returns (id maps, list of things to tell the user)."""
    say = []
    maps = [dict((int(k), v) for k, v in m.items()) for m in known]
    lists = [mac["components"], mac["projects"], mac["bom_items"]]
    jobs, listings = mac["jobs"], mac["supplier_listings"]
    used = [[r.get("component_id") for r in mac["bom_items"] + listings],
            [r.get("project_id") for r in mac["bom_items"] + jobs], []]
    old_keys = {d["id"]: sk.part_key(v[sk.P_CAT], v[sk.P_VAL])
                for d, v in ((d, view_one(0, d)) for d in mac["components"])}

    card_projects = {r[0] for r in card[1]}

    def mac_id(kind, rid):
        return maps[kind].get(rid, rid)

    def to_mac(kind, i, v):
        """A field as the Mac stores it. Links get the Mac's id."""
        k = KEYS[kind][i]
        if k == "project_id":
            return mac_id(1, v)
        if k == "component_id":
            return None if v is None else mac_id(0, v)
        if k in NUMBERS or k in ("category", "value", "name", "status"):
            return v
        return v or None

    for kind in range(3):
        recs = lists[kind]
        by_id = {d["id"]: d for d in recs}
        was = {r[0]: r for r in base[kind]}
        have = set()
        for r in card[kind]:
            have.add(r[0])
            old = was.get(r[0])
            if old is None:  # made on the PicoCalc
                if kind == 2 and mac_id(1, r[sk.R_PID]) not in {d["id"] for d in lists[1]}:
                    say.append("Dropped %s: its project was deleted on the Mac" % r[sk.R_VAL])
                    continue
                d = {"id": max([0] + list(by_id) + [i for i in used[kind] if i is not None]) + 1,
                     "created_at": now}
                for i in range(1, len(r)):
                    d[KEYS[kind][i]] = to_mac(kind, i, r[i])
                if kind < 2:
                    d["updated_at"] = now
                if kind == 1:
                    d["slug"] = slug(r[sk.J_NAME])
                maps[kind][r[0]] = d["id"]
                recs.append(d)
                by_id[d["id"]] = d
                say.append("New on the Mac: %s %s" % (KINDS[kind], r[sk.R_VAL if kind == 2 else
                                                                   sk.P_VAL if kind == 0 else sk.J_NAME]))
                continue
            if r == old:
                continue
            d = by_id.get(mac_id(kind, r[0]))
            if d is None:
                say.append("Kept deleted: a %s you changed on the PicoCalc" % KINDS[kind])
                continue
            cur = view_one(kind, d)
            for i in range(1, len(r)):
                if r[i] == old[i]:
                    continue
                k = KEYS[kind][i]
                new = to_mac(kind, i, r[i])
                if kind == 0 and k == "quantity":
                    d[k] = max(0, cur[i] + r[i] - old[i])
                    continue
                if to_mac(kind, i, old[i]) != to_mac(kind, i, cur[i]) and new != to_mac(kind, i, cur[i]):
                    say.append("Both changed %s %s: kept the PicoCalc's (%s, not %s)"
                               % (KINDS[kind], k.replace("_", " "), r[i], cur[i]))
                d[k] = new
                if kind == 0 and k in ("category", "value"):
                    d["value_numeric"] = None
                    d["subcategory" if k == "category" else "value_unit"] = None
            if kind < 2:
                d["updated_at"] = now
        for rid, old in was.items():
            if rid in have:
                continue
            d = by_id.get(mac_id(kind, rid))  # deleted on the PicoCalc
            if d is None:
                continue
            same = [to_mac(kind, i, old[i]) == to_mac(kind, i, v) for i, v in
                    enumerate(view_one(kind, d)) if i]
            alive = {x["id"] for x in lists[1]}
            if kind == 2 and d["project_id"] in alive and old[sk.R_PID] not in card_projects:
                continue  # its project was deleted on the PicoCalc but kept here
            parent_gone = kind == 2 and d["project_id"] not in alive
            if not all(same) and not parent_gone:
                say.append("Kept a %s you deleted on the PicoCalc: the Mac had changed it" % KINDS[kind])
                continue
            recs.remove(d)
            say.append("Deleted on the Mac: %s %s" % (KINDS[kind], old[sk.R_VAL if kind == 2 else
                                                                     sk.P_VAL if kind == 0 else sk.J_NAME]))

    # The same clean-up the Mac app does after a delete or a changed value.
    parts = {d["id"]: d for d in lists[0]}
    gone_projects = {mac_id(1, r[0]) for r in base[1]} - {d["id"] for d in lists[1]}
    lists[2][:] = [r for r in lists[2] if r["project_id"] not in gone_projects]
    for r in lists[2]:
        cid = r.get("component_id")
        if cid is None:
            continue
        if cid not in parts:
            r["component_id"] = None
            continue
        p = view_one(0, parts[cid])
        old, new = old_keys.get(cid), sk.part_key(p[sk.P_CAT], p[sk.P_VAL])
        want = sk.part_key(r["category"], r["value"])
        if (old and old[2] and old != new and (new[2] or new[0] != old[0])
                and sk.satisfies(old, want) and not sk.satisfies(new, want)):
            r["component_id"] = None
    for j in jobs:
        if j.get("project_id") in gone_projects:
            j["project_id"] = None
    gone_parts = {mac_id(0, r[0]) for r in base[0]} - set(parts)
    listings[:] = [x for x in listings if x.get("component_id") not in gone_parts]
    return maps, say


# ---- sync ---------------------------------------------------------------------------------
def load_card(card):
    """The newest good save: (header, slot, [parts, projects, rows]). None = no data yet."""
    best, seen = None, False
    for slot, name in enumerate(FILES):
        raw = card.read("pworks/" + name)
        if raw is None:
            continue
        seen = True
        got = parse(raw.split(b"\n"))
        if got and (best is None or got[0][2] > best[0][2]):
            best = (got[0], slot, list(got[1:]))
    if seen and best is None:
        raise Stop("The PicoCalc's workshop files can't be read. Nothing was changed.")
    return best


def sync(card, folder, first=None, running=app_running, now=None):
    """`first` settles a first sync when the card already has a workshop of its own:
    "add" puts its records on the Mac as new ones, "replace" drops them."""
    now = now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if not os.path.exists(os.path.join(folder, "components.json")):
        raise Stop("No Pedal Workshop data in %s. Open the Mac app once first." % folder)
    mac = {n: read_json(folder, n, []) for n in NAMES}
    before = json.dumps(mac, sort_keys=True)
    state = read_json(folder, STATE, {})
    got = load_card(card)
    if got is None and isinstance(card, Wifi) and "pworks" not in (card.names("") or []):
        raise Stop("Open Pedal Workshop on the PicoCalc once, then sync again.")
    head, slot, data = got or (["pworks", 1, 0, 0, FIRST_ID, 0, 0, 0], 1, [[], [], []])
    # A sync the card never received left its result in "used": start from there, so
    # no change is counted twice.
    match = [s for s in (state.get("sent"), state.get("used")) if s and s["sync"] == head[3] and got]
    maps, say = [{}, {}, {}], []
    if match:
        maps, say = merge(mac, match[0]["base"], data, match[0]["maps"], now)
    elif any(data):
        if first == "add":
            maps, say = merge(mac, [[], [], []], data, maps, now)
        elif first != "replace":
            raise Stop("The PicoCalc has a workshop that was not synced with this Mac before.\n"
                       "  sync --add       add its parts and projects to the Mac's\n"
                       "  sync --replace   drop it and copy the Mac's workshop over\n"
                       "Nothing was changed.")
    changed = json.dumps(mac, sort_keys=True) != before
    if changed and running():
        raise Stop("Quit the Pedal Workshop app first: the PicoCalc has changes for it. "
                   "Nothing was changed.")
    result = view(mac)
    last = max([head[3]] + [s["sync"] for s in (state.get("sent"), state.get("used")) if s])
    new_id = max(last + 1, int(datetime.datetime.now().timestamp()) - 1700000000)
    state = {"sent": {"sync": new_id, "base": result, "maps": [{}, {}, {}]}}
    if got and (match or first != "replace"):  # what was replaced is not a starting point
        state["used"] = {"sync": head[3], "base": data, "maps": maps}
    files = {STATE: state}
    if changed:
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        keep = os.path.join(folder, "picocalc-backups", stamp)
        os.makedirs(keep)
        for n in NAMES + (STATE,):
            if os.path.exists(os.path.join(folder, n + ".json")):
                shutil.copy2(os.path.join(folder, n + ".json"), keep)
        old = json.loads(before)
        files.update((n, mac[n]) for n in NAMES if mac[n] != old[n])
        say.append("The Mac's files from before are in " + keep)
    write_json(folder, files)
    out = b"".join(ln + b"\n" for ln in lines_of(head[2] + 1, new_id, head[4], *result))
    put(card, "pworks/" + FILES[1 - slot], out)
    say.append("In step: %d parts, %d projects, %d parts-list rows" % tuple(map(len, result)))
    return say


# ---- the app itself --------------------------------------------------------------------------
def app_files():
    """entry point last, so a half-finished copy is not started"""
    pkg = os.path.join(APPS, "pworks")
    names = ["pworks/" + n for n in sorted(os.listdir(pkg)) if n.endswith((".py", ".txt"))]
    return names + ["PedalWorkshop.py"]


def send_app(card):
    if isinstance(card, Wifi):
        have = card.names("apps/pworks")
        if not have or "app.py" not in have:
            raise Stop("Install from the SD card the first time: the PicoCalc can't safely "
                       "make the app's folder itself.")
    for rel in app_files():
        with open(os.path.join(APPS, rel), "rb") as f:
            put(card, "apps/" + rel, f.read())
        print("  ok", rel)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=("install", "update", "sync"))
    ap.add_argument("--host", help="the PicoCalc's address, shown by ftp-server (default: search)")
    ap.add_argument("--eject", action="store_true", help="eject the SD card when done")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--add", dest="first", action="store_const", const="add",
                   help="first sync: add the PicoCalc's own records to the Mac's")
    g.add_argument("--replace", dest="first", action="store_const", const="replace",
                   help="first sync: replace the PicoCalc's own records with the Mac's")
    args = ap.parse_args()
    try:
        card = open_card(args)
        if args.what == "install" and not isinstance(card, Card):
            raise Stop("Put the PicoCalc's SD card in the Mac to install.")
        if args.what == "sync":
            print("\n".join(sync(card, data_dir(), args.first)))
        else:
            send_app(card)
            print("Pedal Workshop is on the PicoCalc: Library > Applications > PedalWorkshop")
        if args.eject and isinstance(card, Card):
            subprocess.run(["diskutil", "eject", CARD], check=True)
    except (Stop, OSError, ftplib.Error, subprocess.CalledProcessError) as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
