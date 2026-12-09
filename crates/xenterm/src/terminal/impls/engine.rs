use rio_vt::ansi::CursorShape;
use rio_vt::config::colors::{AnsiColor, ColorRgb};
use rio_vt::crosswords::grid::Grid;
use rio_vt::crosswords::pos::{Column, Line, Pos};
use rio_vt::crosswords::square::Square;
use rio_vt::crosswords::style::StyleFlags;
use rio_vt::crosswords::{Crosswords, CrosswordsSize, Mode};
use rio_vt::event::{VoidListener, WindowId};
use rio_vt::performer::handler::Processor;

use crate::terminal::{HistSpan, Line as RenderLine};

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(crate) enum TerminalColor {
    #[default]
    Default,
    Idx(u8),
    Rgb(u8, u8, u8),
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(crate) enum MouseProtocolEncoding {
    #[default]
    Default,
    Utf8,
    Sgr,
}
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(crate) enum MouseProtocolMode {
    #[default]
    None,
    Press,
    PressRelease,
    ButtonMotion,
    AnyMotion,
}

#[derive(Clone, Debug)]
pub(crate) struct TerminalCell {
    pub(crate) text: String,
    pub(crate) fg: TerminalColor,
    pub(crate) bg: TerminalColor,
    pub(crate) bold: bool,
    pub(crate) inverse: bool,
    pub(crate) is_wide: bool,
    pub(crate) is_wide_continuation: bool,
}

impl TerminalCell {
    pub(crate) fn contents(&self) -> String {
        self.text.clone()
    }
    pub(crate) fn fgcolor(&self) -> TerminalColor {
        self.fg
    }
    pub(crate) fn bgcolor(&self) -> TerminalColor {
        self.bg
    }
    pub(crate) fn bold(&self) -> bool {
        self.bold
    }
    pub(crate) fn inverse(&self) -> bool {
        self.inverse
    }
    pub(crate) fn is_wide(&self) -> bool {
        self.is_wide
    }
    pub(crate) fn is_wide_continuation(&self) -> bool {
        self.is_wide_continuation
    }
}

pub(crate) struct TerminalRow<'a> {
    grid: &'a Grid<Square>,
    row: Line,
}
impl TerminalRow<'_> {
    pub(crate) fn cell(&self, column: u16) -> Option<TerminalCell> {
        read_cell(self.grid, self.row, column as usize)
    }

    pub(crate) fn wrapped(&self) -> bool {
        self.grid[self.row]
            .inner
            .last()
            .is_some_and(|square| square.wrapline())
    }
}

pub(crate) struct TerminalEngine {
    terminal: Crosswords<VoidListener>,
    processor: Processor,
    normal_history_len: usize,
    normal_lines_evicted: u64,
}

impl TerminalEngine {
    pub(crate) fn new(rows: u16, cols: u16, scrollback: usize) -> Self {
        let size = CrosswordsSize::new(cols.max(1) as usize, rows.max(1) as usize);
        Self {
            terminal: Crosswords::new(
                size,
                CursorShape::Block,
                VoidListener,
                WindowId::from(0),
                0,
                scrollback,
            ),
            processor: Processor::default(),
            normal_history_len: 0,
            normal_lines_evicted: 0,
        }
    }
    pub(crate) fn process(&mut self, bytes: &[u8]) {
        self.refresh_normal_history();
        self.processor.advance(&mut self.terminal, bytes);
        // XenTerm already batches output at presentation checkpoints. Flush
        // Rio's synchronized-update state at this boundary: a final chunk or
        // disconnected peer must not leave text waiting for another PTY read.
        //
        // rio-vt 0.5.32 moved the sync-update bookkeeping from `Processor` to
        // the terminal grid itself (`Crosswords::synchronized_output` /
        // `end_sync_update`), so the flush is now a grid call.
        if self.terminal.synchronized_output() {
            self.terminal.end_sync_update();
        }
        self.refresh_normal_history();
    }

    fn refresh_normal_history(&mut self) {
        if !self.alternate_screen() {
            self.normal_history_len = self.terminal.history_size();
            self.normal_lines_evicted = self.terminal.lines_evicted();
        }
    }

    pub(crate) fn set_size(&mut self, rows: u16, cols: u16) {
        self.resize(rows, cols);
    }

