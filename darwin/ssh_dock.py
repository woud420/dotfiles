"""Display-only Kitty dock for the current SSH session."""

import os
import re

from kitty.fast_data_types import add_timer, remove_timer, truncate_point_for_length, wcswidth

sessions = {}
LABEL_OVERHEAD = 6  # Icon, brackets and spaces
OUTPUT = "\033]133;C"
BOUNDARIES = (OUTPUT, "\033]133;A")
# Dotfiles on the server can already display this prefix in the shell prompt.
HOST_PROMPT = re.compile(r"^(?:🏘️?|🌐|🔥|📦) +\[[^\]]+\] +\[[^@\]]+@")


def line_at(screen, index):
    y = index - screen.historybuf.count
    return screen.line(y) if y >= 0 else screen.historybuf.line(-y - 1)


def preceding_hashes(screen, index, lines):
    """Recognize the local command across rewraps without retaining its text."""
    hashes = []
    parts = []
    while index:
        index -= 1
        line = line_at(screen, index)
        if parts and not line.last_char_has_wrapped_flag():
            hashes.append(hash("".join(reversed(parts)).rstrip()))
            if len(hashes) == lines:
                return hashes
            parts = []
        parts.append(str(line))
    if parts:
        hashes.append(hash("".join(reversed(parts)).rstrip()))
    return hashes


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
                self.command = preceding_hashes(screen, i, 1)
                return i
            if self.command is not None and marker.startswith(BOUNDARIES) and (
                    i == 0 or preceding_hashes(screen, i, 1) == self.command):
                return i
        return None

    def anchor(self, screen, index):
        # A clear removes the OSC marker. Follow several preceding logical lines
        # across rewraps and evictions without retaining terminal contents.
        self.marked = False
        self.start = index
        self.command = preceding_hashes(screen, index, 4)
        self.grid = (screen.columns, screen.lines)

    def follow_anchor(self, screen, grid, end):
        resized = self.grid != grid
        # Skip blank rows below the cursor after a rewrap. A
        # partial match is valid only when older lines have been evicted.
        limit = min(self.start, end - 1)
        if resized:
            limit = screen.historybuf.count + screen.cursor.y
        for i in range(limit, 0, -1):
            if line_at(screen, i - 1).last_char_has_wrapped_flag():
                continue
            candidate = preceding_hashes(screen, i, len(self.command))
            if candidate == self.command[:len(candidate)]:
                self.start = i
                return
        if resized or self.start > screen.historybuf.count:
            # Rewrapping or a second clear can erase the anchor itself.
            self.anchor(screen, screen.historybuf.count)
        else:
            self.start = 0

    def recover_marker(self, screen, end, tip):
        history = screen.historybuf
        count = history.count
        live = self.start >= self.history_size
        # Before capacity, local history cannot have shifted. If a
        # clear and a burst arrive together, keep that earlier boundary.
        if live and count < history.ynum:
            self.anchor(screen, min(self.history_size, count))
            return

        unchanged = self.history_size == count and tip == self.history_tip
        oldest = count if live and unchanged else 0
        older = reversed(range(oldest, min(self.start, end)))
        self.start = self.find_start(screen, older)
        if self.start is None and not live:
            self.start = 0

    def first_row(self, screen):
        if not screen.is_main_linebuf() or self.start == 0:
            return 0
        history = screen.historybuf
        count = history.count
        grid = (screen.columns, screen.lines)
        end = count + screen.lines
        # At capacity, the row count alone cannot distinguish scrolling from
        # erasing the screen. A single blank or repeated line is ambiguous.
        tip = None
        if count and count == history.ynum:
            tip = tuple(hash(str(history.line(i))) for i in range(min(4, count)))
        if not self.marked:
            self.follow_anchor(screen, grid, end)
        elif self.grid != grid:
            # A resize can rewrap earlier lines in either direction.
            self.start = self.find_start(screen, reversed(range(end)))
        elif self.start >= end or not line_at(screen, self.start).as_ansi().startswith(BOUNDARIES):
            self.recover_marker(screen, end, tip)
        if self.start is None:
            # Clearing the live screen can erase the marker but leave local history.
            self.anchor(screen, count)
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
    def __init__(self, boss, window, host, resumed):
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
        if resumed:
            screen = window.screen
            self.session.anchor(screen, screen.historybuf.count + screen.cursor.y)
        else:
            self.session.first_row(window.screen)

    def refresh(self):
        screen, side = self.owner.screen, self.dock.screen
        rows = self.session.visible(screen, side.lines)
        state = (side.lines, side.columns, rows)
        if self.last != state:
            draw(self.dock, rows, self.host)
            self.last = state

    def restore_padding(self):
        for edge, width in self.padding.items():
            self.owner.patch_edge_width("padding", edge, width)


class WindowSessions:
    """Only the foreground SSH job may display a dock in this window."""

    def __init__(self, boss, window):
        self.boss = boss
        self.window = window
        self.jobs = {}
        self.active = None
        self.dock = None
        self.timer = add_timer(self.refresh, 0.05, True)

    def hide(self):
        if self.dock is not None:
            dock, self.dock = self.dock, None
            dock.restore_padding()
            self.boss.mark_window_for_close(dock.id)

    def stop(self):
        sessions.pop(self.window.id, None)
        remove_timer(self.timer)

    def prune_exited_jobs(self, foreground):
        # A suspended job still exists after the shell regains the TTY.
        for job in tuple(self.jobs):
            if job == foreground:
                continue
            try:
                os.getpgid(job)
            except ProcessLookupError:
                del self.jobs[job]

    def update(self, host=None):
        try:
            group = os.tcgetpgrp(self.window.child.child_fd)
        except OSError:
            self.hide()
            self.stop()
            return
        if host:
            self.jobs[group] = host
            self.show(group, resumed=False)
            return
        # Very short commands can exit before Kitty receives the set event.
        if host == "" and group == self.active:
            self.jobs.pop(group, None)
            self.hide()
        elif group != self.active:
            self.hide()
        self.prune_exited_jobs(group)
        if not self.jobs:
            self.stop()
            # A foreground interrupt can skip the shell's trailing clear.
            if "jm_ssh_dock" in self.window.user_vars:
                self.window.set_user_var("jm_ssh_dock", None)
        elif group in self.jobs:
            if self.dock is None:
                self.show(group, resumed=True)
            self.dock.refresh()

    def show(self, group, resumed):
        self.hide()
        self.active = group
        try:
            self.dock = SSHDock(self.boss, self.window, self.jobs[group], resumed)
        finally:
            # Let Kitty report a failed launch once, without retrying every tick.
            if self.dock is None:
                self.stop()

    def refresh(self, timer):
        self.update()


def on_set_user_var(boss, window, data):
    if data["key"] != "jm_ssh_dock":
        return
    host = data["value"]
    if host and (not host.isprintable() or len(host) > 255):
        return
    if window.id not in sessions:
        if not host:
            return
        sessions[window.id] = WindowSessions(boss, window)
    sessions[window.id].update(host or "")


def on_close(boss, window, data):
    for owner, session in tuple(sessions.items()):
        if window.id == owner or (session.dock and window.id == session.dock.id):
            session.stop()
            if window.id != owner:
                session.dock.restore_padding()
            break
