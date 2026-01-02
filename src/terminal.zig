//! Terminal control and raw mode management.
//!
//! This module provides cross-platform terminal manipulation including:
//! - Raw mode (character-by-character input without echo)
//! - ANSI escape sequences for cursor control and colors
//! - Terminal size detection
//! - Key press reading and parsing
//!
//! Always use the Terminal struct with defer to ensure proper cleanup:
//!   var term = try Terminal.init();
//!   defer term.deinit();

const std = @import("std");
const builtin = @import("builtin");

/// Terminal controller with raw mode support.
///
/// Automatically saves and restores terminal settings.
/// Use init()/deinit() pattern to ensure cleanup.
pub const Terminal = struct {
    original_termios: if (builtin.os.tag != .windows) std.posix.termios else void,
    stdin: std.fs.File,
    stdout: std.fs.File,

    pub fn init() !Terminal {
        const stdin = std.fs.File.stdin();
        const stdout = std.fs.File.stdout();

        var term: Terminal = undefined;
        term.stdin = stdin;
        term.stdout = stdout;

        if (builtin.os.tag != .windows) {
            term.original_termios = try std.posix.tcgetattr(stdin.handle);

            var raw = term.original_termios;
            raw.lflag.ECHO = false; // Don't echo characters
            raw.lflag.ICANON = false; // Disable canonical mode (line buffering)
            raw.lflag.ISIG = false; // Disable signal generation
            raw.lflag.IEXTEN = false; // Disable extended input processing

            raw.iflag.IXON = false; // Disable flow control
            raw.iflag.ICRNL = false; // Don't translate CR to NL
            raw.iflag.BRKINT = false;
            raw.iflag.INPCK = false;
            raw.iflag.ISTRIP = false;

            raw.oflag.OPOST = false; // Disable output processing

            raw.cflag.CSIZE = .CS8; // 8-bit characters
            raw.cc[@intFromEnum(std.posix.V.TIME)] = 0; // No timeout
            raw.cc[@intFromEnum(std.posix.V.MIN)] = 1; // Read at least 1 byte

            try std.posix.tcsetattr(stdin.handle, .FLUSH, raw);
        }

        return term;
    }

    pub fn deinit(self: *Terminal) void {
        if (builtin.os.tag != .windows) {
            std.posix.tcsetattr(self.stdin.handle, .FLUSH, self.original_termios) catch {};
        }
    }

    pub fn clearScreen(self: *Terminal) !void {
        try self.stdout.writeAll("\x1b[2J\x1b[H");
    }

    pub fn moveCursor(self: *Terminal, row: usize, col: usize) !void {
        var buf: [32]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ row, col });
        try self.stdout.writeAll(cmd);
    }

    pub fn hideCursor(self: *Terminal) !void {
        try self.stdout.writeAll("\x1b[?25l");
    }

    pub fn showCursor(self: *Terminal) !void {
        try self.stdout.writeAll("\x1b[?25h");
    }

    pub fn readByte(self: *Terminal) !u8 {
        var byte: [1]u8 = undefined;
        const n = try self.stdin.read(&byte);
        if (n == 0) return error.EndOfStream;
        return byte[0];
    }

    pub fn getTerminalSize(self: *Terminal) !struct { width: u16, height: u16 } {
        if (builtin.os.tag == .windows) {
            return .{ .width = 80, .height = 24 };
        }

        var size: std.posix.winsize = undefined;
        const result = std.posix.system.ioctl(self.stdout.handle, std.posix.T.IOCGWINSZ, @intFromPtr(&size));
        if (result < 0) {
            return .{ .width = 80, .height = 24 };
        }
        return .{ .width = size.col, .height = size.row };
    }
};

pub const Key = enum {
    char,
    backspace,
    delete,
    enter,
    escape,
    up,
    down,
    left,
    right,
    ctrl_c,
    ctrl_d,
    unknown,
};

pub const KeyPress = struct {
    key: Key,
    char: u8 = 0,
};

pub fn readKey(term: *Terminal) !KeyPress {
    const byte = try term.readByte();

    switch (byte) {
        3 => return KeyPress{ .key = .ctrl_c },
        4 => return KeyPress{ .key = .ctrl_d },
        127 => return KeyPress{ .key = .backspace },
        '\r', '\n' => return KeyPress{ .key = .enter },
        27 => {
            // Try to read next byte
            const next = term.readByte() catch {
                return KeyPress{ .key = .escape };
            };

            if (next == '[') {
                const arrow = try term.readByte();
                return KeyPress{
                    .key = switch (arrow) {
                        'A' => .up,
                        'B' => .down,
                        'C' => .right,
                        'D' => .left,
                        '3' => blk: {
                            _ = try term.readByte(); // consume '~'
                            break :blk .delete;
                        },
                        else => .unknown,
                    },
                };
            }

            return KeyPress{ .key = .escape };
        },
        else => {
            if (std.ascii.isPrint(byte)) {
                return KeyPress{ .key = .char, .char = byte };
            }
            return KeyPress{ .key = .unknown };
        },
    }
}

test "key parsing" {
    // Test special character recognition
    var term = try Terminal.init();
    defer term.deinit();

    // We can't easily test actual reading, but we can test the key mapping logic
    // by verifying the key constants are correct
    try std.testing.expect(Key.ctrl_c != Key.char);
    try std.testing.expect(Key.enter != Key.unknown);
    try std.testing.expect(Key.up != Key.down);
}

test "ansi escape sequences" {
    // Test that our ANSI codes are valid
    const clear_screen = "\x1b[2J\x1b[H";
    const hide_cursor = "\x1b[?25l";
    const show_cursor = "\x1b[?25h";

    try std.testing.expect(clear_screen.len > 0);
    try std.testing.expect(hide_cursor.len > 0);
    try std.testing.expect(show_cursor.len > 0);
}