    pub(crate) fn resize(&mut self, rows: u16, cols: u16) {
        let size = CrosswordsSize::new(cols.max(1) as usize, rows.max(1) as usize);
        self.terminal.resize(size);
        self.refresh_normal_history();
    }

    pub(crate) fn screen(&self) -> &Self {
        self
    }

    pub(crate) fn size(&self) -> (u16, u16) {
        (
            self.terminal.screen_lines() as u16,
            self.terminal.columns() as u16,
        )
    }

    pub(crate) fn cursor_position(&self) -> (u16, u16) {
        let pos = self.terminal.grid.cursor.pos;
        (pos.row.0.max(0) as u16, pos.col.0 as u16)
    }
    pub(crate) fn alternate_screen(&self) -> bool {
        self.terminal.mode().contains(Mode::ALT_SCREEN)
    }

    pub(crate) fn application_cursor(&self) -> bool {
        self.terminal.mode().contains(Mode::APP_CURSOR)
    }

    pub(crate) fn application_keypad(&self) -> bool {
        self.terminal.mode().contains(Mode::APP_KEYPAD)
    }

    pub(crate) fn bracketed_paste(&self) -> bool {
        self.terminal.mode().contains(Mode::BRACKETED_PASTE)
    }

    pub(crate) fn cursor_hidden(&self) -> bool {
        !self.terminal.mode().contains(Mode::SHOW_CURSOR)
    }

    pub(crate) fn mouse_protocol_encoding(&self) -> MouseProtocolEncoding {
        let mode = self.terminal.mode();
        if mode.contains(Mode::SGR_MOUSE) {
            MouseProtocolEncoding::Sgr
        } else if mode.contains(Mode::UTF8_MOUSE) {
            MouseProtocolEncoding::Utf8
        } else {
            MouseProtocolEncoding::Default
        }
    }
    pub(crate) fn mouse_protocol_mode(&self) -> MouseProtocolMode {
        let mode = self.terminal.mode();
        if mode.contains(Mode::MOUSE_MOTION) {
            MouseProtocolMode::AnyMotion
        } else if mode.contains(Mode::MOUSE_DRAG) {
            MouseProtocolMode::ButtonMotion
        } else if mode.contains(Mode::MOUSE_REPORT_CLICK) {
            MouseProtocolMode::PressRelease
        } else if mode.contains(Mode::MOUSE_REPORT_X10) {
            MouseProtocolMode::Press
        } else {
            MouseProtocolMode::None
        }
    }

    pub(crate) fn cell(&self, row: u16, column: u16) -> Option<TerminalCell> {
        if row >= self.size().0 {
            return None;
        }
        read_cell(&self.terminal.grid, Line(row as i32), column as usize)
    }

    pub(crate) fn row_wrapped(&self, row: u16) -> bool {
        self.row(row).is_some_and(|row| row.wrapped())
    }

    pub(crate) fn build_live_row(&self, row: u16) -> Option<RenderLine> {
        let (rows, columns) = self.size();
        (row < rows).then(|| build_line(&self.terminal.grid, Line(row as i32), columns as usize))
    }
    pub(crate) fn row(&self, row: u16) -> Option<TerminalRow<'_>> {
        (row < self.size().0).then_some(TerminalRow {
            grid: &self.terminal.grid,
            row: Line(row as i32),
        })
    }

    pub(crate) fn history_len(&self) -> usize {
        if self.alternate_screen() {
            self.normal_history_len
        } else {
            self.terminal.history_size()
        }
    }

    pub(crate) fn history_row(&self, index: usize) -> Option<TerminalRow<'_>> {
        if self.alternate_screen() {
            return None;
        }
        let len = self.history_len();
        (index < len).then_some(TerminalRow {
            grid: &self.terminal.grid,
            row: Line(index as i32 - len as i32),
        })
    }

    pub(crate) fn clear_history(&mut self) {
        self.terminal.clear_saved_history();
        self.refresh_normal_history();
    }
}
fn read_cell(grid: &Grid<Square>, row: Line, column: usize) -> Option<TerminalCell> {
    let square = *grid[row].inner.get(column)?;
    let pos = Pos::new(row, Column(column));
    let continuation = square.is_spacer() || square.is_leading_spacer();
    let text = if continuation {
        String::new()
    } else {
        let text: String = grid
            .cell_text(pos)
            .map(|ch| if ch == '\0' { ' ' } else { ch })
            .collect();
        text
    };
    let style = grid.style_of(&square);
    Some(TerminalCell {
        text,
        fg: color(style.fg),
        bg: color(style.bg),
        bold: style.flags.contains(StyleFlags::BOLD),
        inverse: style.flags.contains(StyleFlags::INVERSE),
        is_wide: square.is_wide(),
        is_wide_continuation: continuation,
    })
}
fn color(value: AnsiColor) -> TerminalColor {
    match value {
        AnsiColor::Indexed(index) => TerminalColor::Idx(index),
        AnsiColor::Spec(ColorRgb { r, g, b }) => TerminalColor::Rgb(r, g, b),
        AnsiColor::Named(name) => {
            let index = name as usize;
            if index < 16 {
                TerminalColor::Idx(index as u8)
            } else {
                TerminalColor::Default
            }
        }
    }
}
impl TerminalEngine {
    /// Rows the visible viewport is scrolled back from the live bottom,
    /// clamped to what can actually be shown (0 on the alternate screen, where
    /// rio-vt keeps the offset itself but there is no scrollback to display).
    pub(crate) fn display_offset(&self) -> usize {
        self.terminal.display_offset().min(self.scrollback_len())
    }

