import collections
import json
import os
import re
import select
import signal
import sys
import termios
import textwrap
import time
import tty

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07")
PERCENT = re.compile(r"(\d{1,3}(?:\.\d+)?)%")
STAMP = re.compile(r"^(\d\d:\d\d:\d\d)  ")
KEYS = {
    "\x1b[A": "up", "\x1bOA": "up", "\x1b[B": "down", "\x1bOB": "down",
    "\x1b[C": "right", "\x1bOC": "right", "\x1b[D": "left", "\x1bOD": "left",
    "\x1b[H": "home", "\x1bOH": "home", "\x1b[1~": "home", "\x1b[7~": "home",
    "\x1b[F": "end", "\x1bOF": "end", "\x1b[4~": "end", "\x1b[8~": "end",
    "\x1b[5~": "pgup", "\x1b[6~": "pgdn", "\x1b[3~": "delete", "\x1b[Z": "backtab",
    "\r": "enter", "\n": "enter", "\x7f": "backspace", "\x08": "backspace",
    "\t": "tab", " ": "space", "\x1b": "esc",
}
SPINNER = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"


def unescape(text):
    return text.replace("\\n", "\n")


def colours():
    deep = os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit")
    if deep:
        return {
            "accent": "\x1b[38;2;239;214;20m", "mark": "\x1b[48;2;203;170;15m\x1b[38;2;16;8;8m",
            "text": "\x1b[38;2;232;232;232m", "dim": "\x1b[38;2;165;178;181m",
            "bad": "\x1b[38;2;240;96;80m", "good": "\x1b[38;2;120;200;120m",
        }
    return {
        "accent": "\x1b[38;5;220m", "mark": "\x1b[48;5;178m\x1b[38;5;232m",
        "text": "\x1b[38;5;253m", "dim": "\x1b[38;5;246m",
        "bad": "\x1b[38;5;203m", "good": "\x1b[38;5;114m",
    }


C = colours()
BOLD = "\x1b[1m"
RESET = "\x1b[0m"


def fit(text, width):
    text = text.expandtabs(4)
    if width <= 0:
        return ""
    if len(text) <= width:
        return text
    return text[: max(0, width - 1)] + "…"


def wrap(text, width):
    lines = []
    for paragraph in unescape(text).split("\n"):
        label = re.match(r"\S+\s{2,}", paragraph)
        indent = " " * len(label.group(0)) if label and len(label.group(0)) < width // 2 else ""
        lines.extend(textwrap.wrap(paragraph, max(10, width), subsequent_indent=indent) or [""])
    return lines


class Screen:
    def __init__(self):
        self.fd = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY)
        self.saved = termios.tcgetattr(self.fd)
        self.pending = ""
        self.last = None

    def __enter__(self):
        tty.setcbreak(self.fd)
        self.held = os.environ.get("UI_HELD") == "1"
        self.write("\x1b[?25l" if self.held else "\x1b[?1049h\x1b[?25l\x1b[H\x1b[2J")
        return self

    def __exit__(self, *_):
        if not self.held:
            self.write("\x1b[?25h\x1b[?1049l")
        termios.tcsetattr(self.fd, termios.TCSADRAIN, self.saved)
        os.close(self.fd)

    def write(self, text):
        data = text.encode("utf-8", "replace")
        while data:
            data = data[os.write(self.fd, data):]

    def size(self):
        try:
            columns, rows = os.get_terminal_size(self.fd)
        except OSError:
            columns, rows = 80, 24
        return max(20, rows), max(40, columns)

    def key(self, timeout=None):
        if not self.pending:
            ready, _, _ = select.select([self.fd], [], [], timeout)
            if not ready:
                return None
            self.pending = os.read(self.fd, 256).decode("utf-8", "replace")
            if self.pending == "\x1b":
                more, _, _ = select.select([self.fd], [], [], 0.03)
                if more:
                    self.pending += os.read(self.fd, 256).decode("utf-8", "replace")
        for length in (4, 3, 2):
            head = self.pending[:length]
            if head in KEYS:
                self.pending = self.pending[length:]
                return KEYS[head]
        if self.pending.startswith("\x1b[") or self.pending.startswith("\x1bO"):
            match = re.match(r"\x1b[\[O][0-9;]*[A-Za-z~]", self.pending)
            end = match.end() if match else len(self.pending)
            self.pending = self.pending[end:]
            return "unknown"
        head, self.pending = self.pending[0], self.pending[1:]
        return KEYS.get(head, head)

    def draw(self, lines, cursor=None):
        rows, columns = self.size()
        out = ["\x1b[H"]
        for index in range(rows):
            line = lines[index] if index < len(lines) else ""
            out.append(line + RESET + "\x1b[K")
            if index < rows - 1:
                out.append("\r\n")
        if cursor:
            out.append(f"\x1b[{cursor[0] + 1};{cursor[1] + 1}H\x1b[?25h")
        else:
            out.append("\x1b[?25l")
        text = "".join(out)
        if text != self.last:
            self.last = text
            self.write(text)


