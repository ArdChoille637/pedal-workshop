# SPDX-License-Identifier: MIT
# The workshop on the SD card: parts, projects and parts lists. `st` is Picoware's
# Storage (or a stand-in in tests).
#
# Everything is in one text file, one short JSON list per line, so it is read and
# written in small pieces (the PicoCalc has no room for a big block of memory).
# Picoware's card driver replaces a file by deleting it first, so a power cut during a
# save would lose it. Saves therefore go to a.txt and b.txt in turn. Each ends with a
# checksum, and the newest complete one is used.
#
#   ["pworks", 1, save number, sync id, next new id, parts, projects, rows]
#   ...one line per part, then per project, then per parts-list row (see stock.py)...
#   ["end", checksum]
#
# The sync id is negative until the first sync with the Mac.
#
# tools/picocalc.py reads and writes the same file to sync with the Mac app. Records made
# here get ids from FIRST_ID up, which the Mac app never reaches, so they cannot clash.
# Only 3 files are ever in the folder: one made by the PicoCalc itself holds 6 safely.
from binascii import crc32
from json import dumps, loads
from pworks.stock import (
    P_ID, P_CAT, P_VAL, P_QTY, J_ID, R_PID, R_CID, R_CAT, R_VAL, MAX_QTY, part_key, satisfies,
)

ROOT = "/picoware/pworks"
FILES = ("a.txt", "b.txt")
FIRST_ID = 1000000
CHUNK = 1024
CLIPPED = " [...]"  # ends a text the Mac shortened: shown here, edited on the Mac
WIDTHS = (8, 6, 9)  # fields in a part, a project, a row


def parse(lines):
    """(header, parts, projects, rows) from the file's lines (bytes), or None if the
    file is cut short or damaged."""
    head, out, crc, want = None, ([], [], []), 0, 0
    try:
        for ln in lines:
            rec = loads(ln.decode())
            if head is None:
                if rec[0] != "pworks" or rec[1] != 1 or len(rec) != 8:
                    return None
                head = rec
            elif rec[0] == "end":
                if rec[1] != crc or any(len(out[i]) != head[5 + i] for i in range(3)):
                    return None
                return head, out[0], out[1], out[2]
            else:
                while want < 2 and len(out[want]) == head[5 + want]:
                    want += 1
                if len(rec) != WIDTHS[want]:
                    return None
                out[want].append(rec)
            crc = crc32(ln, crc) & 0xffffffff
    except (ValueError, TypeError, IndexError, KeyError, UnicodeError):
        pass
    return None


def lines_of(seq, sync, nid, parts, projects, rows):
    """The file as lines of bytes, without line ends."""
    crc = 0
    head = ["pworks", 1, seq, sync, nid, len(parts), len(projects), len(rows)]
    for group in ((head,), parts, projects, rows):
        for rec in group:
            ln = dumps(rec).encode()
            crc = crc32(ln, crc) & 0xffffffff
            yield ln
    yield dumps(["end", crc]).encode()