    pub(crate) fn set_display_offset(&mut self, offset: usize) {
        use rio_vt::crosswords::grid::Scroll;
        let target = offset.min(self.terminal.history_size()) as i32;
        let current = self.terminal.display_offset() as i32;
        self.terminal
            .scroll_display(Scroll::Delta(target - current));
    }

    /// Rows the user can scroll back from the live bottom: the native
    /// scrollback length on the normal screen, 0 on the alternate screen.
    ///
    /// [`Self::history_len`] deliberately keeps the normal-screen count while
    /// a TUI owns the alternate screen (history eviction accounting reads it);
    /// scrolling however must follow the visible screen, so a full-screen
    /// application never scrolls the hidden shell's history into view.
    pub(crate) fn scrollback_len(&self) -> usize {
        if self.alternate_screen() {
            0
        } else {
            self.terminal.history_size()
        }
    }

    /// Scrolls the viewport by `lines` rows: positive values go back into
    /// history, negative ones return toward the live prompt.
    ///
    /// Clamped to `0..=scrollback_len()`, so a large wheel delta or a repeated
    /// key press at either end is a cheap no-op. Returns whether the visible
    /// screen actually moved (the caller can skip the repaint/version bump).
    pub(crate) fn scroll_lines(&mut self, lines: i32) -> bool {
        if lines == 0 || self.alternate_screen() {
            return false;
        }
        let current = self.display_offset();
        let target = (current as i64 + lines as i64).clamp(0, self.scrollback_len() as i64);
        let target = target as usize;
        if target == current {
            return false;
        }
        self.set_display_offset(target);
        true
    }
    pub(crate) fn lines_evicted(&self) -> u64 {
        if self.alternate_screen() {
            self.normal_lines_evicted
        } else {
            self.terminal.lines_evicted()
        }
    }

    /// Oldest-first across native history and the visible grid.
    pub(crate) fn line_at_abs(&self, index: usize) -> Option<RenderLine> {
        let history = if self.alternate_screen() {
            0
        } else {
            self.history_len()
        };
        let (rows, columns) = self.size();
        if index >= history + rows as usize {
            return None;
        }
        let row = Line(index as i32 - history as i32);
        Some(build_line(&self.terminal.grid, row, columns as usize))
    }
}

