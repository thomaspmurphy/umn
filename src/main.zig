//! umn - Interactive file finder with fuzzy matching
//!
//! This is the main entry point for the umn application.
//! It demonstrates Zig 0.16's new std.Io interface with buffered writers.
//!
//! Usage:
//!   umn [directory]       # Interactive search in directory (default: current)
//!   umn -f <query>        # Filter mode: read stdin, output matches

const std = @import("std");
const fuzzy = @import("fuzzy.zig");
const ui = @import("ui.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    // Check for filter-only mode (like fzf -f)
    if (args.len > 2 and (std.mem.eql(u8, args[1], "--filter") or std.mem.eql(u8, args[1], "-f"))) {
        try filterMode(allocator, args[2]);
        return;
    }

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = if (args.len > 1) blk: {
        if (args[1].len > 0 and args[1][0] == '~') {
            const home = std.posix.getenv("HOME") orelse break :blk args[1];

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

    var files: std.ArrayList([]const u8) = .empty;
    defer {
        for (files.items) |file| {
            allocator.free(file);
        }
        files.deinit(allocator);
    }

    collectFiles(allocator, path, &files) catch |err| {
        std.debug.print("Error reading directory '{s}': {}\n", .{ path, err });
        return err;
    };

    if (files.items.len == 0) {
        std.debug.print("No files found in {s}\n", .{path});
        return;
    }

    var fuzzy_ui = try ui.UI.init(allocator, files.items);
    defer fuzzy_ui.deinit();

    const selected = try fuzzy_ui.run();

    try fuzzy_ui.term.clearScreen();
    try fuzzy_ui.term.moveCursor(1, 1);
    try fuzzy_ui.term.showCursor();

    if (selected) |file| {
        var buf: [4096]u8 = undefined;
        var writer = std.fs.File.stdout().writer(&buf);
        try writer.interface.print("{s}\n", .{file});
        try writer.interface.flush();
    }
}

/// Recursively collect all files from a directory tree.
///
/// This function performs a depth-first traversal of the directory tree,
/// collecting all file paths. It automatically skips:
/// - Hidden directories (starting with '.')
/// - Common build artifacts (node_modules, target, zig-cache, zig-out)
/// - Directories without read permissions
///
/// Memory for each path is allocated and must be freed by the caller.
///
/// Arguments:
///   allocator: Memory allocator for path strings
///   path: Starting directory path
///   files: ArrayList to append found file paths to
///
/// Returns: Error if directory cannot be opened or memory allocation fails
fn collectFiles(allocator: std.mem.Allocator, path: []const u8, files: *std.ArrayList([]const u8)) !void {
    var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch |err| {
        if (err == error.AccessDenied) return;
        return err;
    };
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        const full_path = try std.fs.path.join(allocator, &.{ path, entry.name });

        switch (entry.kind) {
            .file => {
                try files.append(allocator, full_path);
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

                collectFiles(allocator, full_path, files) catch {};
                allocator.free(full_path);
            },
            else => {
                allocator.free(full_path);
            },
        }
    }
}

/// Filter-only mode: read file paths from stdin, apply fuzzy matching, output matches.
/// Compatible with fzf -f and sk -f for benchmarking.
fn filterMode(allocator: std.mem.Allocator, query: []const u8) !void {
    const stdin = std.fs.File.stdin();

    // Read all lines from stdin
    var files: std.ArrayList([]const u8) = .empty;
    defer {
        for (files.items) |file| allocator.free(file);
        files.deinit(allocator);
    }

    // Read entire stdin and split by newlines
    var buf_list: std.ArrayList(u8) = .empty;
    defer buf_list.deinit(allocator);

    var tmp: [8192]u8 = undefined;
    while (true) {
        const n = try stdin.read(&tmp);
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

    // Apply fuzzy matching
    const matches = try fuzzy.filterFiles(allocator, files.items, query);
    defer allocator.free(matches);

    // Output matches to stdout
    const stdout = std.fs.File.stdout();
    var write_buf: [4096]u8 = undefined;
    var writer = stdout.writer(&write_buf);

    for (matches) |match| {
        try writer.interface.print("{s}\n", .{match.path});
    }
    try writer.interface.flush();
}

test "file exclusion patterns" {
    // Test that our exclusion logic works for common patterns
    const excluded_names = [_][]const u8{ ".hidden", "node_modules", "target", "zig-cache", "zig-out" };

    for (excluded_names) |name| {
        // Simulate the exclusion check from collectFiles
        const should_exclude = name[0] == '.' or
            std.mem.eql(u8, name, "node_modules") or
            std.mem.eql(u8, name, "target") or
            std.mem.eql(u8, name, "zig-cache") or
            std.mem.eql(u8, name, "zig-out");

        try std.testing.expect(should_exclude);
    }

    // Test that normal directories are not excluded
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
    // Test the tilde expansion logic used in main
    const test_cases = [_]struct { input: []const u8, should_expand: bool }{
        .{ .input = "~", .should_expand = true },
        .{ .input = "~/projects", .should_expand = true },
        .{ .input = "/absolute/path", .should_expand = false },
        .{ .input = "relative/path", .should_expand = false },
        .{ .input = "~user", .should_expand = false }, // We don't support ~user syntax
    };

    for (test_cases) |case| {
        const should_expand = case.input.len > 0 and case.input[0] == '~' and
            (case.input.len == 1 or case.input[1] == '/');
        try std.testing.expect(should_expand == case.should_expand);
    }
}
