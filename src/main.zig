//! umn - Interactive file finder with fuzzy matching
//!
//! Usage:
//!   umn [directory]       # Interactive search in directory (default: current)
//!   umn -f <query>        # Filter mode: read stdin, output matches

const std = @import("std");
const fuzzy = @import("fuzzy.zig");
const ui = @import("ui.zig");

pub const SharedFiles = struct {
    mutex: std.Io.Mutex = .init,
    list: std.ArrayList([]const u8) = .empty,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

const CollectorArgs = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    shared: *SharedFiles,
};

fn collectorThread(args: CollectorArgs) void {
    collectFiles(args.allocator, args.io, args.path, args.shared) catch {};
    args.shared.done.store(true, .release);
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    var args_iter = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args_iter.deinit();

    var args_list: std.ArrayList([]const u8) = .empty;
    defer args_list.deinit(allocator);
    while (args_iter.next()) |arg| {
        try args_list.append(allocator, arg);
    }
    const args = args_list.items;

    if (args.len > 2 and (std.mem.eql(u8, args[1], "--filter") or std.mem.eql(u8, args[1], "-f"))) {
        try filterMode(allocator, io, args[2]);
        return;
    }

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = if (args.len > 1) blk: {
        if (args[1].len > 0 and args[1][0] == '~') {
            const home = init.environ_map.get("HOME") orelse break :blk args[1];
            if (args[1].len == 1) {
                break :blk home;
            } else if (args[1].len > 1 and args[1][1] == '/') {
                const rest = args[1][2..];
                const expanded = try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ home, rest });
                break :blk expanded;
            }
        }
        break :blk args[1];
    } else ".";

    var shared = SharedFiles{};
    defer {
        for (shared.list.items) |f| allocator.free(f);
        shared.list.deinit(allocator);
    }

    const thread = try std.Thread.spawn(.{}, collectorThread, .{CollectorArgs{
        .allocator = allocator,
        .io = io,
        .path = path,
        .shared = &shared,
    }});
    defer thread.join();

    var fuzzy_ui = try ui.UI.init(allocator, io, init.environ_map, &shared);
    defer fuzzy_ui.deinit();

    const selected = try fuzzy_ui.run();

    try fuzzy_ui.term.clearScreen();
    try fuzzy_ui.term.moveCursor(1, 1);
    try fuzzy_ui.term.showCursor();

    if (selected) |file| {
        var buf: [4096]u8 = undefined;
        var writer = std.Io.File.stdout().writer(io, &buf);
        try writer.interface.print("{s}\n", .{file});
        try writer.interface.flush();
    }
}

fn collectFiles(allocator: std.mem.Allocator, io: std.Io, path: []const u8, shared: *SharedFiles) !void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| {
        if (err == error.AccessDenied) return;
        return err;
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        const full_path = try std.fs.path.join(allocator, &.{ path, entry.name });

        switch (entry.kind) {
            .file => {
                shared.mutex.lockUncancelable(io);
                const result = shared.list.append(allocator, full_path);
                shared.mutex.unlock(io);
                result catch allocator.free(full_path);
            },
            .directory => {
                if (entry.name[0] == '.' or
                    std.mem.eql(u8, entry.name, "node_modules") or
                    std.mem.eql(u8, entry.name, "target") or
                    std.mem.eql(u8, entry.name, "zig-cache") or
                    std.mem.eql(u8, entry.name, "zig-out"))
                {
                    allocator.free(full_path);
                    continue;
                }
                collectFiles(allocator, io, full_path, shared) catch {};
                allocator.free(full_path);
            },
            else => allocator.free(full_path),
        }
    }
}

fn filterMode(allocator: std.mem.Allocator, io: std.Io, query: []const u8) !void {
    const stdin = std.Io.File.stdin();

    var files: std.ArrayList([]const u8) = .empty;
    defer {
        for (files.items) |file| allocator.free(file);
        files.deinit(allocator);
    }

    var buf_list: std.ArrayList(u8) = .empty;
    defer buf_list.deinit(allocator);

    var read_buf: [8192]u8 = undefined;
    var tmp: [8192]u8 = undefined;
    var reader = stdin.reader(io, &read_buf);
    while (true) {
        const n = try reader.interface.readSliceShort(&tmp);
        if (n == 0) break;
        try buf_list.appendSlice(allocator, tmp[0..n]);
    }

    var it = std.mem.splitScalar(u8, buf_list.items, '\n');
    while (it.next()) |line_raw| {
        var line = line_raw;
        if (line.len > 0 and line[line.len - 1] == '\r') {
            line = line[0 .. line.len - 1];
        }
        if (line.len == 0) continue;
        const owned = try allocator.dupe(u8, line);
        try files.append(allocator, owned);
    }

    const matches = try fuzzy.filterFiles(allocator, files.items, query);
    defer allocator.free(matches);

    var write_buf: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &write_buf);
    for (matches) |match| {
        try writer.interface.print("{s}\n", .{match.path});
    }
    try writer.interface.flush();
}

test "file exclusion patterns" {
    const excluded_names = [_][]const u8{ ".hidden", "node_modules", "target", "zig-cache", "zig-out" };
    for (excluded_names) |name| {
        const should_exclude = name[0] == '.' or
            std.mem.eql(u8, name, "node_modules") or
            std.mem.eql(u8, name, "target") or
            std.mem.eql(u8, name, "zig-cache") or
            std.mem.eql(u8, name, "zig-out");
        try std.testing.expect(should_exclude);
    }

    const normal_names = [_][]const u8{ "src", "docs", "examples", "bin" };
    for (normal_names) |name| {
        const should_exclude = name[0] == '.' or
            std.mem.eql(u8, name, "node_modules") or
            std.mem.eql(u8, name, "target") or
            std.mem.eql(u8, name, "zig-cache") or
            std.mem.eql(u8, name, "zig-out");
        try std.testing.expect(!should_exclude);
    }
}

test "tilde expansion logic" {
    const test_cases = [_]struct { input: []const u8, should_expand: bool }{
        .{ .input = "~", .should_expand = true },
        .{ .input = "~/projects", .should_expand = true },
        .{ .input = "/absolute/path", .should_expand = false },
        .{ .input = "relative/path", .should_expand = false },
        .{ .input = "~user", .should_expand = false },
    };
    for (test_cases) |case| {
        const should_expand = case.input.len > 0 and case.input[0] == '~' and
            (case.input.len == 1 or case.input[1] == '/');
        try std.testing.expect(should_expand == case.should_expand);
    }
}
