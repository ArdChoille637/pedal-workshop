"""A stand-in SD card that copies the two habits of the PicoCalc's card driver that can
lose songs. The desktop simulator and an ordinary folder on a computer have neither,
so code that is wrong for the device passes there. Both habits were read from the
driver's source (Picoware: src/MicroPython/sd/fat32.c and sd_mp.c).

1. A folder made through mkdir() has room for 16 slots, and the driver only prepares
   those. "." and ".." use two. Every file or folder in it uses one slot, plus one
   more for each 13 characters of its name (so 2 slots up to 13 characters, 3 up to
   26). A slot whose file was removed is used again. The folder stays readable only
   while its last slot has never been used: that empty slot is the end mark. This
   card raises CardBroken the moment a write would use it. Six short-named entries
   fit; a seventh does not.
   Folders made with premake() stand for folders made on a computer: no limit.

2. listdir() of any folder but the top one also returns "." and "..". On the real
   card, remove(folder + "/..") empties the folder's parent, and remove(folder + "/.")
   the folder itself. Here both raise CardBroken, so a test fails instead of a
   song being lost.
"""


class CardBroken(AssertionError):
    pass


def slots_for(name):
    return (len(name) + 12) // 13 + 1


class _Dir:
    def __init__(self, device_made):
        self.device_made = device_made
        self.slots = [".", ".."]  # one item per slot: a name, or None where one was removed

    def names(self):
        out = []
        for n in self.slots[2:]:
            if n is not None and n not in out:
                out.append(n)
        return out

    def add(self, name, path):
        need = slots_for(name)
        at = 2
        while any(i < len(self.slots) and self.slots[i] is not None for i in range(at, at + need)):
            at += 1
        if self.device_made and at + need > DeviceCard.SLOTS - 1:
            raise CardBroken("%s: no room for %r in a folder the PicoCalc made (%d entries in it)"
                             % (path, name, len(self.names())))
        while len(self.slots) < at + need:
            self.slots.append(None)
        for i in range(at, at + need):
            self.slots[i] = name

    def drop(self, name):
        self.slots = [None if n == name else n for n in self.slots]


class DeviceCard:
    SLOTS = 16

    def __init__(self):
        self.dirs = {"": _Dir(False)}
        self.files = {}

    # ---- helpers ---------------------------------------------------------
    @staticmethod
    def _norm(path):
        return "/" + "/".join(p for p in path.split("/") if p) if path.strip("/") else ""

    @staticmethod
    def _split(path):
        cut = path.rfind("/")
        return path[:cut], path[cut + 1:]

    def premake(self, path):
        """Make a folder (and those above it) the way a computer does."""
        cur = ""
        for part in self._norm(path).strip("/").split("/"):
            parent, cur = cur, cur + "/" + part
            if cur not in self.dirs:
                self.dirs[parent].add(part, parent)
                self.dirs[cur] = _Dir(False)

    def tree(self):
        """Every file on the card: {path: text}."""
        return dict(self.files)

    # ---- the calls SongPad makes (same names as Picoware's Storage) -------
    def exists(self, path):
        path = self._norm(path)
        return path in self.dirs or path in self.files

    def is_directory(self, path):
        return self._norm(path) in self.dirs

    def mkdir(self, path):
        path = self._norm(path)
        parent, name = self._split(path)
        if path in self.dirs or path in self.files or parent not in self.dirs:
            return False
        self.dirs[parent].add(name, parent)
        self.dirs[path] = _Dir(True)
        return True

    def read(self, path):
        path = self._norm(path)
        if path not in self.files:
            raise FileNotFoundError(path)
        return self.files[path]

    def write(self, path, data, mode="w"):
        path = self._norm(path)
        parent, name = self._split(path)
        if parent not in self.dirs:
            raise FileNotFoundError(parent)
        if path in self.files and mode == "a":
            self.files[path] += data
            return True
        if path in self.files:  # the driver removes the old file, then makes a new one
            self.dirs[parent].drop(name)
        self.dirs[parent].add(name, parent)
        self.files[path] = data
        return True

    def listdir(self, path):
        path = self._norm(path)
        if path not in self.dirs:
            return []
        return ([".", ".."] if path else []) + self.dirs[path].names()

    def remove(self, path):
        if path.rstrip("/").split("/")[-1] in (".", ".."):
            raise CardBroken("remove(%r): on the PicoCalc this empties a whole folder" % path)
        path = self._norm(path)
        parent, name = self._split(path)
        if path in self.files:
            del self.files[path]
        elif path in self.dirs:  # the driver removes what is inside as well
            for n in self.dirs[path].names():
                self.remove(path + "/" + n)
            del self.dirs[path]
        else:
            return True
        self.dirs[parent].drop(name)
        return True

    rmdir = remove