def frame(screen, title, text, hints):
    rows, columns = screen.size()
    top = [
        f" {C['accent']}{BOLD}{fit(title, columns - 12)}{RESET}",
        f" {C['dim']}{'─' * (columns - 2)}{RESET}",
    ]
    for line in wrap(text, columns - 4) if text else []:
        top.append(f"  {C['text']}{fit(line, columns - 4)}")
    if text:
        top.append("")
    bottom = f" {C['dim']}{fit(hints, columns - 2)}{RESET}"
    return top, bottom, rows - len(top) - 2, columns


def scroll(index, offset, height, count):
    if index < offset:
        offset = index
    if index >= offset + height:
        offset = index - height + 1
    return max(0, min(offset, max(0, count - height)))


def move(key, index, count, page):
    if key in ("up", "k"):
        return (index - 1) % count
    if key in ("down", "j", "tab"):
        return (index + 1) % count
    if key == "backtab":
        return (index - 1) % count
    if key == "home":
        return 0
    if key == "end":
        return count - 1
    if key == "pgup":
        return max(0, index - page)
    if key == "pgdn":
        return min(count - 1, index + page)
    return index


def pairs(args, width):
    return [args[i:i + width] for i in range(0, len(args) - width + 1, width)]


def label_width(items):
    tags = [tag for tag, desc, *_ in items if tag != desc]
    return min(32, max((len(tag) for tag in tags), default=0))


def item_text(tag, desc, width):
    if tag == desc or not width:
        return desc
    return f"{tag:<{width}}  {desc}"


