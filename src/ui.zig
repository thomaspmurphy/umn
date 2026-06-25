//! Interactive terminal UI for fuzzy file finding.

const std = @import("std");
const fuzzy = @import("fuzzy.zig");
const terminal = @import("terminal.zig");
const main = @import("main.zig");

pub const UI = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
    term: terminal.Terminal,
    shared: *main.SharedFiles,
    query: std.ArrayList(u8),
    matches: []fuzzy.MatchResult,
    total_files: usize,
    selected_index: usize,
    scroll_offset: usize,
    write_buffer: [4096]u8,
    spinner_state: u8,

    const spinner_chars = [_]u8{ '|', '/', '-', '\\' };

    const COLOR_RESET = "\x1b[0m";
    const COLOR_CYAN = "\x1b[36m";
    const COLOR_BRIGHT_WHITE = "\x1b[97m";
    const COLOR_YELLOW = "\x1b[33m";
    const COLOR_DIM = "\x1b[2m";
    const COLOR_GREEN = "\x1b[32m";
    const COLOR_REVERSE = "\x1b[7m";

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        environ_map: *const std.process.Environ.Map,
        shared: *main.SharedFiles,
    ) !UI {
        var term = try terminal.Terminal.init(io);
        errdefer term.deinit();

        return UI{
            .allocator = allocator,
            .io = io,
            .environ_map = environ_map,
            .term = term,
            .shared = shared,
            .query = .empty,
            .matches = &.{},
            .total_files = 0,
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
        const editor = self.environ_map.get("EDITOR") orelse {
            try self.term.clearScreen();
            try self.term.moveCursor(1, 1);
            try self.term.showCursor();
            std.debug.print("{s}\n", .{file_path});
            std.process.exit(0);
        };

        try self.term.clearScreen();
        try self.term.moveCursor(1, 1);
        try self.term.showCursor();
        self.term.deinit();

        var child = std.process.spawn(self.io, .{
            .argv = &.{ editor, file_path },
            .stdin = .inherit,
            .stdout = .inherit,
            .stderr = .inherit,
        }) catch |err| {
            std.debug.print("Failed to launch editor '{s}': {}\nFile: {s}\n", .{ editor, err, file_path });
            std.process.exit(1);
        };

        _ = child.wait(self.io) catch |err| {
            std.debug.print("Editor '{s}' failed: {}\n", .{ editor, err });
            std.process.exit(1);
        };

        self.term = terminal.Terminal.init(self.io) catch |err| {
            std.debug.print("Failed to restore terminal: {}\n", .{err});
            std.process.exit(1);
        };

        try self.term.clearScreen();
    }

    pub fn updateMatches(self: *UI) !void {
        // Snapshot the file list under the lock so the collector thread
        // can keep appending without racing against the fuzzy filter.
        self.shared.mutex.lockUncancelable(self.io);
        const snapshot = try self.allocator.dupe([]const u8, self.shared.list.items);
        self.total_files = snapshot.len;
        self.shared.mutex.unlock(self.io);
        defer self.allocator.free(snapshot);

        self.allocator.free(self.matches);
        self.matches = try fuzzy.filterFiles(self.allocator, snapshot, self.query.items);

        if (self.selected_index >= self.matches.len and self.matches.len > 0) {
            self.selected_index = self.matches.len - 1;
        } else if (self.matches.len == 0) {
            self.selected_index = 0;
        }
    }

    pub fn render(self: *UI) !void {
        try self.term.clearScreen();
        try self.term.hideCursor();

        const size = try self.term.getTerminalSize();
        const height = size.height;

        const collecting = !self.shared.done.load(.acquire);
        const spinner_char = if (collecting) self.getSpinnerChar() else ' ';

        try self.term.moveCursor(1, 1);
        var writer = self.term.stdout.writer(self.io, &self.write_buffer);
        try writer.interface.print("{s}{c}{s} {s}{s}{s}", .{ COLOR_CYAN, spinner_char, COLOR_RESET, COLOR_BRIGHT_WHITE, self.query.items, COLOR_RESET });
        try writer.interface.flush();

        try self.term.moveCursor(2, 1);
        try writer.interface.print("{s}{d} matches / {d} files{s}", .{ COLOR_DIM, self.matches.len, self.total_files, COLOR_RESET });
        try writer.interface.flush();

        const visible_lines = if (height > 3) height - 3 else 0;
        const max_matches = @min(self.matches.len, visible_lines);

        if (self.selected_index < self.scroll_offset) {
            self.scroll_offset = self.selected_index;
        } else if (max_matches > 0 and self.selected_index >= self.scroll_offset + max_matches) {
            self.scroll_offset = self.selected_index - max_matches + 1;
        }

        for (0..max_matches) |i| {
            const match_idx = i + self.scroll_offset;
            if (match_idx >= self.matches.len) break;

            const match = self.matches[match_idx];
            const row = i + 3;

            try self.term.moveCursor(row, 1);

            const max_path_len = if (size.width > 4) size.width - 4 else 1;
            const display_path = if (match.path.len > max_path_len)
                match.path[0..max_path_len]
            else
                match.path;

            if (match_idx == self.selected_index) {
                try writer.interface.print("{s}>{s} {s}{s}{s}", .{ COLOR_GREEN, COLOR_RESET, COLOR_REVERSE, display_path, COLOR_RESET });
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

        var last_file_count: usize = 0;

        while (true) {
            // Refresh display when the collector has added new files.
            {
                self.shared.mutex.lockUncancelable(self.io);
                const current_count = self.shared.list.items.len;
                self.shared.mutex.unlock(self.io);

                if (current_count != last_file_count) {
                    last_file_count = current_count;
                    self.advanceSpinner();
                    try self.updateMatches();
                    try self.render();
                }
            }

            // Wait up to 50ms for a keypress; loop back to check for new
            // files if nothing arrives.
            if (!self.term.hasInput(50)) continue;

            const key_press = try terminal.readKey(&self.term);

            switch (key_press.key) {
                .char => {
                    try self.query.append(self.allocator, key_press.char);
                    self.advanceSpinner();
                    self.scroll_offset = 0;
                    try self.updateMatches();
                    try self.render();
                },
                .backspace => {
                    if (self.query.items.len > 0) {
                        _ = self.query.pop();
                        self.advanceSpinner();
                        self.scroll_offset = 0;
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
                        try self.render();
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
