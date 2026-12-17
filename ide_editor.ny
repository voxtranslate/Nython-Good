# ide_editor.ny — EditorBuffer, SyntaxHighlighter, RichEditor, OutputConsole
# Imported by nython_ide.ny

import "lib/gui.ny"

# ═══════════════════════════════════════════════════════════════════════════════
# NythonIDE v3.0  -  Full-featured IDE with compiler pipeline inspection
# ═══════════════════════════════════════════════════════════════════════════════

# ─── EditorBuffer ─────────────────────────────────────────────────────────────
# Guesses a file's indentation from its content: [insert_spaces, size], or
# none when nothing is indented. Tabs versus spaces is a vote over indented
# lines; the size is the most common positive step between consecutive
# space-indented lines (after VS Code's guessIndentation, simplified), ties
# going to 4, then 2, then 8.
def detect_indentation(b):
    var tabs = 0
    var spaces = 0
    var hist = [0, 0, 0, 0, 0, 0, 0, 0, 0]
    var prev = 0
    var lim = b.line_count
    if lim > 4000:
        lim = 4000
    var r = 0
    while r < lim:
        var line = b.get_line(r)
        var j = 0
        var only_spaces = true
        var going = true
        while going and j < len(line):
            var ch = string_slice(line, j, j + 1)
            if ch == " ":
                j = j + 1
            elif ch == "\t":
                only_spaces = false
                j = j + 1
            else:
                going = false
        if j < len(line):
            if string_slice(line, 0, 1) == "\t":
                tabs = tabs + 1
            elif j > 0:
                spaces = spaces + 1
            if only_spaces:
                var d = j - prev
                if d > 0 and d <= 8:
                    hist[d] = hist[d] + 1
                prev = j
        r = r + 1
    if tabs == 0 and spaces == 0:
        return none
    var best = 0
    var bestn = 0
    var order = [4, 2, 8, 3, 6, 5, 7, 1]
    var k = 0
    while k < len(order):
        if hist[order[k]] > bestn:
            best = order[k]
            bestn = hist[order[k]]
        k = k + 1
    return [spaces >= tabs, best]