def remembered(title, items):
    path = os.environ.get("UI_STATE", "")
    key = title + "\x1f" + "\x1f".join(tag for tag, _ in items)
    try:
        with open(path, encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        state = {}
    tags = [tag for tag, _ in items]
    start = tags.index(state[key]) if state.get(key) in tags else 0
    query = state.get(key + "\x1equery", "")

    def keep(tag, filtered=""):
        if not path:
            return
        state[key] = tag
        state[key + "\x1equery"] = filtered
        try:
            with open(path + ".new", "w", encoding="utf-8") as handle:
                json.dump(state, handle)
            os.replace(path + ".new", path)
        except OSError:
            pass

    return start, query, keep


def run_menu(screen, title, text, items):
    index, query, keep = remembered(title, items)
    offset, width = 0, label_width(items)
    return menu_loop(screen, title, text, items, index, offset, width, keep, query)


def menu_loop(screen, title, text, items, index, offset, width, keep, query=""):
    typing = False
    chosen = items[index][0] if items else None
    while True:
        lowered = query.lower()
        shown = [item for item in items if lowered in (item[0] + " " + item[1]).lower()] if query else items
        tags = [tag for tag, _ in shown]
        index = tags.index(chosen) if chosen in tags else min(index, max(0, len(shown) - 1))
        if typing:
            hint = f"Filter: {query}█   Enter keep   Esc clear"
        elif query:
            hint = f"Filter: {query}   ↑↓ move   Enter choose   / change   Esc clear"
        else:
            hint = "↑↓ move   Enter choose   / filter   Esc back" if len(items) > 12 else "↑↓ move   Enter choose   Esc back"
        if len(items) > 12:
            hint += f"   {index + 1 if shown else 0} of {len(shown)}"
        top, bottom, height, columns = frame(screen, title, text, hint)
        offset = scroll(index, offset, height, len(shown))
        lines = list(top)
        if not shown:
            lines.append(f"   {C['dim']}Nothing matches {query}")
        for row in range(offset, min(len(shown), offset + height)):
            tag, desc = shown[row]
            body = fit(item_text(tag, desc, width), columns - 6)
            if row == index:
                lines.append(f"  {C['mark']} {body:<{columns - 6}} {RESET}")
            else:
                lines.append(f"   {C['text']}{body}")
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines)
        key = screen.key(0.5)
        if not key:
            continue
        if typing:
            if key == "enter":
                typing = False
            elif key == "esc":
                query, typing = "", False
            elif key == "backspace":
                query = query[:-1]
            elif key in ("up", "down", "pgup", "pgdn", "home", "end"):
                typing = False
                index = move(key, index, max(1, len(shown)), height)
            elif key == "space" or (len(key) == 1 and key.isprintable()):
                query += " " if key == "space" else key
            chosen = shown[index][0] if shown and index < len(shown) and not typing else chosen
            continue
        if key == "/":
            typing = True
            continue
        if key == "esc" and query:
            query = ""
            continue
        if not shown:
            if key in ("esc", "q", "left", "h", "backspace"):
                return None
            continue
        if key in ("enter", "right", "l"):
            keep(shown[index][0], query)
            return shown[index][0]
        if key in ("esc", "q", "left", "h", "backspace"):
            keep(shown[index][0])
            return None
        if key.isdigit() and key != "0" and int(key) <= len(shown) and len(items) <= 12:
            index = int(key) - 1
        else:
            index = move(key, index, len(shown), height)
        chosen = shown[index][0]


def run_checklist(screen, title, text, items):
    marks = [state == "on" for _, _, state in items]
    index, offset, width = 0, 0, label_width(items)
    while True:
        top, bottom, height, columns = frame(screen, title, text, "↑↓ move   Space tick   a all   Enter accept   Esc back")
        offset = scroll(index, offset, height, len(items))
        lines = list(top)
        for row in range(offset, min(len(items), offset + height)):
            tag, desc, _ = items[row]
            box = f"{C['accent']}✔{RESET}" if marks[row] else " "
            body = fit(item_text(tag, desc, width), columns - 10)
            if row == index:
                lines.append(f"  [{box}] {C['mark']} {body:<{columns - 10}} {RESET}")
            else:
                lines.append(f"  [{box}]  {C['text']}{body}")
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines)
        key = screen.key(0.5)
        if key == "space":
            marks[index] = not marks[index]
        elif key == "a":
            state = not all(marks)
            marks = [state] * len(marks)
        elif key == "enter":
            return [items[i][0] for i, on in enumerate(marks) if on]
        elif key in ("esc", "q"):
            return None
        elif key:
            index = move(key, index, len(items), height)


def edit_key(key, value, cursor):
    if key == "left":
        return value, max(0, cursor - 1)
    if key == "right":
        return value, min(len(value), cursor + 1)
    if key == "home":
        return value, 0
    if key == "end":
        return value, len(value)
    if key == "backspace" and cursor:
        return value[: cursor - 1] + value[cursor:], cursor - 1
    if key == "delete":
        return value[:cursor] + value[cursor + 1:], cursor
    if key == "space":
        key = " "
    if key and len(key) == 1 and key.isprintable():
        return value[:cursor] + key + value[cursor:], cursor + 1
    if key == "\x15":
        return "", 0
    return value, cursor


def field(value, cursor, width):
    start = max(0, cursor - width + 1)
    return value[start:start + width], cursor - start


def run_input(screen, title, text, value):
    cursor = len(value)
    while True:
        top, bottom, _, columns = frame(screen, title, text, "Enter accept   Esc cancel   Ctrl+U clear")
        shown, at = field(value, cursor, columns - 8)
        lines = top + [f"  {C['accent']}›{RESET} {C['text']}{shown}"]
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines, (len(top), 4 + at))
        key = screen.key(0.5)
        if key == "enter":
            return value
        if key == "esc":
            return None
        if key:
            value, cursor = edit_key(key, value, cursor)