fn build_line(grid: &Grid<Square>, row: Line, columns: usize) -> RenderLine {
    let mut plain = String::with_capacity(columns);
    let mut runs = Vec::new();
    let mut column = 0;
    while column < columns {
        let cell = read_cell(grid, row, column).expect("column in grid");
        let width = if cell.is_wide { 2 } else { 1 };
        if cell.is_wide_continuation {
            column += 1;
            continue;
        }
        plain.push_str(&cell.text);
        let starts_at = column;
        let mut text = cell.text.clone();
        column += width;
        while column < columns {
            let next = read_cell(grid, row, column).expect("column in grid");
            if next.is_wide
                || next.is_wide_continuation
                || next.fg != cell.fg
                || next.bg != cell.bg
                || next.bold != cell.bold
                || next.inverse != cell.inverse
            {
                break;
            }
            plain.push_str(&next.text);
            text.push_str(&next.text);
            column += 1;
        }
        let invisible_blank =
            text.chars().all(|ch| ch == ' ') && cell.bg == TerminalColor::Default && !cell.inverse;
        if !invisible_blank {
            runs.push(HistSpan {
                text,
                fg: cell.fg,
                bg: cell.bg,
                bold: cell.bold,
                inverse: cell.inverse,
                col: starts_at as i32,
                cells: (column - starts_at) as i32,
            });
        }
    }
    let wrapped = grid[row]
        .inner
        .last()
        .is_some_and(|square| square.wrapline());
    (plain, runs, wrapped)
}
impl TerminalEngine {
    /// Plain visible text, preserving printed spaces and joining wrapped rows.
    pub(crate) fn contents(&self) -> String {
        let (rows, _cols) = self.size();
        let mut output = String::new();
        let mut wrapping = false;
        for row in 0..rows {
            // Preserve explicitly printed trailing spaces (shell prompts),
            // while omitting untouched NUL cells at the end of the row.
            let used = self.terminal.grid[Line(row as i32)]
                .inner
                .iter()
                .rposition(|square| square.c() != '\0')
                .map_or(0, |index| index + 1);
            let mut line = String::new();
            for column in 0..used as u16 {
                if let Some(cell) = self.cell(row, column) {
                    line.push_str(&cell.text);
                }
            }
            if wrapping && line.is_empty() {
                output.push('\n');
            } else {
                output.push_str(&line);
            }
            wrapping = self.row_wrapped(row);
            if !wrapping {
                output.push('\n');
            }
        }
        while output.ends_with('\n') {
            output.pop();
        }
        output
    }
}
#[cfg(test)]
impl TerminalEngine {
    /// Insert plain fixture rows into Rio's native scrollback ring.
    pub(crate) fn seed_history(&mut self, lines: &[RenderLine]) {
        assert!(!self.alternate_screen());
        let (rows, cols) = self.size();
        let visible: Vec<_> = (0..rows)
            .map(|row| self.terminal.grid[Line(row as i32)].clone())
            .collect();
        let cursor = self.terminal.grid.cursor.clone();
        let offset = self.display_offset();
        self.terminal.clear_saved_history();
        let mut fixture_processor = Processor::default();

        for (text, spans, wrapped) in lines {
            assert!(spans.is_empty(), "seed_history accepts plain test rows");
            fixture_processor.advance(&mut self.terminal, b"\x1b[1;1H\x1b[0m\x1b[2K");
            fixture_processor.advance(&mut self.terminal, text.as_bytes());
            self.terminal.grid[Line(0)][Column(cols as usize - 1)].set_wrapline(*wrapped);
            self.terminal
                .grid
                .scroll_up(&(Line(0)..Line(rows as i32)), 1);
        }

        for (index, row) in visible.into_iter().enumerate() {
            self.terminal.grid[Line(index as i32)] = row;
        }
        self.terminal.grid.cursor = cursor;
        self.set_display_offset(offset);
        self.terminal.mark_fully_damaged();
        self.refresh_normal_history();
    }
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_column_terminal_keeps_its_geometry() {
        let mut engine = TerminalEngine::new(2, 1, 8);
        engine.process(b"A");
        assert_eq!(engine.size(), (2, 1));
        assert_eq!(engine.cell(0, 0).unwrap().contents(), "A");
        engine.resize(3, 1);
        assert_eq!(engine.size(), (3, 1));
    }

    #[test]
    fn wide_and_combining_text_uses_native_cell_layout() {
        let mut engine = TerminalEngine::new(2, 8, 8);
        engine.process("中e\u{301}".as_bytes());
        let wide = engine.cell(0, 0).unwrap();
        assert_eq!(wide.contents(), "中");
        assert!(wide.is_wide());
        assert!(engine.cell(0, 1).unwrap().is_wide_continuation());
        assert_eq!(engine.cell(0, 2).unwrap().contents(), "e\u{301}");
    }
    #[test]
    fn emoji_cluster_stays_in_one_wide_cell() {
        let mut engine = TerminalEngine::new(2, 8, 8);
        engine.process("👩\u{200d}💻".as_bytes());
        assert_eq!(engine.cell(0, 0).unwrap().contents(), "👩\u{200d}💻");
        assert!(engine.cell(0, 0).unwrap().is_wide());
        assert!(engine.cell(0, 1).unwrap().is_wide_continuation());
    }

