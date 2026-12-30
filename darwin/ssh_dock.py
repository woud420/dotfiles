"""Display-only Kitty dock for the current SSH session."""

import re

from kitty.fast_data_types import add_timer, remove_timer, truncate_point_for_length, wcswidth

docks = {}
LABEL_OVERHEAD = 6  # Icon, brackets and spaces
OUTPUT = "\033]133;C"
BOUNDARIES = (OUTPUT, "\033]133;A")
# Dotfiles on the server can already display this prefix in the shell prompt.
HOST_PROMPT = re.compile(r"^(?:🏘️?|🌐|🔥|📦) +\[[^\]]+\] +\[[^@\]]+@")


def line_at(screen, index):
    y = index - screen.historybuf.count
    return screen.line(y) if y >= 0 else screen.historybuf.line(-y - 1)


def previous_line_hash(screen, index):
    """Recognize the local command across rewraps without retaining its text."""
    parts = []
    while index:
        index -= 1
        line = line_at(screen, index)
        if parts and not line.last_char_has_wrapped_flag():
            break
        parts.append(str(line))
    return hash("".join(reversed(parts)).rstrip())


class SessionRows:
    """Track the first SSH row from the oldest history row, without saving text."""

    def __init__(self):
        self.start = None
        self.grid = None
        self.history_size = 0
        self.history_tip = None
        self.marked = True
        self.command = None

    def find_start(self, screen, indices):
        # Remote shell integration can replace our C marker with A and add
        # many more A/C markers. Only follow the one after the local command.
        for i in indices:
            marker = line_at(screen, i).as_ansi()
            if self.command is None and marker.startswith(OUTPUT):
                self.command = previous_line_hash(screen, i)
                return i
            if self.command is not None and marker.startswith(BOUNDARIES) and (
                    i == 0 or previous_line_hash(screen, i) == self.command):
                return i
        return None

    def first_row(self, screen):
        if not screen.is_main_linebuf() or self.start == 0:
            return 0
        history = screen.historybuf
        count = history.count
        grid = (screen.columns, screen.lines)
        end = count + screen.lines
        # At capacity, the row count alone cannot distinguish scrolling from
        # erasing the screen. Keep only a fingerprint of the newest history line.
        tip = hash(str(history.line(0))) if count and count == history.ynum else None
        if not self.marked:
            self.start = min(self.start, count)
        elif self.grid != grid:
            # A resize can rewrap earlier lines in either direction.
            self.start = self.find_start(screen, reversed(range(end)))
        elif self.start >= end or not line_at(screen, self.start).as_ansi().startswith(BOUNDARIES):
            # Eviction moves the mark towards the oldest row, usually by one.
            # If the history hasn't moved, don't pick up an older session's mark.
            live = self.start >= self.history_size
            unchanged = self.history_size == count and tip == self.history_tip
            oldest = count if live and unchanged else 0
            older = reversed(range(oldest, min(self.start, end)))
            self.start = self.find_start(screen, older)
            if self.start is None and not live:
                self.start = 0
        if self.start is None:
            # Clearing the live screen can erase the marker but leave local history.
            self.start = count
            self.marked = False
        self.history_size, self.history_tip, self.grid = count, tip, grid
        return max(0, self.start - count + screen.scrolled_by)

    def visible(self, screen, height):
        rows = range(self.first_row(screen), min(screen.lines, height))
        return tuple(y for y in rows
                     if (line := str(screen.visual_line(y)).strip()) and not HOST_PROMPT.match(line))


def fit_host(host, columns):
    available = columns - LABEL_OVERHEAD
    if available < 1:
        return ""
    if wcswidth(host) <= available:
        return host
    return host[:truncate_point_for_length(host, available - 1)] + "…"


def draw(dock, rows, host):
    screen = dock.screen
    label = fit_host(host, screen.columns)
    screen.cursor_visible = False
    screen.erase_in_display(2)
    for row in rows:
        screen.cursor_position(row + 1, 1)
        if not label:
            screen.draw("🏘️" if screen.columns >= 2 else "│")
            continue
        screen.draw("🏘️ ")
        screen.select_graphic_rendition(38, 2, 203, 166, 247)
        screen.draw("[")
        screen.select_graphic_rendition(1, 31)
        screen.draw(label)
        screen.select_graphic_rendition(0, 38, 2, 203, 166, 247)
        screen.draw("]")
        screen.select_graphic_rendition(0)
    dock.refresh()


class SSHDock:
    def __init__(self, boss, window, host):
        self.host = host
        width = min(wcswidth(host) + LABEL_OVERHEAD, max(LABEL_OVERHEAD + 1, window.screen.columns // 3))
        self.owner = window
        self.padding = {"top": window.padding.top, "bottom": window.padding.bottom}
        self.session = SessionRows()
        self.last = None
        # The watcher draws into the dock's own grid. No SSH data goes to its child.
        self.id = int(boss.call_remote_control(window, (
            "launch", "--self", f"--next-to=id:{window.id}", "--type=window-dock",
            "--dock-edge=left", f"--dock-size={width}", "--dock-skip-focus", "--keep-focus",
            "/bin/cat",
        )))
        self.dock = boss.window_id_map[self.id]
        # Match the dock's half-point border without changing other panes.
        for edge in self.padding:
            window.patch_edge_width("padding", edge, 0.5)
        window.tabref().relayout()
        self.session.first_row(window.screen)
        self.timer = add_timer(self.refresh, 0.05, True)

    def refresh(self, timer):
        screen, side = self.owner.screen, self.dock.screen
        rows = self.session.visible(screen, side.lines)
        state = (side.lines, side.columns, rows)
        if self.last != state:
            draw(self.dock, rows, self.host)
            self.last = state

    def stop(self, *, owner_closed=False):
        remove_timer(self.timer)
        if owner_closed:
            return
        for edge, width in self.padding.items():
            self.owner.patch_edge_width("padding", edge, width)


def on_set_user_var(boss, window, data):
    if data["key"] != "jm_ssh_dock":
        return
    host = data["value"]
    if not host:
        if (dock := docks.pop(window.id, None)) is not None:
            dock.stop()
            boss.mark_window_for_close(dock.id)
    elif window.id not in docks and host.isprintable() and 0 < len(host) <= 255:
        docks[window.id] = SSHDock(boss, window, host)


def on_close(boss, window, data):
    for owner, dock in tuple(docks.items()):
        if window.id in (owner, dock.id):
            del docks[owner]
            dock.stop(owner_closed=window.id == owner)
            break