def buttons(labels, chosen):
    out = []
    for index, label in enumerate(labels):
        if index == chosen:
            out.append(f"{C['mark']} {label} {RESET}")
        else:
            out.append(f"{C['text']} {label} {RESET}")
    return "  " + "   ".join(out)


def run_confirm(screen, title, text):
    chosen = 1
    while True:
        top, bottom, _, _ = frame(screen, title, text, "←→ choose   y yes   n no   Enter accept   Esc no")
        lines = top + [buttons(["Yes", "No"], chosen)]
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines)
        key = screen.key(0.5)
        if key in ("left", "right", "tab", "backtab", "h", "l"):
            chosen = 1 - chosen
        elif key in ("y", "Y"):
            return True
        elif key in ("n", "N", "esc", "q"):
            return False
        elif key == "enter":
            return chosen == 0


def run_message(screen, title, text):
    while True:
        top, bottom, _, _ = frame(screen, title, text, "Enter continue")
        lines = top + [buttons(["OK"], 0)]
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines)
        if screen.key(0.5) in ("enter", "esc", "q", "space"):
            return


def style_log(line, width):
    plain = ANSI.sub("", line).expandtabs(4)
    stamp = STAMP.match(plain)
    head = ""
    if stamp:
        head = f"{C['dim']}{stamp.group(1)}{RESET}  "
        plain = plain[stamp.end():]
        width -= 10
    colour = C["text"]
    lower = plain.lower()
    if plain.startswith(">>>"):
        colour = C["accent"]
    elif "error" in lower or "failed" in lower or "fatal" in lower:
        colour = C["bad"]
    elif lower.startswith(("built ", "verified ", "complete")):
        colour = C["good"]
    return f"{head}{colour}{fit(plain, width)}"