    #[test]
    fn unicode_fixture_enters_native_history_without_changing_live_rows() {
        let mut engine = TerminalEngine::new(2, 8, 8);
        engine.process(b"live");
        engine.seed_history(&[("中e\u{301}".into(), Vec::new(), false)]);
        assert_eq!(engine.history_len(), 1);
        assert_eq!(
            engine.history_row(0).unwrap().cell(0).unwrap().contents(),
            "中"
        );
        assert_eq!(engine.cell(0, 0).unwrap().contents(), "l");
    }
    /// Scrolling back must replace the visible rows with the saved history:
    /// the painter gets its rows from `snapshot_rows_json`, so a stale live
    /// viewport there is exactly the "wheel does nothing" bug.
    #[test]
    fn snapshot_follows_the_display_offset_into_history() {
        let mut engine = TerminalEngine::new(3, 12, 8);
        engine.process(b"live");
        engine.seed_history(&[("old".into(), Vec::new(), false)]);
        let rows = |engine: &TerminalEngine| -> serde_json::Value {
            serde_json::from_str(&engine.snapshot_rows_json()).expect("valid JSON")
        };

        // Live bottom: the fixture stays out of view.
        assert_eq!(engine.display_offset(), 0);
        let live = rows(&engine);
        assert_eq!(live[0]["text"].as_str().unwrap().trim_end(), "live");

        // One row back: history is now row 0 and the live line moved down.
        assert!(engine.scroll_lines(1));
        assert_eq!(engine.display_offset(), 1);
        let scrolled = rows(&engine);
        assert_eq!(scrolled[0]["text"].as_str().unwrap().trim_end(), "old");
        assert_eq!(scrolled[1]["text"].as_str().unwrap().trim_end(), "live");

        // Back at the bottom the live viewport is restored.
        assert!(engine.scroll_lines(-1));
        assert_eq!(engine.display_offset(), 0);
        let live = rows(&engine);
        assert_eq!(live[0]["text"].as_str().unwrap().trim_end(), "live");
    }

    #[test]
    fn scroll_lines_clamps_to_the_scrollback_and_reports_movement() {
        let mut engine = TerminalEngine::new(2, 8, 8);
        engine.process(b"a\r\nb\r\nc\r\n");
        let history = engine.scrollback_len();
        assert!(history > 0, "output must have entered scrollback");

        // A wheel/key page larger than the history clamps to its end.
        assert!(engine.scroll_lines(history as i32 + 5));
        assert_eq!(engine.display_offset(), history);
        assert!(
            !engine.scroll_lines(5),
            "scrolling past the oldest row is a no-op"
        );

        // Likewise at the bottom: the offset never goes negative.
        assert!(engine.scroll_lines(-(history as i32 + 5)));
        assert_eq!(engine.display_offset(), 0);
        assert!(!engine.scroll_lines(-1));
        assert!(!engine.scroll_lines(0));
    }

    #[test]
    fn alternate_screen_owns_its_view_and_does_not_scroll() {
        let mut engine = TerminalEngine::new(3, 20, 8);
        engine.process(b"one\r\ntwo\r\nthree\r\nfour\r\n");
        assert!(engine.scrollback_len() > 0);

        engine.process(b"\x1b[?1049h");
        assert!(engine.alternate_screen());
        assert_eq!(engine.scrollback_len(), 0);
        assert!(!engine.scroll_lines(3));
        assert_eq!(engine.display_offset(), 0);

        // Leaving the alternate screen restores the shell's scrollback.
        engine.process(b"\x1b[?1049l");
        assert!(!engine.alternate_screen());
        assert!(engine.scrollback_len() > 0);
        assert!(engine.scroll_lines(1));
    }