class EditorBuffer:
    def __init__(self, name, content):
        self.name = name
        self.lines = []
        self.line_count = 0
        self.cursor_row = 0
        self.cursor_col = 0
        self.modified = false
        self.language = "nython"
        # Operation-based undo/redo (see lib/gui_piecetable.ny's design note):
        # a typed character records four scalars, not a copy of the document.
        # Only the coarse, infrequent edits below (push_snapshot) cost
        # anything proportional to document size, and only once per call
        # rather than once per keystroke.
        self.undo_ops = []
        self.undo_n = 0
        self.redo_ops = []
        self.redo_n = 0
        self.max_undo_ops = 1000
        # ── undo stops ──────────────────────────────────────────────────────
        # With coalesce on (the IDE turns it on; direct API users keep the
        # original one-entry-per-operation behaviour vm_audit36 pins), a run of
        # typing is ONE undo step, the way every editor behaves: one Ctrl+Z
        # after typing a word removes the word, not its last letter. Entries
        # carry a group id; undo/redo pop every entry of the top group.
        self.coalesce = false
        self.group = 0
        self.hold = false          # multi-caret edits: everything joins one group
        self.join_next = false     # the next edit continues the current group
        self.last_kind = ""
        self.last_row = -1
        self.last_end = -1
        # ── dirty tracking ──────────────────────────────────────────────────
        # Every entry gets a unique id that survives undo/redo. The document is
        # clean when the id on top of the undo stack is the one saved, so
        # undoing back to the saved text clears the dirty dot again.
        self.op_seq = 0
        self.saved_id = 0
        # Line endings are preserved on save (a CRLF file used to come back
        # LF). A file that ends with a newline has an empty last line, as in
        # VS Code: Ctrl+End lands below the last line of text, and the final
        # newline survives a save because it is part of the lines themselves.
        self.eol = "\n"
        self.indent_unit = "    "   # what Enter adds after ':' (the IDE sets it per file)
        self._parse_content(content)
        # Line count as of the IDE's last look (ide_tools.ny moves bookmarks
        # and folds by the difference after each edit). Kept on the buffer so
        # a reloaded document starts from its own count.
        self.track_lines = self.line_count

    def _parse_content(self, text):
        # Single split instead of the previous character walk.
        #
        # The old loop did `self.lines = self.lines + [line]` (copying the whole
        # list every iteration) and `rem = rem[nl+1:]` (copying the rest of the
        # file every iteration). Both are O(n^2), and since the interpreter does
        # not reclaim the intermediates, the cost was paid in resident memory:
        # a 680-line file needed 99 MB and a 3,087-line file 1.5 GB, while a
        # 13,000-line file was killed by the OOM reaper before it opened.
        if text == none:
            text = ""
        if string_find(text, "\r\n") >= 0:
            self.eol = "\r\n"
            text = string_replace(text, "\r\n", "\n")
        self.lines = string_split(text, "\n")
        var n = len(self.lines)
        if n == 0:
            self.lines = [""]
            n = 1
        self.line_count = n

    def get_line(self, idx):
        if idx >= 0 and idx < self.line_count:
            return self.lines[idx]
        return ""

    def get_all_text(self):
        var out = ""
        var i = 0
        while i < self.line_count:
            if i > 0:
                out = out + "\n"
            out = out + self.lines[i]
            i = i + 1
        return out

    # Text as it goes to disk, with the file's own line ending.
    def text_for_save(self):
        return string_join(self.lines_view(), self.eol)

    def lines_view(self):
        if len(self.lines) == self.line_count:
            return self.lines
        var out = []
        var i = 0
        while i < self.line_count:
            out.append(self.lines[i])
            i = i + 1
        return out

    # ── dirty state ─────────────────────────────────────────────────────────
    def state_id(self):
        if self.undo_n == 0:
            return 0
        return self.undo_ops[self.undo_n - 1]["id"]

    def is_dirty(self):
        return self.state_id() != self.saved_id

    def mark_saved(self):
        self.saved_id = self.state_id()
        self.modified = false

    # Ends the current typing run: the next edit starts a new undo step.
    def begin_group(self):
        self.last_kind = ""

    # Several primitive edits recorded as one undo step:
    #     var was = b.open_group()  ...edits...  b.close_group(was)
    def open_group(self):
        var was = self.hold
        if not was:
            self.last_kind = ""
            self.group = self.group + 1
            self.hold = true
        return was

    def close_group(self, was):
        self.hold = was
        self.last_kind = ""

    def insert_at(self, row, col, text):
        self.cursor_row = row
        self.cursor_col = col
        self.insert_text(text)

    # Typing over a selection is one undo step in VS Code: the deletion of the
    # selection and the text typed in its place come back together.
    def continue_group(self):
        self.join_next = true

    # ── multi-line text operations ──────────────────────────────────────────
    # One undo entry each, holding only the text involved: a paste or a
    # selection delete no longer copies the whole document.
    def insert_text(self, text):
        if text == none or text == "":
            return
        text = string_replace(text, "\r\n", "\n")
        var row = self.cursor_row
        var col = self.cursor_col
        var end = self._raw_insert_text(row, col, text)
        self._record_op({"op": "instext", "row": row, "col": col, "text": text, "pad": 0})
        self.cursor_row = end[0]
        self.cursor_col = end[1]
        self.modified = true

    # Typed text: a single-line insert records as "insert" so a run of typing
    # coalesces into one undo step; anything multi-line is one "instext".
    def insert_text_typed(self, text):
        if text == none or text == "":
            return
        if string_find(text, "\n") >= 0:
            self.insert_text(text)
        else:
            self.insert_char(text)

    def delete_range(self, r1, c1, r2, c2):
        if r1 == r2 and c1 == c2:
            return ""
        var removed = self._raw_delete_text(r1, c1, r2, c2)
        self._record_op({"op": "deltext", "row": r1, "col": c1, "text": removed, "pad": 0})
        self.cursor_row = r1
        self.cursor_col = c1
        self.modified = true
        return removed

    def text_range(self, r1, c1, r2, c2):
        if r1 == r2:
            return string_slice(self.get_line(r1), c1, c2)
        var out = string_slice(self.get_line(r1), c1, len(self.get_line(r1)))
        var i = r1 + 1
        while i < r2:
            out = out + "\n" + self.get_line(i)
            i = i + 1
        return out + "\n" + string_slice(self.get_line(r2), 0, c2)

    # Delete key: the character after the caret, or join the next line.
    def delete_char_forward(self):
        var row = self.cursor_row
        var col = self.cursor_col
        var line = self.get_line(row)
        if col < len(line):
            var removed = line[col:col + 1]
            self._raw_delete(row, col, 1)
            self._record_op({"op": "fdelete", "row": row, "col": col, "text": removed, "pad": 0})
            self.modified = true
        elif row + 1 < self.line_count:
            self._raw_join(row, 0)
            self._record_op({"op": "join", "row": row, "col": col, "text": "", "pad": 0})
            self.modified = true

    # Newline with no auto-indent, for pasted text and programmatic edits.
    def insert_newline_raw(self):
        var row = self.cursor_row
        var col = self.cursor_col
        self._raw_split(row, col, "")
        self._record_op({"op": "newline", "row": row, "col": col, "text": "", "pad": 0})
        self.cursor_row = row + 1
        self.cursor_col = 0
        self.modified = true

    # ── word boundaries (Ctrl+Left/Right, double-click, F12) ────────────────
    def _is_word(self, ch):
        return (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_"

    def word_left(self, row, col):
        if col == 0:
            if row > 0:
                return [row - 1, len(self.get_line(row - 1))]
            return [0, 0]
        var line = self.get_line(row)
        var c = col
        while c > 0 and string_slice(line, c - 1, c) == " ":
            c = c - 1
        if c > 0 and self._is_word(string_slice(line, c - 1, c)):
            while c > 0 and self._is_word(string_slice(line, c - 1, c)):
                c = c - 1
        elif c > 0:
            c = c - 1
        return [row, c]

    def word_right(self, row, col):
        var line = self.get_line(row)
        var n = len(line)
        if col >= n:
            if row + 1 < self.line_count:
                return [row + 1, 0]
            return [row, n]
        var c = col
        while c < n and string_slice(line, c, c + 1) == " ":
            c = c + 1
        if c < n and self._is_word(string_slice(line, c, c + 1)):
            while c < n and self._is_word(string_slice(line, c, c + 1)):
                c = c + 1
        elif c < n:
            c = c + 1
        return [row, c]

    # [start, end) columns of the word touching col, or [col, col].
    def word_at(self, row, col):
        var line = self.get_line(row)
        var n = len(line)
        var a = col
        var b = col
        if a > n:
            a = n
            b = n
        while a > 0 and self._is_word(string_slice(line, a - 1, a)):
            a = a - 1
        while b < n and self._is_word(string_slice(line, b, b + 1)):
            b = b + 1
        return [a, b]

    # ── range indentation (Tab / Shift+Tab over a selection, Ctrl+] / Ctrl+[) ─
    def indent_lines(self, a, b, unit):
        var was = self.hold
        if not was:
            self.group = self.group + 1
            self.hold = true
        self._indent_lines_body(a, b, unit)
        self.hold = was

    def _indent_lines_body(self, a, b, unit):
        var r = a
        while r <= b:
            if string_strip(self.get_line(r)) != "":
                var save_r = self.cursor_row
                var save_c = self.cursor_col
                self.cursor_row = r
                self.cursor_col = 0
                self.insert_text(unit)
                self.cursor_row = save_r
                self.cursor_col = save_c
            r = r + 1

    def outdent_lines(self, a, b, unit):
        var was = self.hold
        if not was:
            self.group = self.group + 1
            self.hold = true
        self._outdent_lines_body(a, b, unit)
        self.hold = was

    def _outdent_lines_body(self, a, b, unit):
        var r = a
        while r <= b:
            var line = self.get_line(r)
            var k = 0
            if string_slice(line, 0, 1) == "\t":
                k = 1
            else:
                while k < len(unit) and k < len(line) and string_slice(line, k, k + 1) == " ":
                    k = k + 1
            if k > 0:
                self._raw_delete_text(r, 0, r, k)
                self._record_op({"op": "deltext", "row": r, "col": 0, "text": string_slice(line, 0, k), "pad": 0})
                self.modified = true
            r = r + 1

    # Rewrites every line's leading whitespace as tabs (plus spaces for any
    # remainder) or as spaces, preserving its visual width at `size`. One
    # undo step. Returns the number of lines changed.
    def convert_indentation(self, to_tabs, size):
        var was = self.hold
        if not was:
            self.group = self.group + 1
            self.hold = true
        var save_r = self.cursor_row
        var save_c = self.cursor_col
        var changed = 0
        var r = 0
        while r < self.line_count:
            var line = self.get_line(r)
            var j = 0
            var vis = 0
            var going = true
            while going and j < len(line):
                var ch = string_slice(line, j, j + 1)
                if ch == " ":
                    vis = vis + 1
                    j = j + 1
                elif ch == "\t":
                    vis = vis + size - (vis % size)
                    j = j + 1
                else:
                    going = false
            var want = ""
            if to_tabs:
                want = "\t" * int(vis / size) + " " * (vis % size)
            else:
                want = " " * vis
            if want != string_slice(line, 0, j) and j < len(line):
                self.delete_range(r, 0, r, j)
                self.cursor_row = r
                self.cursor_col = 0
                self.insert_text(want)
                if r == save_r:
                    save_c = save_c - j + len(want)
                    if save_c < 0:
                        save_c = 0
                changed = changed + 1
            r = r + 1
        self.cursor_row = save_r
        self.cursor_col = save_c
        self.hold = was
        return changed

    def insert_char(self, ch):
        var row = self.cursor_row
        var col = self.cursor_col
        self._raw_insert(row, col, ch)
        self._record_op({"op": "insert", "row": row, "col": col, "text": ch, "pad": 0})
        # Advance by the length of what was inserted, not by one. A text-input
        # event can carry several characters (paste, IME, a fast key sequence),
        # and advancing by one left the caret inside the text just typed, so the
        # next character landed in the middle of it.
        self.cursor_col = col + len(ch)
        self.modified = true

    def delete_char_back(self):
        var row = self.cursor_row
        var col = self.cursor_col
        if col > 0:
            var line = self.get_line(row)
            var removed = line[col - 1:col]
            self._raw_delete(row, col - 1, 1)
            self._record_op({"op": "delete", "row": row, "col": col - 1, "text": removed, "pad": 0})
            self.cursor_col = col - 1
            self.modified = true
        elif row > 0:
            var prev = self.get_line(row - 1)
            var split_col = len(prev)
            self._raw_join(row - 1, 0)
            self._record_op({"op": "join", "row": row - 1, "col": split_col, "text": "", "pad": 0})
            self.cursor_row = row - 1
            self.cursor_col = split_col
            self.modified = true

    def insert_newline(self):
        var row = self.cursor_row
        var col = self.cursor_col
        var line = self.get_line(row)
        var before = line[0:col]
        # The new line keeps this line's leading whitespace exactly (tabs
        # included) and opens one more level after a ':'.
        var li = 0
        while li < len(before) and (before[li:li + 1] == " " or before[li:li + 1] == "\t"):
            li = li + 1
        var pad = before[0:li]
        var ends_colon = len(string_strip(before)) > 0 and before[len(before) - 1:] == ":"
        if ends_colon:
            pad = pad + self.indent_unit
        self._raw_split(row, col, pad)
        self._record_op({"op": "newline", "row": row, "col": col, "text": pad, "pad": len(pad)})
        self.cursor_row = row + 1
        self.cursor_col = len(pad)
        self.modified = true

    # ── raw mutation primitives ─────────────────────────────────────────────
    # Single-purpose, unrecorded edits to self.lines. Every user-facing edit
    # method above is built from these; undo/redo replay the same primitives
    # in reverse rather than reconstructing the document from a text copy.
    def _raw_insert(self, row, col, text):
        var line = self.lines[row]
        self.lines[row] = line[0:col] + text + line[col:]

    def _raw_delete(self, row, col, count):
        var line = self.lines[row]
        self.lines[row] = line[0:col] + line[col + count:]

    # Splits lines[row] at col into two lines, indenting the new second line
    # by pad_len spaces. The forward half of insert_newline, and the inverse
    # of _raw_join.
    # In-place list edits (insert/pop) rather than rebuilding self.lines:
    # the interpreter never reclaims a list (GC_NOTES.md), so the old
    # copy-the-whole-document per Enter cost a document-sized allocation per
    # keystroke that was never given back.
    def _raw_split(self, row, col, pad):
        var line = self.lines[row]
        self.lines[row] = line[0:col]
        self.lines.insert(row + 1, pad + line[col:])
        self.line_count = self.line_count + 1

    # Inserts possibly multi-line text at (row, col); returns [end_row, end_col].
    def _raw_insert_text(self, row, col, text):
        var parts = string_split(text, "\n")
        if len(parts) == 1:
            self._raw_insert(row, col, text)
            return [row, col + len(text)]
        var line = self.lines[row]
        var head = line[0:col]
        var tail = line[col:]
        var np = len(parts)
        if np <= 64:
            self.lines[row] = head + parts[0]
            var k = 1
            while k < np:
                var piece = parts[k]
                if k == np - 1:
                    piece = piece + tail
                self.lines.insert(row + k, piece)
                k = k + 1
            self.line_count = self.line_count + np - 1
        else:
            # A large paste: one rebuild beats np shifts of the whole list.
            var out = []
            var i = 0
            while i < self.line_count:
                if i == row:
                    out.append(head + parts[0])
                    var k2 = 1
                    while k2 < np - 1:
                        out.append(parts[k2])
                        k2 = k2 + 1
                    out.append(parts[np - 1] + tail)
                else:
                    out.append(self.lines[i])
                i = i + 1
            self.lines = out
            self.line_count = len(out)
        return [row + len(parts) - 1, len(parts[len(parts) - 1])]

    # Removes [(r1,c1), (r2,c2)) and returns the removed text.
    def _raw_delete_text(self, r1, c1, r2, c2):
        var removed = self.text_range(r1, c1, r2, c2)
        if r1 == r2:
            self._raw_delete(r1, c1, c2 - c1)
            return removed
        var head = string_slice(self.lines[r1], 0, c1)
        var tail = string_slice(self.lines[r2], c2, len(self.lines[r2]))
        if r2 - r1 <= 64:
            self.lines[r1] = head + tail
            var k = r1 + 1
            while k <= r2:
                self.lines.pop(r1 + 1)
                k = k + 1
            self.line_count = self.line_count - (r2 - r1)
            return removed
        var out = []
        var i = 0
        while i < self.line_count:
            if i == r1:
                out.append(head + tail)
            elif i < r1 or i > r2:
                out.append(self.lines[i])
            i = i + 1
        self.lines = out
        self.line_count = len(out)
        return removed

    # Merges lines[row+1] into lines[row], dropping pad_len leading characters
    # from lines[row+1] first. The forward half of delete_char_back's line
    # merge (pad_len 0, nothing stripped), and the inverse of _raw_split.
    def _raw_join(self, row, pad_len):
        var prev = self.lines[row]
        var cur = self.lines[row + 1]
        self.lines[row] = prev + cur[pad_len:]
        self.lines.pop(row + 1)
        self.line_count = self.line_count - 1

    # ── operation-based undo/redo ───────────────────────────────────────────
    def _record_op(self, e):
        self.op_seq = self.op_seq + 1
        e["id"] = self.op_seq
        e["g"] = self._group_for(e)
        self.undo_ops.append(e)
        self.undo_n = self.undo_n + 1
        self.redo_ops = []
        self.redo_n = 0
        if self.undo_n > self.max_undo_ops:
            var kept = []
            var i = 1
            while i < self.undo_n:
                kept.append(self.undo_ops[i])
                i = i + 1
            self.undo_ops = kept
            self.undo_n = self.undo_n - 1
        # Only "snapshot" entries (push_snapshot, for the coarse multi-line
        # edits below) cost anything proportional to document size; bound
        # their total the same way the old whole-IDE undo stack did.
        var budget = 4000000
        var used = 0
        var j = self.undo_n - 1
        var keep_from = 0
        while j >= 0:
            if self.undo_ops[j]["op"] == "snapshot":
                used = used + len(self.undo_ops[j]["text"])
            if used > budget and keep_from == 0:
                keep_from = j + 1
            j = j - 1
        if keep_from > 0:
            var kept2 = []
            var m = keep_from
            while m < self.undo_n:
                kept2.append(self.undo_ops[m])
                m = m + 1
            self.undo_ops = kept2
            self.undo_n = len(kept2)

    # Decides whether e continues the current undo step. Typing continues a
    # typing run (including Enter, so a line typed and its newline undo
    # together); consecutive backspaces/deletes continue a deletion run;
    # anything else - or a switch between typing and deleting, or the caret
    # having moved in between - starts a new step.
    def _group_for(self, e):
        if self.hold:
            return self.group
        var kind = "other"
        var op = e["op"]
        if op == "insert" or op == "newline":
            kind = "type"
        elif op == "delete" or op == "fdelete" or op == "join":
            kind = "del"
        var cont = false
        if self.join_next:
            self.join_next = false
            cont = self.group > 0
        elif self.coalesce and kind != "other" and kind == self.last_kind:
            cont = (e["row"] == self.last_row and e["col"] == self.last_end) or op == "newline" or op == "join"
            if kind == "del" and op == "delete":
                cont = cont or (e["row"] == self.last_row and e["col"] == self.last_end - 1)
            if kind == "type" and self.last_row + 1 == e["row"] and e["col"] == self.last_end:
                cont = true
        if not cont:
            self.group = self.group + 1
        self.last_kind = kind
        self.last_row = e["row"]
        if op == "insert":
            self.last_end = e["col"] + len(e["text"])
        elif op == "newline":
            self.last_row = e["row"] + 1
            self.last_end = e["pad"]
        elif op == "delete":
            self.last_end = e["col"]
        else:
            self.last_end = e["col"]
        if not self.coalesce:
            self.last_kind = ""
        return self.group

    # For edits too coarse to express as insert/delete/newline/join (cut
    # line, paste, comment toggle, move line, indent/dedent a range,
    # find/replace-all) - one full-text copy per discrete user action, not
    # per keystroke, which is what made the old whole-IDE snapshot stack
    # expensive.
    def push_snapshot(self):
        self._record_op({"op": "snapshot", "row": self.cursor_row, "col": self.cursor_col,
                          "text": self.get_all_text(), "pad": 0})

    def _restore_text(self, text):
        # A snapshot holds get_all_text() (LF); keep the file's own line
        # ending across the restore.
        var eol = self.eol
        self._parse_content(text)
        self.eol = eol

    # Applies the inverse of entry e and returns the entry that would undo
    # THIS change, for the opposite stack - same shape as
    # lib/gui_piecetable.ny's PieceTable._apply_inverse.
    def _apply_inverse(self, e):
        var op = e["op"]
        if op == "insert":
            self._raw_delete(e["row"], e["col"], len(e["text"]))
            self.cursor_row = e["row"]
            self.cursor_col = e["col"]
            return {"op": "delete", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        if op == "delete":
            self._raw_insert(e["row"], e["col"], e["text"])
            self.cursor_row = e["row"]
            self.cursor_col = e["col"] + len(e["text"])
            return {"op": "insert", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        if op == "newline":
            self._raw_join(e["row"], e["pad"])
            self.cursor_row = e["row"]
            self.cursor_col = e["col"]
            return {"op": "join", "row": e["row"], "col": e["col"], "text": e["text"], "pad": e["pad"]}
        if op == "join":
            var pt = e["text"]
            if len(pt) != e["pad"]:
                pt = " " * e["pad"]
            self._raw_split(e["row"], e["col"], pt)
            self.cursor_row = e["row"] + 1
            self.cursor_col = e["pad"]
            return {"op": "newline", "row": e["row"], "col": e["col"], "text": pt, "pad": e["pad"]}
        if op == "fdelete":
            self._raw_insert(e["row"], e["col"], e["text"])
            self.cursor_row = e["row"]
            self.cursor_col = e["col"]
            return {"op": "unfdelete", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        if op == "unfdelete":
            self._raw_delete(e["row"], e["col"], len(e["text"]))
            self.cursor_row = e["row"]
            self.cursor_col = e["col"]
            return {"op": "fdelete", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        if op == "instext":
            var parts = string_split(e["text"], "\n")
            var er = e["row"] + len(parts) - 1
            var ec = len(parts[len(parts) - 1])
            if len(parts) == 1:
                ec = e["col"] + len(e["text"])
            self._raw_delete_text(e["row"], e["col"], er, ec)
            self.cursor_row = e["row"]
            self.cursor_col = e["col"]
            return {"op": "deltext", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        if op == "deltext":
            var end = self._raw_insert_text(e["row"], e["col"], e["text"])
            self.cursor_row = end[0]
            self.cursor_col = end[1]
            return {"op": "instext", "row": e["row"], "col": e["col"], "text": e["text"], "pad": 0}
        # "snapshot": the buffer's current text IS the "after" state, since
        # undo/redo only ever pop the most recent entry - capture it for the
        # opposite stack before overwriting.
        var current_text = self.get_all_text()
        var current_row = self.cursor_row
        var current_col = self.cursor_col
        self._restore_text(e["text"])
        self.cursor_row = e["row"]
        self.cursor_col = e["col"]
        return {"op": "snapshot", "row": current_row, "col": current_col, "text": current_text, "pad": 0}

    def can_undo(self):
        return self.undo_n > 0

    def can_redo(self):
        return self.redo_n > 0

    # Pops the top entry of `stack` (a list plus its length held on self),
    # applies its inverse and returns [inverse_entry, group].
    def _pop_apply(self, from_undo):
        var e = none
        if from_undo:
            e = self.undo_ops[self.undo_n - 1]
            self.undo_ops.pop()
            self.undo_n = self.undo_n - 1
        else:
            e = self.redo_ops[self.redo_n - 1]
            self.redo_ops.pop()
            self.redo_n = self.redo_n - 1
        var inv = self._apply_inverse(e)
        inv["id"] = e["id"]
        inv["g"] = e["g"]
        return inv

    def undo(self):
        if self.undo_n == 0:
            return false
        var g = self.undo_ops[self.undo_n - 1]["g"]
        while self.undo_n > 0 and self.undo_ops[self.undo_n - 1]["g"] == g:
            var inv = self._pop_apply(true)
            self.redo_ops.append(inv)
            self.redo_n = self.redo_n + 1
        self.modified = true
        self.last_kind = ""
        return true

    def redo(self):
        if self.redo_n == 0:
            return false
        var g = self.redo_ops[self.redo_n - 1]["g"]
        while self.redo_n > 0 and self.redo_ops[self.redo_n - 1]["g"] == g:
            var inv = self._pop_apply(false)
            self.undo_ops.append(inv)
            self.undo_n = self.undo_n + 1
        self.modified = true
        self.last_kind = ""
        return true

    def move_cursor(self, drow, dcol):
        self.cursor_row = self.cursor_row + drow
        if self.cursor_row < 0:
            self.cursor_row = 0
        if self.cursor_row >= self.line_count:
            self.cursor_row = self.line_count - 1
        var line_len = len(self.get_line(self.cursor_row))
        if dcol != 0:
            self.cursor_col = self.cursor_col + dcol
        if self.cursor_col < 0:
            self.cursor_col = 0
        if self.cursor_col > line_len:
            self.cursor_col = line_len

    def get_stats(self):
        var words = 0
        var chars = 0
        var i = 0
        while i < self.line_count:
            chars = chars + len(self.lines[i])
            var parts = string_split(string_strip(self.lines[i]), " ")
            var j = 0
            while j < len(parts):
                if len(parts[j]) > 0:
                    words = words + 1
                j = j + 1
            i = i + 1
        return {"lines": self.line_count, "chars": chars, "words": words}


# ─── SyntaxHighlighter  -  full Nython tokeniser ────────────────────────────────
class SyntaxHighlighter:
    def __init__(self):
        # Control-flow keywords (VS Code colours these purple in Dark+) ...
        self.keywords = ["if", "elif", "else", "while", "for", "in", "return",
                         "not", "and", "or", "print", "do", "end", "break", "continue",
                         "try", "except", "catch", "finally", "raise", "throw", "with",
                         "pass", "yield", "assert", "match", "case", "switch", "is",
                         "instanceof", "xor", "repeat", "until", "await", "async"]
        # ... and declaration / storage keywords plus language constants
        # (blue). One undifferentiated keyword colour was the main reason the
        # editor did not read like VS Code.
        self.storage = ["def", "class", "var", "lambda", "import", "from", "as",
                        "global", "del", "struct", "enum", "interface", "namespace",
                        "module", "new", "package", "implements", "extends", "self",
                        "super", "true", "false", "none", "undefined"]
        self.builtins = ["len", "str", "int", "float", "bool", "type", "range",
                         "list", "dict", "set", "tuple", "abs", "min", "max",
                         "sum", "sorted", "reversed", "enumerate", "zip", "map",
                         "filter", "input", "open", "repr", "hash",
                         "isinstance", "hasattr", "getattr", "setattr", "dir",
                         "string_find", "string_split", "string_strip", "string_upper",
                         "string_lower", "string_replace", "string_startswith",
                         "string_endswith", "string_join", "keys", "values"]
        self.type_names = ["Color", "Rect", "Font", "Widget", "Window", "Button",
                           "Label", "Panel", "VBox", "HBox", "Theme", "Event",
                           "Tensor", "Module", "Linear", "Conv2d", "ReLU", "LSTM"]
        # Colours. Two palettes: the dark set is tuned for a near-black editor
        # background, the light set for a white one. Reusing the dark colours on
        # a light background leaves keywords and strings washed out to the point
        # of being unreadable, so set_dark() swaps the whole palette.
        self.dark = true
        # User-extensible tokens. `custom` maps an exact word to a colour and is
        # consulted before every built-in category, so a user rule always wins.
        # `custom_names` keeps insertion order for listing them back.
        self.custom = {}
        self.custom_names = []
        self._kw = {}
        self._st = {}
        self._bi = {}
        self._ty = {}
        # Python-language files (.py) are coloured by Python's words only:
        # Nython's extra keywords (var, true, none, unless ...) are ordinary
        # names there, as the engines read them (round 85/86).
        self.py = false
        self.py_keywords = ["if", "elif", "else", "while", "for", "in", "return", "not", "and", "or",
                            "break", "continue", "try", "except", "finally", "raise", "with", "pass",
                            "yield", "assert", "match", "case", "is", "await", "async"]
        self.py_storage = ["def", "class", "lambda", "import", "from", "as", "global", "nonlocal", "del",
                           "self", "cls", "True", "False", "None", "super"]
        self.py_builtins = ["abs", "aiter", "all", "anext", "any", "ascii", "bin", "bool", "breakpoint",
                            "bytearray", "bytes", "callable", "chr", "classmethod", "compile", "complex",
                            "delattr", "dict", "dir", "divmod", "enumerate", "eval", "exec", "filter",
                            "float", "format", "frozenset", "getattr", "globals", "hasattr", "hash",
                            "help", "hex", "id", "input", "int", "isinstance", "issubclass", "iter",
                            "len", "list", "locals", "map", "max", "memoryview", "min", "next", "object",
                            "oct", "open", "ord", "pow", "print", "property", "range", "repr", "reversed",
                            "round", "set", "setattr", "slice", "sorted", "staticmethod", "str", "sum",
                            "tuple", "vars", "zip", "__import__", "NotImplemented", "Ellipsis",
                            "__name__", "__file__", "__doc__", "exit", "quit"]
        self._pkw = {}
        self._pst = {}
        self._pbi = {}
        self.language_loaded = false
        self._index_words()
        self.set_dark(true)

    # The whole language, asked of the runtime: every word the lexer takes
    # for a keyword (_ny_keywords) and every builtin the engines define
    # (_ny_builtins_dict) - the hand-written lists above were a third of it
    # (no unless/until/let/const/nonlocal/fn/typeof ..., no chan_*/gui_*/
    # tensor builtins, no exception classes). Called once by the IDE.
    def load_language(self):
        if self.language_loaded:
            return 0
        self.language_loaded = true
        var control = {"elseif": 1, "unless": 1, "until": 1, "loop": 1, "then": 1, "do": 1,
                       "end": 1, "repeat": 1, "switch": 1, "default": 1, "case": 1, "match": 1,
                       "block": 1, "execute": 1, "equals": 1, "parentof": 1, "subclassof": 1,
                       "typeof": 1, "sizeof": 1, "instanceof": 1, "xor": 1, "print": 1}
        var added = 0
        var kws = _ny_keywords()
        var i = 0
        while i < len(kws):
            var w = kws[i]
            if not self._kw.has_key(w) and not self._st.has_key(w):
                if control.has_key(w) or self.py_keywords.count(w) > 0:
                    self.keywords.append(w)
                    self._kw[w] = true
                else:
                    self.storage.append(w)
                    self._st[w] = true
                added = added + 1
            i = i + 1
        for w in ["nonlocal", "cls"]:
            if not self._st.has_key(w):
                self.storage.append(w)
                self._st[w] = true
        var d = _ny_builtins_dict()
        for k in d:
            if len(k) == 0 or k[0:1] == "_":
                continue
            if self._kw.has_key(k) or self._st.has_key(k) or self._bi.has_key(k) or self._ty.has_key(k):
                continue
            var v = d[k]
            if isinstance(v, type):
                self.type_names.append(k)
                self._ty[k] = true
            else:
                self.builtins.append(k)
                self._bi[k] = true
            added = added + 1
        return added

    # Word -> category lookups as maps: _word_color used to scan four lists
    # linearly for every identifier on every line it tokenised.
    def _index_words(self):
        self._kw = {}
        self._st = {}
        self._bi = {}
        self._ty = {}
        var i = 0
        while i < len(self.keywords):
            self._kw[self.keywords[i]] = true
            i = i + 1
        i = 0
        while i < len(self.storage):
            self._st[self.storage[i]] = true
            i = i + 1
        i = 0
        while i < len(self.builtins):
            self._bi[self.builtins[i]] = true
            i = i + 1
        i = 0
        while i < len(self.type_names):
            self._ty[self.type_names[i]] = true
            i = i + 1
        self._pkw = {}
        self._pst = {}
        self._pbi = {}
        for w in self.py_keywords:
            self._pkw[w] = true
        for w in self.py_storage:
            self._pst[w] = true
        for w in self.py_builtins:
            self._pbi[w] = true

    # ── extension API ────────────────────────────────────────────────────────
    # add_keyword / add_builtin / add_type put a word into an existing category
    # so it picks up that category's colour in both themes automatically.
    def add_keyword(self, word):
        if not self._has(self.keywords, word):
            self.keywords.append(word)
        self._kw[word] = true
        return true

    def add_builtin(self, word):
        if not self._has(self.builtins, word):
            self.builtins.append(word)
        self._bi[word] = true
        return true

    def add_type(self, word):
        if not self._has(self.type_names, word):
            self.type_names.append(word)
        self._ty[word] = true
        return true

    # add_token gives a word its own colour, independent of the categories.
    # Passing none for the colour removes the rule.
    def add_token(self, word, color):
        if color == none:
            if self.custom.has_key(word):
                self.custom.remove(word)
                var keep = []
                var i = 0
                while i < len(self.custom_names):
                    if self.custom_names[i] != word:
                        keep.append(self.custom_names[i])
                    i = i + 1
                self.custom_names = keep
            return true
        if not self.custom.has_key(word):
            self.custom_names.append(word)
        self.custom[word] = color
        return true

    def add_tokens(self, words, color):
        var i = 0
        while i < len(words):
            self.add_token(words[i], color)
            i = i + 1
        return len(words)

    def clear_tokens(self):
        self.custom = {}
        self.custom_names = []
        return true

    def token_list(self):
        return self.custom_names

    def _has(self, arr, word):
        var i = 0
        while i < len(arr):
            if arr[i] == word:
                return true
            i = i + 1
        return false

    # Load rules from a plain-text file: "colour  word word word" per line,
    # where colour is keyword | builtin | type | r,g,b. Lines starting with #
    # are comments. Returns the number of rules applied, or -1 if unreadable.
    def load_rules(self, path):
        # read_file returns "" for a missing path as well as for an empty file,
        # so existence has to be checked separately to distinguish "could not
        # read" from "read, nothing in it".
        if not os_exists(path):
            return 0 - 1
        var text = read_file(path)
        if text == none:
            return 0 - 1
        var applied = 0
        var lines = string_split(text, "\n")
        var i = 0
        while i < len(lines):
            var ln = string_strip(lines[i])
            if len(ln) > 0 and string_find(ln, "#") != 0:
                var sp = string_find(ln, " ")
                if sp > 0:
                    var head = string_strip(string_slice(ln, 0, sp))
                    var rest = string_strip(string_slice(ln, sp + 1, len(ln)))
                    var words = string_split(rest, " ")
                    var col = none
                    if string_find(head, ",") > 0:
                        var parts = string_split(head, ",")
                        if len(parts) >= 3:
                            col = Color(int(parts[0]), int(parts[1]), int(parts[2]), 255)
                    var w = 0
                    while w < len(words):
                        var word = string_strip(words[w])
                        if word != "":
                            if head == "keyword":
                                self.add_keyword(word)
                            elif head == "builtin":
                                self.add_builtin(word)
                            elif head == "type":
                                self.add_type(word)
                            elif col != none:
                                self.add_token(word, col)
                            applied = applied + 1
                        w = w + 1
            i = i + 1
        return applied

    # VS Code Default Dark+ / Default Light+ token colours.
    def set_dark(self, on):
        self.dark = on
        if on:
            self.c_keyword  = Color(197, 134, 192, 255)   # #C586C0 control flow
            self.c_storage  = Color(86, 156, 214, 255)    # #569CD6 def/class/var, constants
            self.c_builtin  = Color(220, 220, 170, 255)   # #DCDCAA functions
            self.c_func     = Color(220, 220, 170, 255)   # #DCDCAA
            self.c_string   = Color(206, 145, 120, 255)   # #CE9178
            self.c_escape   = Color(215, 186, 125, 255)   # #D7BA7D
            self.c_comment  = Color(106, 153, 85, 255)    # #6A9955
            self.c_number   = Color(181, 206, 168, 255)   # #B5CEA8
            self.c_class_n  = Color(78, 201, 176, 255)    # #4EC9B0
            self.c_type     = Color(78, 201, 176, 255)    # #4EC9B0
            self.c_operator = Color(212, 212, 212, 255)   # #D4D4D4
            self.c_self     = Color(86, 156, 214, 255)    # #569CD6
            self.c_var      = Color(156, 220, 254, 255)   # #9CDCFE variables
            self.c_default  = Color(212, 212, 212, 255)   # #D4D4D4
            self.c_decorator= Color(220, 220, 170, 255)
            self.c_lineno   = Color(133, 133, 133, 255)
            self.c_active_ln= Color(198, 198, 198, 255)
        else:
            self.c_keyword  = Color(175, 0, 219, 255)     # #AF00DB
            self.c_storage  = Color(0, 0, 255, 255)       # #0000FF
            self.c_builtin  = Color(121, 94, 38, 255)     # #795E26
            self.c_func     = Color(121, 94, 38, 255)
            self.c_string   = Color(163, 21, 21, 255)     # #A31515
            self.c_escape   = Color(238, 0, 0, 255)       # #EE0000
            self.c_comment  = Color(0, 128, 0, 255)       # #008000
            self.c_number   = Color(9, 134, 88, 255)      # #098658
            self.c_class_n  = Color(38, 127, 153, 255)    # #267F99
            self.c_type     = Color(38, 127, 153, 255)
            self.c_operator = Color(0, 0, 0, 255)
            self.c_self     = Color(0, 0, 255, 255)
            self.c_var      = Color(0, 16, 128, 255)      # #001080
            self.c_default  = Color(0, 0, 0, 255)
            self.c_decorator= Color(121, 94, 38, 255)
            self.c_lineno   = Color(35, 120, 147, 255)
            self.c_active_ln= Color(11, 33, 111, 255)

    # One line -> [{"text", "color"}]. Called only when a line's layout is
    # not already cached, never per frame.
    def tokenise_line(self, line):
        var segments = []
        if len(line) == 0:
            return segments
        var stripped = string_strip(line)
        if string_startswith(stripped, "#"):
            segments.append({"text": line, "color": self.c_comment})
            return segments
        if string_startswith(stripped, "@"):
            segments.append({"text": line, "color": self.c_decorator})
            return segments
        var n = len(line)
        var i = 0
        var j = 0
        var ch = ""
        var word = ""
        var wc = none
        var prev_word = ""
        while i < n:
            ch = line[i:i + 1]
            if ch == "#":
                segments.append({"text": line[i:], "color": self.c_comment})
                i = n
            elif ch == "\"" or ch == "'":
                # Strings, with backslash escapes, so a \" inside a string no
                # longer ends it early and colours the rest of the line wrong.
                j = i + 1
                while j < n and line[j:j + 1] != ch:
                    if line[j:j + 1] == "\\":
                        j = j + 1
                    j = j + 1
                if j < n:
                    j = j + 1
                segments.append({"text": line[i:j], "color": self.c_string})
                i = j
            elif (ch >= "0" and ch <= "9"):
                j = i
                if ch == "0" and i + 1 < n and (line[i + 1:i + 2] == "x" or line[i + 1:i + 2] == "b" or line[i + 1:i + 2] == "o"):
                    j = i + 2
                while j < n and (self._is_id_char(line[j:j + 1]) or (line[j:j + 1] == "." and j + 1 < n and line[j + 1:j + 2] >= "0" and line[j + 1:j + 2] <= "9")):
                    j = j + 1
                segments.append({"text": line[i:j], "color": self.c_number})
                i = j
            elif self._is_id_char(ch):
                j = i
                while j < n and self._is_id_char(line[j:j + 1]):
                    j = j + 1
                word = line[i:j]
                wc = self._word_color(word)
                if prev_word == "def":
                    wc = self.c_func
                elif prev_word == "class" or prev_word == "struct" or prev_word == "enum" or prev_word == "interface":
                    wc = self.c_class_n
                elif wc == self.c_var:
                    # An identifier followed by "(" is a call.
                    var k = j
                    while k < n and line[k:k + 1] == " ":
                        k = k + 1
                    if k < n and line[k:k + 1] == "(":
                        wc = self.c_func
                segments.append({"text": word, "color": wc})
                prev_word = word
                i = j
            elif ch == " ":
                j = i
                while j < n and line[j:j + 1] == " ":
                    j = j + 1
                segments.append({"text": line[i:j], "color": self.c_default})
                i = j
            else:
                segments.append({"text": ch, "color": self.c_operator})
                i = i + 1
        return segments

    def _is_op_char(self, ch):
        if ch == "+": return true
        if ch == "-": return true
        if ch == "*": return true
        if ch == "/": return true
        if ch == "%": return true
        if ch == "=": return true
        if ch == "<": return true
        if ch == ">": return true
        if ch == "!": return true
        return false

    def _is_id_char(self, ch):
        if ch >= "a" and ch <= "z": return true
        if ch >= "A" and ch <= "Z": return true
        if ch >= "0" and ch <= "9": return true
        if ch == "_": return true
        return false

    def _word_color(self, word):
        if self.custom.has_key(word):
            return self.custom[word]
        if word == "self":
            return self.c_self
        if self.py:
            if self._pkw.has_key(word):
                return self.c_keyword
            if self._pst.has_key(word):
                return self.c_storage
            if self._pbi.has_key(word):
                return self.c_builtin
            if len(word) > 0 and word[0:1] >= "A" and word[0:1] <= "Z":
                return self.c_type
            return self.c_var
        if self._kw.has_key(word):
            return self.c_keyword
        if self._st.has_key(word):
            return self.c_storage
        if self._bi.has_key(word):
            return self.c_builtin
        if self._ty.has_key(word):
            return self.c_type
        if len(word) > 0 and word[0:1] >= "A" and word[0:1] <= "Z":
            return self.c_type
        return self.c_var


# ─── RichEditor  -  GPU-style syntax-highlighted editor ─────────────────────────
class RichEditor:
    def __init__(self, x, y, w, h):
        self.rect = Rect(x, y, w, h)
        self.buffer = none
        self.hl = SyntaxHighlighter()
        self.scroll_y = 0
        self.scroll_x = 0
        self.line_h = 20
        self.char_w = 8
        self.gutter_w = 56
        self.font = Font("monospace", 13, false, false)
        self.font_bold = Font("monospace", 13, true, false)
        self.font_ui = Font("sans-serif", 11, false, false)
        self.focused = false
        self.blink_t = 0.0
        self.blink_v = true
        self.bg = Color(18, 20, 34, 255)
        self.gutter_bg = Color(14, 16, 28, 255)
        self.active_line_bg = Color(255, 255, 255, 6)
        self.cursor_c = Color(99, 102, 241, 255)
        self.selection_c = Color(99, 102, 241, 40)
        self.visible = true
        self.id = ""
        self._on_change = none
        self._on_gutter_click = none

    def set_buffer(self, buf):
        self.buffer = buf
        self.scroll_y = 0
        self.scroll_x = 0
        return self

    def on_change(self, fn):
        self._on_change = fn
        return self

    def on_gutter_click(self, fn):
        self._on_gutter_click = fn
        return self

    def _visible_lines(self):
        return int(self.rect.h / self.line_h) + 2

    def handle_event(self, event):
        if not self.visible or self.buffer == none:
            return
        if event.type == "mousedown":
            if self.rect.contains(event.x, event.y):
                self.focused = true
                var ex = event.x - self.rect.x
                var ey = event.y - self.rect.y
                if ex < self.gutter_w:
                    var row = int((ey + self.scroll_y) / self.line_h)
                    if row >= 0 and row < self.buffer.line_count:
                        if self._on_gutter_click != none:
                            self._on_gutter_click(row + 1)
                else:
                    row = int((ey + self.scroll_y) / self.line_h)
                    var col = int((ex - self.gutter_w + self.scroll_x) / self.char_w)
                    if row < 0: row = 0
                    if row >= self.buffer.line_count: row = self.buffer.line_count - 1
                    var line_len = len(self.buffer.get_line(row))
                    if col < 0: col = 0
                    if col > line_len: col = line_len
                    self.buffer.cursor_row = row
                    self.buffer.cursor_col = col
                event.consume()
            else:
                self.focused = false
        elif event.type == "scroll" and self.rect.contains(event.x, event.y):
            self.scroll_y = self.scroll_y - event.delta * self.line_h * 3
            if self.scroll_y < 0: self.scroll_y = 0
            var max_scroll = self.buffer.line_count * self.line_h - self.rect.h + 40
            if max_scroll < 0: max_scroll = 0
            if self.scroll_y > max_scroll: self.scroll_y = max_scroll
        elif event.type == "keydown" and self.focused and self.buffer != none:
            var consumed = true
            if event.key == "up":
                self.buffer.move_cursor(-1, 0)
                self._ensure_cursor_visible()
            elif event.key == "down":
                self.buffer.move_cursor(1, 0)
                self._ensure_cursor_visible()
            elif event.key == "left":
                self.buffer.move_cursor(0, -1)
            elif event.key == "right":
                self.buffer.move_cursor(0, 1)
            elif event.key == "home":
                var line = self.buffer.get_line(self.buffer.cursor_row)
                var indent = 0
                var li = 0
                while li < len(line) and line[li:li+1] == " ":
                    indent = indent + 1
                    li = li + 1
                if self.buffer.cursor_col == indent:
                    self.buffer.cursor_col = 0
                else:
                    self.buffer.cursor_col = indent
            elif event.key == "end":
                self.buffer.cursor_col = len(self.buffer.get_line(self.buffer.cursor_row))
            elif event.key == "enter":
                self.buffer.insert_newline()
                self._ensure_cursor_visible()
                if self._on_change != none: self._on_change(self.buffer)
            elif event.key == "backspace":
                self.buffer.delete_char_back()
                if self._on_change != none: self._on_change(self.buffer)
            elif event.key == "tab":
                self.buffer.insert_char(" ")
                self.buffer.insert_char(" ")
                self.buffer.insert_char(" ")
                self.buffer.insert_char(" ")
                if self._on_change != none: self._on_change(self.buffer)
            else:
                consumed = false
            if consumed:
                event.consume()
        elif event.type == "textinput" and self.focused and self.buffer != none:
            self.buffer.insert_char(event.text)
            if self._on_change != none: self._on_change(self.buffer)
            event.consume()

    def _ensure_cursor_visible(self):
        if self.buffer == none: return
        var cy = self.buffer.cursor_row * self.line_h
        var view_top = self.scroll_y
        var view_bot = self.scroll_y + self.rect.h - self.line_h * 2
        if cy < view_top:
            self.scroll_y = cy - self.line_h
            if self.scroll_y < 0: self.scroll_y = 0
        if cy > view_bot:
            self.scroll_y = cy - self.rect.h + self.line_h * 3

    def draw(self, renderer):
        if not self.visible or self.buffer == none:
            return
        renderer.fill_rect(self.rect, self.bg)
        self.blink_t = self.blink_t + 0.03
        if self.blink_t > 1.0:
            self.blink_t = 0.0
            self.blink_v = not self.blink_v
        var first = max(0, int(self.scroll_y / self.line_h))
        var vis = self._visible_lines()
        renderer.set_clip(self.rect)
        var i = first
        while i < self.buffer.line_count and i < first + vis:
            var ly = self.rect.y + i * self.line_h - self.scroll_y
            if i == self.buffer.cursor_row and self.focused:
                renderer.fill_rect(Rect(self.rect.x, ly, self.rect.w, self.line_h), self.active_line_bg)
            var lx = self.rect.x + self.gutter_w - self.scroll_x
            var segments = self.hl.tokenise_line(self.buffer.get_line(i))
            var si = 0
            while si < len(segments):
                var seg = segments[si]
                renderer.draw_text(seg["text"], lx, ly + 3, self.font, seg["color"])
                lx = lx + len(seg["text"]) * self.char_w
                si = si + 1
            if i == self.buffer.cursor_row and self.focused and self.blink_v:
                var cx = self.rect.x + self.gutter_w + self.buffer.cursor_col * self.char_w - self.scroll_x
                renderer.fill_rect(Rect(cx, ly + 2, 2, self.line_h - 4), self.cursor_c)
            i = i + 1
        renderer.clear_clip()
        renderer.fill_rect(Rect(self.rect.x, self.rect.y, self.gutter_w, self.rect.h), self.gutter_bg)
        renderer.draw_line(self.rect.x + self.gutter_w, self.rect.y, self.rect.x + self.gutter_w, self.rect.bottom(), Color(255,255,255,10), 1)
        renderer.set_clip(Rect(self.rect.x, self.rect.y, self.gutter_w, self.rect.h))
        var gi = first
        while gi < self.buffer.line_count and gi < first + vis:
            var gy = self.rect.y + gi * self.line_h - self.scroll_y
            var ln_str = str(gi + 1)
            var lc = self.hl.c_active_ln if gi == self.buffer.cursor_row else self.hl.c_lineno
            renderer.draw_text(ln_str, self.rect.x + self.gutter_w - 10 - len(ln_str) * 7, gy + 3, self.font_ui, lc)
            gi = gi + 1
        renderer.clear_clip()

    def set_pos(self, x, y):
        self.rect.x = x
        self.rect.y = y

    def set_size(self, w, h):
        self.rect.w = w
        self.rect.h = h


# ─── OutputConsole  -  pretty output panel ──────────────────────────────────────
class OutputConsole:
    def __init__(self, x, y, w, h):
        self.rect = Rect(x, y, w, h)
        self.entries = []
        self.entry_count = 0
        self.scroll_y = 0
        self.bg = Color(12, 14, 24, 255)
        self.font = Font("monospace", 12, false, false)
        self.font_bold = Font("monospace", 12, true, false)
        self.font_ui = Font("sans-serif", 11, false, false)
        self.line_h = 18
        self.visible = true
        self.id = ""

    def _kind_color(self, kind):
        if kind == "stdout": return Color(200, 210, 200, 230)
        if kind == "stderr": return Color(255, 100, 80, 240)
        if kind == "info":   return Color(100, 180, 255, 220)
        if kind == "ok":     return Color(80, 220, 120, 230)
        if kind == "warn":   return Color(255, 189, 46, 230)
        if kind == "cmd":    return Color(99, 102, 241, 230)
        return Color(180, 182, 220, 200)

    def write(self, text, kind):
        self.entries.append({"text": text, "kind": kind})
        self.entry_count = self.entry_count + 1
        var total = self.entry_count * self.line_h
        var max_scroll = total - self.rect.h + 20
        if max_scroll > 0: self.scroll_y = max_scroll
        return self

    def clear(self):
        self.entries = []
        self.entry_count = 0
        self.scroll_y = 0
        return self

    def handle_event(self, event):
        if not self.visible: return
        if event.type == "scroll" and self.rect.contains(event.x, event.y):
            self.scroll_y = self.scroll_y - event.delta * self.line_h * 3
            if self.scroll_y < 0: self.scroll_y = 0

    def draw(self, renderer):
        if not self.visible: return
        renderer.fill_rect(self.rect, self.bg)
        renderer.set_clip(self.rect)
        var first = max(0, int(self.scroll_y / self.line_h))
        var vis = int(self.rect.h / self.line_h) + 2
        var i = first
        while i < self.entry_count and i < first + vis:
            var e = self.entries[i]
            var ly = self.rect.y + i * self.line_h - self.scroll_y + 2
            var lc = self._kind_color(e["kind"])
            if e["kind"] == "cmd":
                renderer.draw_text("$ " + e["text"], self.rect.x + 8, ly, self.font_bold, lc)
            elif e["kind"] == "stderr":
                renderer.fill_rect(Rect(self.rect.x, ly - 1, self.rect.w, self.line_h), Color(255,80,60,8))
                renderer.fill_rect(Rect(self.rect.x, ly - 1, 3, self.line_h), Color(255,80,60,180))
                renderer.draw_text(e["text"], self.rect.x + 10, ly, self.font, lc)
            else:
                renderer.draw_text(e["text"], self.rect.x + 8, ly, self.font, lc)
            i = i + 1
        renderer.clear_clip()
        if self.entry_count == 0:
            renderer.draw_text("No output yet. Run a file to see results here.", self.rect.x + int(self.rect.w / 2) - 140, self.rect.y + int(self.rect.h / 2), self.font_ui, Color(50, 52, 80, 120))

    def set_pos(self, x, y): self.rect.x = x; self.rect.y = y
    def set_size(self, w, h): self.rect.w = w; self.rect.h = h
    def show(self): self.visible = true
    def hide(self): self.visible = false


# ─── NythonIDE v3.0 ───────────────────────────────────────────────────────────