class Store:
    def __init__(self, st, root=ROOT):
        self.st = st
        self.root = root
        self.parts, self.projects, self.rows = [], [], []
        self.seq = self.sync = 0
        self.nid = FIRST_ID
        self.slot = 1         # the file that holds the newest save
        self.dirty = False
        self.shape = 0        # goes up when parts are added, removed or become another part
        self.error = ""       # set = files are there but unreadable: nothing is saved
        if not st.exists(root):
            st.mkdir(root)
        self.load()

    # ---- files -------------------------------------------------------------------
    def _lines(self, path):
        at, rest = 0, b""
        size = self.st.size(path)
        while at < size:
            data = self.st.read_chunked(path, at, min(CHUNK, size - at))
            if not data:
                return
            at += len(data)
            got = (rest + data).split(b"\n")
            rest = got.pop()
            for ln in got:
                yield ln

    def _seq_of(self, path):
        """Save number in a file's first line (-1 = unreadable)."""
        try:
            for ln in self._lines(path):
                return int(loads(ln.decode())[2])
        except Exception:
            pass
        return -1

    def load(self):
        have = []
        for i in range(2):
            p = self.root + "/" + FILES[i]
            if self.st.exists(p):
                have.append((self._seq_of(p), i))
        for _, i in sorted(have, reverse=True):  # newest first
            got = parse(self._lines(self.root + "/" + FILES[i]))
            if got:
                head, self.parts, self.projects, self.rows = got
                self.seq, self.sync, self.nid = head[2], head[3], max(head[4], FIRST_ID)
                self.slot = i
                return
        if have:
            self.error = "Saved data can't be read"
        from os import urandom
        r = urandom(4)  # a new workshop: its own negative sync id, until the Mac gives one
        self.sync = -1 - (r[0] | r[1] << 8 | r[2] << 16 | (r[3] & 31) << 24)

    def save(self):
        """Write everything to the older of the two files. True when it is on the card."""
        if self.error:
            return False
        slot = 1 - self.slot
        path = self.root + "/" + FILES[slot]
        buf, mode, total = b"", "w", 0
        for ln in lines_of(self.seq + 1, self.sync, self.nid, self.parts, self.projects, self.rows):
            if buf and len(buf) + len(ln) >= CHUNK:
                if not self.st.write(path, buf.decode(), mode):
                    return False
                total += len(buf)
                buf, mode = b"", "a"
            buf += ln + b"\n"
        if not self.st.write(path, buf.decode(), mode) or self.st.size(path) != total + len(buf):
            return False
        self.seq += 1
        self.slot = slot
        self.dirty = False
        return True

    def settings(self):
        cfg = {"anim": "smooth", "theme": 0}
        try:
            p = self.root + "/cfg.json"
            if self.st.exists(p):
                got = loads(self.st.read(p))
                for k in cfg:
                    if type(got.get(k)) is type(cfg[k]):
                        cfg[k] = got[k]
        except Exception:
            pass
        return cfg

    def save_settings(self, cfg):
        return self.st.write(self.root + "/cfg.json", dumps(cfg))

    # ---- records -------------------------------------------------------------------
    def new_id(self):
        self.nid += 1
        return self.nid - 1

    def find(self, group, rid):
        for r in group:
            if r[0] == rid:
                return r
        return None

    def rows_of(self, pid):
        return [r for r in self.rows if r[R_PID] == pid]

    def add_part(self, cat, val, qty=0):
        p = [self.new_id(), cat, val, min(qty, MAX_QTY), 5, "", "", ""]
        self.parts.append(p)
        self.shape += 1
        self.dirty = True
        return p

    def add_project(self, name):
        j = [self.new_id(), name, "", "design", "", ""]
        self.projects.append(j)
        self.dirty = True
        return j

    def add_row(self, pid, cat, val):
        r = [self.new_id(), pid, None, "", cat, val, 1, 0, ""]
        self.rows.append(r)
        self.dirty = True
        return r

    def set_part(self, p, i, v):
        """Change one field. When a 10k part becomes a 47k part, rows that asked for
        10k must not follow it. Renamed parts and deliberate substitutes stay linked."""
        if p[i] == v:
            return
        old = part_key(p[P_CAT], p[P_VAL])
        p[i] = v
        self.dirty = True
        if i not in (P_CAT, P_VAL):
            return
        self.shape += 1
        new = part_key(p[P_CAT], p[P_VAL])
        if not old[2] or old == new or not (new[2] or new[0] != old[0]):
            return
        for r in self.rows:
            if r[R_CID] == p[P_ID]:
                want = part_key(r[R_CAT], r[R_VAL])
                if satisfies(old, want) and not satisfies(new, want):
                    r[R_CID] = None

    def set_row(self, r, i, v):
        """Change one field. A row that now asks for another part loses its link."""
        if r[i] == v:
            return
        old = part_key(r[R_CAT], r[R_VAL])
        r[i] = v
        if i in (R_CAT, R_VAL) and part_key(r[R_CAT], r[R_VAL]) != old:
            r[R_CID] = None
        self.dirty = True

    def adjust(self, p, d):
        """Add d pieces (or take them away). Stock stays within 0 and the limit; a
        larger number from an old file may only go down."""
        q = p[P_QTY] + d
        p[P_QTY] = max(0, q if d < 0 else min(q, max(MAX_QTY, p[P_QTY])))
        self.dirty = True

    def delete_part(self, p):
        self.parts.remove(p)
        for r in self.rows:
            if r[R_CID] == p[P_ID]:
                r[R_CID] = None
        self.shape += 1
        self.dirty = True

    def delete_project(self, j):
        self.projects.remove(j)
        self.rows = [r for r in self.rows if r[R_PID] != j[J_ID]]
        self.dirty = True

    def delete_row(self, r):
        self.rows.remove(r)
        self.dirty = True

    def load_sample(self, lines):
        """Fill an empty workshop from sample.txt (same format as a save)."""
        got = parse(lines)
        if not got or self.error or self.parts or self.projects:
            return False
        ids = {None: None}
        for group in got[1:]:
            for rec in group:
                ids[(id(group), rec[0])] = self.new_id()
        pk, jk = id(got[1]), id(got[2])
        for group in got[1:]:
            for rec in group:
                rec[0] = ids[(id(group), rec[0])]
        for r in got[3]:
            r[R_PID] = ids[(jk, r[R_PID])]
            r[R_CID] = ids[(pk, r[R_CID])] if r[R_CID] is not None else None
        self.parts, self.projects, self.rows = got[1:]
        self.shape += 1
        self.dirty = True
        return True