    /// The bridge snapshot is JSON the Flutter painter parses; it has to stay
    /// byte-compatible with what serde_json produced for the same grid, while
    /// being written straight from the cells.
    #[test]
    fn snapshot_rows_json_matches_the_grid_contract() {
        let mut engine = TerminalEngine::new(3, 12, 8);
        // Quotes and a backslash must survive JSON escaping. (Control bytes
        // never reach the grid: rio-vt consumes them as terminal controls; the
        // escaping of control characters is covered by
        // `json_string_escaping_covers_controls_for_the_painter` below.)
        engine.process("\x1b[31mred\x1b[0m \"q\\\"\r\n中e\u{301}".as_bytes());

        let raw = engine.snapshot_rows_json();
        let rows: serde_json::Value = serde_json::from_str(&raw).expect("valid JSON");
        let rows = rows.as_array().expect("row array");
        assert_eq!(rows.len(), 3);

        // Plain text: the styled part, then the untouched cells as blanks.
        let first_text = format!("red \"q\\\"{}", " ".repeat(4));
        assert_eq!(rows[0]["text"], first_text);

        // Runs split on the style change; the leading red run keeps its fg and
        // the trailing default run continues to the end of the line.
        let runs = rows[0]["runs"].as_array().unwrap();
        assert_eq!(runs.len(), 2);
        assert_eq!(runs[0]["t"], "red");
        assert_eq!(runs[0]["c"], 3);
        assert!(!runs[0]["s"]["fg"].is_null(), "ANSI red must survive");
        assert_eq!(runs[0]["s"]["b"], false);
        assert_eq!(runs[0]["s"]["i"], false);
        assert!(runs[1]["s"]["fg"].is_null(), "SGR reset returns to default");
        assert_eq!(runs[1]["t"], format!(" \"q\\\"{}", " ".repeat(4)));
        assert_eq!(runs[1]["c"], 9);

        // A double-wide cell counts two columns but contributes one glyph; a
        // combining mark stays inside its base cell, and the rest of the row is
        // one default-style blank run.
        let second_text = format!("中e\u{301}{}", " ".repeat(9));
        assert_eq!(rows[1]["text"], second_text);
        let runs = rows[1]["runs"].as_array().unwrap();
        assert_eq!(runs.len(), 1);
        assert_eq!(runs[0]["t"], second_text);
        assert_eq!(runs[0]["c"], 12);

        // Untouched cells render as blanks, not as NUL.
        assert_eq!(rows[2]["text"].as_str().unwrap(), "            ");
        let runs = rows[2]["runs"].as_array().unwrap();
        assert_eq!(runs.len(), 1);
        assert_eq!(runs[0]["c"], 12);
    }

    /// The writer escapes the same characters serde_json does; terminal text
    /// can carry C0 controls (e.g. a BEL captured into a cell) that would make
    /// the snapshot invalid JSON if copied verbatim.
    #[test]
    fn json_string_escaping_covers_controls_for_the_painter() {
        let raw = "a\"b\\c\n\r\t\u{8}\u{c}\u{1}\u{1f}\u{7f}";
        let mut encoded = String::new();
        push_json_string(&mut encoded, raw);
        assert_eq!(
            encoded,
            "\"a\\\"b\\\\c\\n\\r\\t\\b\\f\\u0001\\u001f\u{7f}\""
        );
        let decoded: String = serde_json::from_str(&encoded).expect("valid JSON");
        assert_eq!(decoded, raw);
    }

