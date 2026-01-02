//! Interactive terminal UI for fuzzy file finding.
//!
//! This module implements the main user interface loop with:
//! - Real-time fuzzy matching as you type
//! - Keyboard navigation (arrows, enter, escape)
//! - Scrolling for long result lists
//! - Visual highlighting of selected item
//!
//! Uses Zig 0.16's buffered writer interface for efficient rendering.

const std = @import("std");
const fuzzy = @import("fuzzy.zig");
const terminal = @import("terminal.zig");

/// Interactive UI state and event loop.
///
/// Manages user input, fuzzy matching, and terminal rendering.
/// Call init() to create and run() to start the interactive loop.
pub const UI = struct {
    allocator: std.mem.Allocator,
    term: terminal.Terminal,
    files: []const []const u8,
    query: std.ArrayList(u8),
    matches: []fuzzy.MatchResult,
    selected_index: usize,
    scroll_offset: usize,
    write_buffer: [4096]u8,
    spinner_state: u8,

    const spinner_chars = [_]u8{ '|', '/', '-', '\\' };

    // ANSI color codes
    const COLOR_RESET = "\x1b[0m";
    const COLOR_CYAN = "\x1b[36m";
    const COLOR_BRIGHT_WHITE = "\x1b[97m";
    const COLOR_YELLOW = "\x1b[33m";
    const COLOR_DIM = "\x1b[2m";
    const COLOR_GREEN = "\x1b[32m";
    const COLOR_REVERSE = "\x1b[7m";

    pub fn init(allocator: std.mem.Allocator, files: []const []const u8) !UI {
        var term = try terminal.Terminal.init();
        errdefer term.deinit();

        const query: std.ArrayList(u8) = .empty;

        const matches = try fuzzy.filterFiles(allocator, files, "");

        return UI{
            .allocator = allocator,
            .term = term,
            .files = files,
            .query = query,
            .matches = matches,
            .selected_index = 0,
            .scroll_offset = 0,
            .write_buffer = undefined,
            .spinner_state = 0,
        };
    }

    pub fn deinit(self: *UI) void {
        self.query.deinit(self.allocator);
        self.allocator.free(self.matches);
        self.term.deinit();
    }

    fn advanceSpinner(self: *UI) void {
        self.spinner_state = (self.spinner_state + 1) % @as(u8, spinner_chars.len);
    }

    fn getSpinnerChar(self: *UI) u8 {
        return spinner_chars[self.spinner_state];
    }

    fn openWithEditor(self: *UI, file_path: []const u8) !void {
        const editor = std.posix.getenv("EDITOR") orelse {
            // No EDITOR set, just print the path and exit
            try self.term.clearScreen();
            try self.term.moveCursor(1, 1);
            try self.term.showCursor();
            std.debug.print("{s}\n", .{file_path});
            std.process.exit(0);
        };

        // Restore terminal before launching editor
        try self.term.clearScreen();
        try self.term.moveCursor(1, 1);
        try self.term.showCursor();
        self.term.deinit();

        // Launch editor
        var child = std.process.Child.init(&.{ editor, file_path }, self.allocator);
        child.stdin_behavior = .Inherit;
        child.stdout_behavior = .Inherit;
        child.stderr_behavior = .Inherit;

        _ = child.spawnAndWait() catch |err| {
            // Editor failed, print error and file path
            std.debug.print("Failed to launch editor '{s}': {}\nFile: {s}\n", .{ editor, err, file_path });
            std.process.exit(1);
        };

        // Reinitialize terminal after editor closes
        self.term = terminal.Terminal.init() catch |err| {
            std.debug.print("Failed to restore terminal: {}\n", .{err});
            std.process.exit(1);
        };

        // Clear and redraw
        try self.term.clearScreen();
    }

    pub fn updateMatches(self: *UI) !void {
        self.allocator.free(self.matches);
        self.matches = try fuzzy.filterFiles(self.allocator, self.files, self.query.items);

        if (self.selected_index >= self.matches.len and self.matches.len > 0) {
            self.selected_index = self.matches.len - 1;
        } else if (self.matches.len == 0) {
            self.selected_index = 0;
        }
        self.scroll_offset = 0;
    }

    pub fn render(self: *UI) !void {
        try self.term.clearScreen();
        try self.term.hideCursor();

        const size = try self.term.getTerminalSize();
        const height = size.height;

        try self.term.moveCursor(1, 1);
        var writer = self.term.stdout.writer(&self.write_buffer);
        const spinner_char = self.getSpinnerChar();
        try writer.interface.print("{s}{c}{s} {s}{s}{s}", .{ COLOR_CYAN, spinner_char, COLOR_RESET, COLOR_BRIGHT_WHITE, self.query.items, COLOR_RESET });
        try writer.interface.flush();

        try self.term.moveCursor(2, 1);
        try writer.interface.print("{s}Matches: {s}{d}{s}/{s}{d}{s}", .{ COLOR_DIM, COLOR_YELLOW, self.matches.len, COLOR_RESET, COLOR_DIM, self.files.len, COLOR_RESET });
        try writer.interface.flush();

        const visible_lines = if (height > 3) height - 3 else 0;
        const max_matches = @min(self.matches.len, visible_lines);

        if (self.selected_index < self.scroll_offset) {
            self.scroll_offset = self.selected_index;
        } else if (self.selected_index >= self.scroll_offset + max_matches) {
            self.scroll_offset = self.selected_index - max_matches + 1;
        }

        for (0..max_matches) |i| {
            const match_idx = i + self.scroll_offset;
            if (match_idx >= self.matches.len) break;

            const match = self.matches[match_idx];
            const row = i + 3;

            try self.term.moveCursor(row, 1);

            const max_path_len = if (size.width > 10) size.width - 8 else 1;
            const display_path = if (match.path.len > max_path_len)
                match.path[0..max_path_len]
            else
                match.path;

            if (match_idx == self.selected_index) {
                try writer.interface.print("  {s}{s}{s}{s}", .{ COLOR_GREEN, COLOR_REVERSE, display_path, COLOR_RESET });
            } else {
                try writer.interface.print("  {s}", .{display_path});
            }
            try writer.interface.flush();
        }

        try self.term.moveCursor(1, @as(usize, @intCast(self.query.items.len)) + 3);
        try self.term.showCursor();
    }

    pub fn run(self: *UI) !?[]const u8 {
        try self.render();

        while (true) {
            const key_press = try terminal.readKey(&self.term);

            switch (key_press.key) {
                .char => {
                    try self.query.append(self.allocator, key_press.char);
                    self.advanceSpinner();
                    try self.updateMatches();
                    try self.render();
                },
                .backspace => {
                    if (self.query.items.len > 0) {
                        _ = self.query.pop();
                        self.advanceSpinner();
                        try self.updateMatches();
                        try self.render();
                    }
                },
                .up => {
                    if (self.selected_index > 0) {
                        self.selected_index -= 1;
                        try self.render();
                    }
                },
                .down => {
                    if (self.selected_index + 1 < self.matches.len) {
                        self.selected_index += 1;
                        try self.render();
                    }
                },
                .enter => {
                    if (self.matches.len > 0) {
                        const selected = self.matches[self.selected_index].path;
                        try self.openWithEditor(selected);
                        try self.render(); // Refresh UI after editor closes
                    }
                },
                .ctrl_c, .escape => {
                    return null;
                },
                else => {},
            }
        }
    }
};