def read_lines(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        return [line.rstrip("\n").replace("\r", "") for line in handle]


def run_view(screen, title, path, start="end"):
    lines = read_lines(path)
    offset = 0 if start == "top" else None
    while True:
        rows, columns = screen.size()
        height = rows - 3
        if offset is None:
            offset = max(0, len(lines) - height)
        offset = max(0, min(offset, max(0, len(lines) - height)))
        out = [f" {C['accent']}{BOLD}{fit(title, columns - 2)}{RESET}", f" {C['dim']}{'─' * (columns - 2)}{RESET}"]
        out += [" " + style_log(line, columns - 2) for line in lines[offset:offset + height]]
        place = f"lines {offset + 1}-{min(len(lines), offset + height)} of {len(lines)}"
        out += [""] * (rows - len(out) - 1)
        out.append(f" {C['dim']}{fit('↑↓ PgUp PgDn Home End scroll   q close   ' + place, columns - 2)}{RESET}")
        screen.draw(out)
        key = screen.key(0.5)
        if key in ("q", "esc", "enter"):
            return
        step = {"up": -1, "k": -1, "down": 1, "j": 1, "pgup": -height, "pgdn": height, "space": height}
        if key in step:
            offset += step[key]
        elif key == "home":
            offset = 0
        elif key == "end":
            offset = len(lines)


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    try:
        with open(f"/proc/{pid}/stat", encoding="ascii") as handle:
            return handle.read().rsplit(")", 1)[1].split()[0] != "Z"
    except (OSError, IndexError):
        return True


class Tail:
    def __init__(self, path):
        self.path = path
        self.position = 0
        self.partial = ""
        self.lines = collections.deque(maxlen=5000)
        self.percent = None

    def poll(self):
        try:
            with open(self.path, encoding="utf-8", errors="replace") as handle:
                handle.seek(self.position)
                data = handle.read()
                self.position = handle.tell()
        except OSError:
            return False
        if not data:
            return False
        data = self.partial + data
        parts = data.split("\n")
        self.partial = parts.pop()
        for part in parts:
            segment = part.split("\r")[-1] if "\r" in part else part
            self.lines.append(segment)
            found = PERCENT.findall(ANSI.sub("", segment))
            if found:
                value = float(found[-1])
                if 0 <= value <= 100:
                    self.percent = value
        return True


def elapsed(start):
    seconds = int(time.time() - start)
    return f"{seconds // 3600}:{seconds // 60 % 60:02d}:{seconds % 60:02d}" if seconds >= 3600 else f"{seconds // 60}:{seconds % 60:02d}"


def run_follow(screen, title, path, pid):
    tail, start, back, cancelling = Tail(path), time.time(), 0, [False]
    signal.signal(signal.SIGINT, lambda *_: cancelling.__setitem__(0, True))
    spin = 0
    while True:
        tail.poll()
        running = alive(pid)
        rows, columns = screen.size()
        spin = (spin + 1) % len(SPINNER)
        if cancelling[0]:
            state = f"{C['bad']}Cancelling, waiting for cleanup"
        elif running:
            state = f"{C['accent']}{SPINNER[spin]} Running"
        else:
            state = f"{C['good']}Finished"
        head = f" {C['accent']}{BOLD}{fit(title, columns - 30)}{RESET}"
        clock = f"{state}{RESET}  {C['dim']}{elapsed(start)}{RESET}"
        out = [head, f" {clock}"]
        if tail.percent is not None and running:
            bar = columns - 12
            filled = int(bar * tail.percent / 100)
            out.append(f" {C['accent']}{'█' * filled}{C['dim']}{'░' * (bar - filled)}{RESET} {tail.percent:5.1f}%")
        else:
            out.append(f" {C['dim']}{'─' * (columns - 2)}{RESET}")
        height = rows - len(out) - 1
        lines = list(tail.lines)
        back = max(0, min(back, max(0, len(lines) - height)))
        end = len(lines) - back
        view = lines[max(0, end - height):end]
        out += [" " + style_log(line, columns - 2) for line in view]
        out += [""] * (rows - len(out) - 1)
        where = "following" if back == 0 else f"{back} lines back, End follows"
        out.append(f" {C['dim']}{fit(f'Ctrl+C cancel   ↑↓ PgUp PgDn scroll   {where}   Log: {path}', columns - 2)}{RESET}")
        screen.draw(out)
        if not running and not tail.poll():
            return
        key = screen.key(0.1)
        step = {"up": 1, "k": 1, "down": -1, "j": -1, "pgup": height, "pgdn": -height}
        if key in step:
            back += step[key]
        elif key == "home":
            back = len(lines)
        elif key == "end":
            back = 0


def form_fields(args):
    fields = []
    for key, label, value, kind in pairs(args, 4):
        choices = []
        if kind and kind != "#":
            for option in kind.split("|"):
                stored, _, shown = option.partition(":")
                choices.append((stored, shown or stored))
        fields.append({"key": key, "label": label, "value": value, "kind": kind, "choices": choices})
    return fields


def shown_value(entry):
    for stored, shown in entry["choices"]:
        if stored == entry["value"]:
            return f"‹ {shown} ›"
    if entry["choices"]:
        return f"‹ {entry['value']} ›"
    return entry["value"] or "(empty)"


def cycle(entry, step):
    stored = [option for option, _ in entry["choices"]]
    index = stored.index(entry["value"]) if entry["value"] in stored else -1
    entry["value"] = stored[(index + step) % len(stored)]


def run_form(screen, title, text, fields):
    rows_total = len(fields) + 2
    index, editing, cursor, problem, original = 0, False, 0, "", ""
    width = min(28, max(len(entry["label"]) for entry in fields))
    while True:
        hint = "Enter accept   Esc undo" if editing else "↑↓ move   Enter edit   ←→ change   s save   Esc cancel"
        top, bottom, height, columns = frame(screen, title, text, hint)
        lines = list(top)
        cursor_at = None
        for row in range(rows_total):
            selected = row == index
            if row < len(fields):
                entry = fields[row]
                label = f"{entry['label']:<{width}}"
                room = columns - width - 8
                if selected and editing:
                    shown, at = field(entry["value"], cursor, room)
                    lines.append(f"  {C['accent']}{label}{RESET}  {C['text']}{shown}")
                    cursor_at = (len(lines) - 1, width + 4 + at)
                elif selected:
                    lines.append(f"  {C['mark']} {label} {RESET} {C['text']}{fit(shown_value(entry), room)}")
                else:
                    lines.append(f"   {C['dim']}{label}{RESET}  {C['text']}{fit(shown_value(entry), room)}")
            else:
                if row == len(fields):
                    lines.append("")
                    word = "Save"
                else:
                    word = "Cancel"
                lines.append(f"  {C['mark'] if selected else C['text']} {word} {RESET}")
        if problem:
            lines += ["", f"  {C['bad']}{fit(problem, columns - 4)}"]
        lines += [""] * (screen.size()[0] - len(lines) - 1) + [bottom]
        screen.draw(lines, cursor_at)
        key = screen.key(0.5)
        if not key:
            continue
        problem = ""
        if editing:
            entry = fields[index]
            if key == "esc":
                entry["value"], editing = original, False
            elif key == "enter":
                if entry["kind"] == "#" and not entry["value"].isdigit():
                    problem = f"{entry['label']} must be a whole number"
                    continue
                editing = False
            else:
                entry["value"], cursor = edit_key(key, entry["value"], cursor)
            continue
        if key == "esc" or (key == "enter" and index == len(fields) + 1):
            return None
        if key == "s" or (key == "enter" and index == len(fields)):
            bad = [entry["label"] for entry in fields if entry["kind"] == "#" and not entry["value"].isdigit()]
            if bad:
                problem = f"{bad[0]} must be a whole number"
                continue
            return fields
        if index < len(fields):
            entry = fields[index]
            if entry["choices"] and key in ("enter", "right", "space", "l"):
                cycle(entry, 1)
                continue
            if entry["choices"] and key in ("left", "h"):
                cycle(entry, -1)
                continue
            if key == "enter":
                editing, cursor, original = True, len(entry["value"]), entry["value"]
                continue
        index = move(key, index, rows_total, height)


def ask(prompt):
    sys.stderr.write(prompt)
    sys.stderr.flush()
    line = sys.stdin.readline()
    if not line:
        raise EOFError
    return line.rstrip("\n")


def plain_heading(title, text):
    sys.stderr.write(f"\n{title}\n")
    if text:
        sys.stderr.write(unescape(text) + "\n")


def plain_pick(items, many):
    width = label_width(items)
    for number, item in enumerate(items, 1):
        sys.stderr.write(f"  {number:2d}) {item_text(item[0], item[1], width)}\n")
    answer = ask("Choose numbers separated by spaces [all]: " if many else f"Choose 1-{len(items)}: ")
    if many and not answer.strip():
        return [item[0] for item in items]
    picks = []
    for word in answer.split():
        if not word.isdigit() or not 1 <= int(word) <= len(items):
            return None
        picks.append(items[int(word) - 1][0])
    if not many and len(picks) != 1:
        return None
    return picks


def plain_follow(path, pid):
    tail = Tail(path)
    while True:
        moved = tail.poll()
        while tail.lines:
            sys.stderr.write(ANSI.sub("", tail.lines.popleft()) + "\n")
        sys.stderr.flush()
        if not moved and not alive(pid):
            if not tail.poll():
                return
        time.sleep(0.2)


def plain(command, args):
    if command == "menu":
        plain_heading(args[0], args[1])
        pick = plain_pick(pairs(args[2:], 2), False)
        return (0, pick[0]) if pick else (1, None)
    if command == "checklist":
        plain_heading(args[0], args[1])
        picks = plain_pick(pairs(args[2:], 3), True)
        return (0, "\n".join(picks)) if picks is not None else (1, None)
    if command == "input":
        plain_heading(args[0], "")
        answer = ask(f"{unescape(args[1])} [{args[2]}]: ")
        return 0, answer or args[2]
    if command == "confirm":
        plain_heading(args[0], "")
        return (0 if ask(f"{unescape(args[1])} [y/N]: ").strip().lower() in ("y", "yes") else 1), None
    if command == "message":
        plain_heading(args[0], args[1])
        return 0, None
    if command == "view":
        sys.stderr.write(f"\n{args[0]}\n")
        for line in read_lines(args[1]):
            sys.stderr.write(ANSI.sub("", line) + "\n")
        return 0, None
    if command == "follow":
        plain_follow(args[1], int(args[2]))
        return 0, None
    if command == "form":
        plain_heading(args[0], args[1])
        out = []
        for entry in form_fields(args[2:]):
            hint = "/".join(stored for stored, _ in entry["choices"])
            answer = ask(f"{entry['label']}{' (' + hint + ')' if hint else ''} [{entry['value']}]: ") or entry["value"]
            if entry["kind"] == "#" and not answer.isdigit():
                return 1, None
            if entry["choices"] and answer not in [stored for stored, _ in entry["choices"]]:
                return 1, None
            out.append(f"{entry['key']}={answer}")
        return 0, "\n".join(out)
    raise SystemExit(f"Unknown tui command {command}")


def stamp():
    blank, progress = False, False
    for raw in sys.stdin.buffer:
        text = raw.decode("utf-8", "replace").rstrip("\n")
        for line in text.split("\r"):
            line = ANSI.sub("", line)
            if not line.strip():
                if not blank and not progress:
                    sys.stdout.write("\n")
                blank, progress = True, False
                continue
            blank = False
            progress = bool(PERCENT.search(line))
            sys.stdout.write(time.strftime("%H:%M:%S") + "  " + line + "\n")
        sys.stdout.flush()


def interactive(command):
    if os.environ.get("ROUX_TUI", "auto") == "plain":
        return False
    if command == "follow":
        return sys.stderr.isatty()
    return sys.stdin.isatty() and sys.stderr.isatty()


def tui(command, args):
    with Screen() as screen:
        if command == "menu":
            pick = run_menu(screen, args[0], args[1], pairs(args[2:], 2))
            return (0, pick) if pick is not None else (1, None)
        if command == "checklist":
            picks = run_checklist(screen, args[0], args[1], pairs(args[2:], 3))
            return (0, "\n".join(picks)) if picks is not None else (1, None)
        if command == "input":
            value = run_input(screen, args[0], args[1], args[2])
            return (0, value) if value is not None else (1, None)
        if command == "confirm":
            return (0 if run_confirm(screen, args[0], args[1]) else 1), None
        if command == "message":
            run_message(screen, args[0], args[1])
            return 0, None
        if command == "view":
            run_view(screen, args[0], args[1], args[2] if len(args) > 2 else "end")
            return 0, None
        if command == "follow":
            run_follow(screen, args[0], args[1], int(args[2]))
            return 0, None
        if command == "form":
            fields = run_form(screen, args[0], args[1], form_fields(args[2:]))
            if fields is None:
                return 1, None
            return 0, "\n".join(f"{entry['key']}={entry['value']}" for entry in fields)
    raise SystemExit(f"Unknown tui command {command}")


USAGE = """Usage: tui.py COMMAND ARGUMENT...
  menu TITLE TEXT TAG DESC...                 prints the chosen TAG
  checklist TITLE TEXT TAG DESC on|off...     prints the ticked TAGs, one per line
  input TITLE TEXT DEFAULT                    prints the value
  confirm TITLE TEXT                          exits 0 for yes
  message TITLE TEXT
  view TITLE FILE [top]                       opens at the end, or the top
  follow TITLE LOG PID                        shows LOG until PID ends
  form TITLE TEXT KEY LABEL VALUE KIND...     prints KEY=VALUE lines; KIND is empty, # or a|b:Shown|c
  stamp                                       timestamps stdin for a log
Exits 1 when backed out of. ROUX_TUI=plain uses numbered prompts instead."""


def main():
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(USAGE)
        return 0
    command, args = sys.argv[1], sys.argv[2:]
    if command == "stamp":
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        stamp()
        return 0
    try:
        if interactive(command):
            try:
                code, result = tui(command, args)
            except OSError:
                code, result = plain(command, args)
        else:
            code, result = plain(command, args)
    except (EOFError, KeyboardInterrupt):
        return 130
    if result is not None:
        sys.stdout.write(result + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