    #[test]
    fn snapshot_rows_json_is_identical_to_the_serde_value_encoding() {
        // Reference: the old per-cell `serde_json::Value` encoding, kept to
        // pin the wire contract. Both must produce the same text/runs when
        // parsed back.
        fn reference(engine: &TerminalEngine) -> serde_json::Value {
            let (rows, cols) = engine.size();
            let mut out = Vec::new();
            for row in 0..rows {
                let mut text = String::new();
                let mut runs = Vec::new();
                let mut run_text = String::new();
                let mut run_cells = 0usize;
                let mut run_style: Option<serde_json::Value> = None;
                for col in 0..cols {
                    let cell = engine.cell(row, col);
                    if cell.as_ref().is_some_and(|c| c.is_wide_continuation()) {
                        continue;
                    }
                    let style = cell.as_ref().map(|cell| {
                        serde_json::json!({
                            "fg": match cell.fgcolor() {
                                TerminalColor::Default => serde_json::Value::Null,
                                TerminalColor::Idx(i) => serde_json::json!({"idx": i}),
                                TerminalColor::Rgb(r, g, b) => serde_json::json!({"rgb": [r, g, b]}),
                            },
                            "bg": match cell.bgcolor() {
                                TerminalColor::Default => serde_json::Value::Null,
                                TerminalColor::Idx(i) => serde_json::json!({"idx": i}),
                                TerminalColor::Rgb(r, g, b) => serde_json::json!({"rgb": [r, g, b]}),
                            },
                            "b": cell.bold(),
                            "i": cell.inverse(),
                        })
                    });
                    let contents = cell
                        .as_ref()
                        .map(|c| c.contents())
                        .unwrap_or_else(|| " ".into());
                    let cells = if cell.as_ref().is_some_and(|c| c.is_wide()) {
                        2
                    } else {
                        1
                    };
                    if run_style.as_ref() != style.as_ref() {
                        if let Some(previous) = run_style.take() {
                            runs.push(
                                serde_json::json!({"t": run_text, "c": run_cells, "s": previous}),
                            );
                        }
                        run_style = style;
                        run_text = String::new();
                        run_cells = 0;
                    }
                    run_cells += cells;
                    run_text.push_str(&contents);
                    text.push_str(&contents);
                }
                if let Some(previous) = run_style.take() {
                    runs.push(serde_json::json!({"t": run_text, "c": run_cells, "s": previous}));
                }
                out.push(serde_json::json!({"text": text, "runs": runs}));
            }
            serde_json::Value::Array(out)
        }

        let mut engine = TerminalEngine::new(4, 20, 8);
        engine.process(b"\x1b[1;34mbold blue\x1b[0m plain \x1b[7minverse\x1b[0m\r\n");
        engine.process(b"\x1b[38;2;10;20;30mtruecolor\x1b[48;5;200m both\x1b[0m\r\n");
        engine.process(b"tab\tend and trailing spaces   \r\n");

        // Styled content before any clear: pins the style encoding (bold,
        // inverse, indexed/true-colour foreground and background).
        let ours: serde_json::Value =
            serde_json::from_str(&engine.snapshot_rows_json()).expect("valid JSON");
        assert_eq!(ours, reference(&engine));

        // Clearing resets the grid to the default style; check that separately
        // so the clear path cannot hide a style-encoding mismatch.
        engine.process(b"\x1b[2J\x1b[1;1Hmoved");
        let ours: serde_json::Value =
            serde_json::from_str(&engine.snapshot_rows_json()).expect("valid JSON");
        assert_eq!(ours, reference(&engine));
    }
}

impl TerminalEngine {
    /// Read text without allocating per-cell strings or reconstructing styles.
    /// Find and clipboard extraction need text, not display runs.
    pub(crate) fn text_line_at_abs(&self, index: usize) -> Option<(String, bool)> {
        let history = if self.alternate_screen() {
            0
        } else {
            self.history_len()
        };
        let (rows, columns) = self.size();
        if index >= history + rows as usize {
            return None;
        }
        let row = Line(index as i32 - history as i32);
        let grid = &self.terminal.grid;
        let mut text = String::with_capacity(columns as usize);
        for (column, square) in grid[row].inner.iter().enumerate() {
            if square.is_spacer() || square.is_leading_spacer() {
                continue;
            }
            text.extend(grid.cell_text(Pos::new(row, Column(column))).map(|ch| {
                if ch == '\0' {
                    ' '
                } else {
                    ch
                }
            }));
        }
        Some((
            text,
            grid[row]
                .inner
                .last()
                .is_some_and(|square| square.wrapline()),
        ))
    }
}

/// Append `value` as a JSON string literal (quotes included).
///
/// The bridge's screen hot path writes its JSON straight into a `String`
/// instead of building a `serde_json::Value` tree. Only the characters JSON
/// requires are escaped, so ordinary terminal text (including UTF-8 and
/// zero-width joiners) is copied through unchanged.
pub(crate) fn push_json_string(out: &mut String, value: &str) {
    const HEX: [char; 16] = [
        '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
    ];
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            ch if (ch as u32) < 0x20 => {
                let code = ch as u32;
                out.push_str("\\u00");
                out.push(HEX[((code >> 4) & 0xf) as usize]);
                out.push(HEX[(code & 0xf) as usize]);
            }
            ch => out.push(ch),
        }
    }
    out.push('"');
}

/// The style fields the renderer needs, as a cheap comparable value.
#[derive(Clone, Copy, PartialEq, Eq)]
struct RunStyle {
    fg: TerminalColor,
    bg: TerminalColor,
    bold: bool,
    inverse: bool,
}

fn run_style(grid: &Grid<Square>, square: &Square) -> RunStyle {
    let style = grid.style_of(square);
    RunStyle {
        fg: color(style.fg),
        bg: color(style.bg),
        bold: style.flags.contains(StyleFlags::BOLD),
        inverse: style.flags.contains(StyleFlags::INVERSE),
    }
}

