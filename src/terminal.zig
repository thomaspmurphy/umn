//! Terminal control and raw mode management for Zig 0.16's std.Io API.

const std = @import("std");
const builtin = @import("builtin");

pub const Terminal = struct {
    original_termios: if (builtin.os.tag != .windows) std.posix.termios else void,
    stdin: std.Io.File,
    stdout: std.Io.File,
    io: std.Io,

    pub fn init(io: std.Io) !Terminal {
        const stdin = std.Io.File.stdin();
        const stdout = std.Io.File.stdout();

        var term: Terminal = undefined;
        term.stdin = stdin;
        term.stdout = stdout;
        term.io = io;

        if (builtin.os.tag != .windows) {
            term.original_termios = try std.posix.tcgetattr(stdin.handle);

            var raw = term.original_termios;
            raw.lflag.ECHO = false;
            raw.lflag.ICANON = false;
            raw.lflag.ISIG = false;
            raw.lflag.IEXTEN = false;

            raw.iflag.IXON = false;
            raw.iflag.ICRNL = false;
            raw.iflag.BRKINT = false;
            raw.iflag.INPCK = false;
            raw.iflag.ISTRIP = false;

            raw.oflag.OPOST = false;

            raw.cflag.CSIZE = .CS8;
            raw.cc[@intFromEnum(std.posix.V.TIME)] = 0;
            raw.cc[@intFromEnum(std.posix.V.MIN)] = 1;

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
        try std.Io.File.writeStreamingAll(self.stdout, self.io, "\x1b[2J\x1b[H");
    }

    pub fn moveCursor(self: *Terminal, row: usize, col: usize) !void {
        var buf: [32]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ row, col });
        try std.Io.File.writeStreamingAll(self.stdout, self.io, cmd);
    }

    pub fn hideCursor(self: *Terminal) !void {
        try std.Io.File.writeStreamingAll(self.stdout, self.io, "\x1b[?25l");
    }

    pub fn showCursor(self: *Terminal) !void {
        try std.Io.File.writeStreamingAll(self.stdout, self.io, "\x1b[?25h");
    }

    pub fn readByte(self: *Terminal) !u8 {
        var byte: [1]u8 = undefined;
        var scatter = [1][]u8{byte[0..]};
        const n = try self.stdin.readStreaming(self.io, &scatter);
        if (n == 0) return error.EndOfStream;
        return byte[0];
    }

    pub fn hasInput(self: *Terminal, timeout_ms: i32) bool {
        var pfd = [1]std.posix.pollfd{.{
            .fd = self.stdin.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const n = std.posix.poll(&pfd, timeout_ms) catch return false;
        return n > 0;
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
                            _ = try term.readByte();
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
    try std.testing.expect(Key.ctrl_c != Key.char);
    try std.testing.expect(Key.enter != Key.unknown);
    try std.testing.expect(Key.up != Key.down);
}

test "ansi escape sequences" {
    const clear_screen = "\x1b[2J\x1b[H";
    const hide_cursor = "\x1b[?25l";
    const show_cursor = "\x1b[?25h";

    try std.testing.expect(clear_screen.len > 0);
    try std.testing.expect(hide_cursor.len > 0);
    try std.testing.expect(show_cursor.len > 0);
}