fn push_run(out: &mut String, text: &str, cells: usize, style: RunStyle) {
    use std::fmt::Write as _;
    out.push_str("{\"t\":");
    push_json_string(out, text);
    let _ = write!(out, ",\"c\":{cells},\"s\":{{\"fg\":");
    push_color(out, style.fg);
    out.push_str(",\"bg\":");
    push_color(out, style.bg);
    out.push_str(",\"b\":");
    out.push_str(if style.bold { "true" } else { "false" });
    out.push_str(",\"i\":");
    out.push_str(if style.inverse { "true" } else { "false" });
    out.push_str("}}");
}

fn push_color(out: &mut String, color: TerminalColor) {
    use std::fmt::Write as _;
    match color {
        TerminalColor::Default => out.push_str("null"),
        TerminalColor::Idx(index) => {
            let _ = write!(out, "{{\"idx\":{index}}}");
        }
        TerminalColor::Rgb(r, g, b) => {
            let _ = write!(out, "{{\"rgb\":[{r},{g},{b}]}}");
        }
    }
}

impl TerminalEngine {
    /// The visible screen as the painter's JSON row array: one object per row
    /// carrying the plain `text` and the minimal list of styled `runs`.
    ///
    /// This is the terminal's per-frame payload, so it writes JSON directly
    /// from the grid rather than materialising a `serde_json::Value` tree: the
    /// obvious implementation allocates a style map and a cell `String` per
    /// cell (a maximised 200x60 screen is 12,000 cells) and does that work
    /// while the engine lock is held, which delays the pump thread feeding the
    /// PTY — i.e. it shows up as input latency. Here each row only allocates
    /// the JSON output itself; the row and run text buffers are reused.
    pub(crate) fn snapshot_rows_json(&self) -> String {
        let (rows, columns) = self.size();
        let grid = &self.terminal.grid;
        // When the user scrolled back, viewport row 0 is not grid line 0 but
        // `history_size - display_offset` lines above it: rio-vt addresses
        // scrollback with negative `Line`s, which is exactly what the painter
        // needs to show history instead of the live screen. `display_offset`
        // is clamped to the scrollback (and is 0 on the alternate screen), so
        // every line index below stays inside the grid.
        let offset = self.display_offset() as i32;
        let mut out = String::with_capacity(
            (rows as usize)
                .saturating_mul(columns as usize)
                .saturating_mul(3)
                .saturating_add(256),
        );
        let mut row_text = String::with_capacity(columns as usize * 4);
        let mut run_text = String::with_capacity(columns as usize * 4);
        out.push('[');
        for row in 0..rows {
            if row > 0 {
                out.push(',');
            }
            let line = Line(row as i32 - offset);
            let squares = &grid[line].inner;

            // The plain row text is what search, copy and the native tests read;
            // the runs below repeat it with styling. Both passes share the grid
            // walk, so each still only copies characters once.
            row_text.clear();
            for (column, square) in squares.iter().enumerate() {
                if square.is_spacer() || square.is_leading_spacer() {
                    continue;
                }
                row_text.extend(
                    grid.cell_text(Pos::new(line, Column(column)))
                        .map(plain_char),
                );
            }
            out.push_str("{\"text\":");
            push_json_string(&mut out, &row_text);
            out.push_str(",\"runs\":[");

            let mut run_cells = 0usize;
            let mut run_index = 0usize;
            let mut active_style: Option<RunStyle> = None;
            for (column, square) in squares.iter().enumerate() {
                if square.is_spacer() || square.is_leading_spacer() {
                    continue;
                }
                let style = run_style(grid, square);
                if active_style != Some(style) {
                    if let Some(previous) = active_style.take() {
                        if run_index > 0 {
                            out.push(',');
                        }
                        push_run(&mut out, &run_text, run_cells, previous);
                        run_index += 1;
                    }
                    run_text.clear();
                    active_style = Some(style);
                    run_cells = 0;
                }
                run_cells += if square.is_wide() { 2 } else { 1 };
                run_text.extend(
                    grid.cell_text(Pos::new(line, Column(column)))
                        .map(plain_char),
                );
            }
            if let Some(previous) = active_style {
                if run_index > 0 {
                    out.push(',');
                }
                push_run(&mut out, &run_text, run_cells, previous);
            }
            out.push_str("]}");
        }
        out.push(']');
        out
    }
}

/// Untouched grid cells hold NUL; the renderer shows them as blanks.
#[inline]
fn plain_char(ch: char) -> char {
    if ch == '\0' {
        ' '
    } else {
        ch
    }
}
