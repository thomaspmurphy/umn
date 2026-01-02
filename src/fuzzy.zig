//! Fuzzy matching algorithm for file paths.
//!
//! This module implements a scoring-based fuzzy matching algorithm
//! similar to those used in fzf and other fuzzy finders.
//!
//! Scoring factors:
//! - Consecutive character matches get bonus points
//! - Matches at word boundaries (start, after '_', '-', '/') score higher
//! - Exact case matches get a bonus
//! - Shorter paths are preferred (length penalty)

const std = @import("std");

/// Result of a fuzzy match with score and path.
///
/// Higher scores indicate better matches. Use `lessThan` for sorting
/// to get best matches first.
pub const MatchResult = struct {
    score: i32,
    path: []const u8,

    pub fn lessThan(_: void, a: MatchResult, b: MatchResult) bool {
        return a.score > b.score; // Higher scores first
    }
};

/// Perform fuzzy matching on a query against a file path.
///
/// The algorithm does case-insensitive matching but gives bonus points
/// for exact case matches. All characters in the query must be found
/// in order within the full path (searches both directories and filename).
///
/// Scoring:
/// - Base: +1 per character match
/// - Consecutive matches: +15 bonus
/// - Word boundary match (after /, _, -, .): +10 bonus
/// - Filename match (vs directory): +5 bonus
/// - Exact case match: +5 bonus
/// - Path length: -len/10 penalty
///
/// Arguments:
///   query: Search string (case-insensitive)
///   path: Full file path to match against
///
/// Returns: Score (higher is better) or null if no match
///
/// Example:
///   fuzzyMatch("fz", "src/fuzzy.zig") -> 47 (match)
///   fuzzyMatch("abc", "xyz.txt") -> null (no match)
pub fn fuzzyMatch(query: []const u8, path: []const u8) ?i32 {
    if (query.len == 0) return 1000; // Empty query matches everything

    // Search the full path (like fzf/sk), with bonus for filename matches
    const filename = std.fs.path.basename(path);
    const filename_start = path.len - filename.len;

    var score: i32 = 0;
    var query_idx: usize = 0;
    var prev_match_idx: ?usize = null;

    for (path, 0..) |char, idx| {
        if (query_idx >= query.len) break;

        const query_char = query[query_idx];
        const lower_char = std.ascii.toLower(char);
        const lower_query = std.ascii.toLower(query_char);

        if (lower_char == lower_query) {
            // Bonus for consecutive matches
            if (prev_match_idx) |prev| {
                if (idx == prev + 1) {
                    score += 15;
                }
            }

            // Bonus for matching at start of word or after separator
            if (idx == 0 or path[idx - 1] == '/' or path[idx - 1] == '_' or path[idx - 1] == '-' or path[idx - 1] == '.') {
                score += 10;
            }

            // Extra bonus for matching in filename vs directory path
            if (idx >= filename_start) {
                score += 5;
            }

            // Bonus for exact case match
            if (char == query_char) {
                score += 5;
            }

            score += 1;
            prev_match_idx = idx;
            query_idx += 1;
        }
    }

    // Did we match all characters?
    if (query_idx != query.len) return null;

    // Penalty for longer paths (prefer shorter matches)
    score -= @divTrunc(@as(i32, @intCast(path.len)), 10);

    return score;
}

/// Filter and sort files by fuzzy matching against a query.
///
/// Applies fuzzy matching to all files and returns only those that match,
/// sorted by score (best matches first).
///
/// Arguments:
///   allocator: Memory allocator for results
///   files: Array of file paths to search
///   query: Search query string
///
/// Returns: Sorted array of match results (caller owns memory)
///
/// Example:
///   const matches = try filterFiles(alloc, files, "zig");
///   defer allocator.free(matches);
pub fn filterFiles(allocator: std.mem.Allocator, files: []const []const u8, query: []const u8) ![]MatchResult {
    var results: std.ArrayList(MatchResult) = .empty;
    defer results.deinit(allocator);

    for (files) |file| {
        if (fuzzyMatch(query, file)) |score| {
            try results.append(allocator, .{
                .score = score,
                .path = file,
            });
        }
    }

    const items = try results.toOwnedSlice(allocator);
    std.mem.sort(MatchResult, items, {}, MatchResult.lessThan);

    return items;
}

test "fuzzy match basic" {
    const score1 = fuzzyMatch("abc", "abc.zig");
    try std.testing.expect(score1 != null);

    const score2 = fuzzyMatch("abc", "xyz.zig");
    try std.testing.expect(score2 == null);

    const score3 = fuzzyMatch("fz", "fuzzy.zig");
    try std.testing.expect(score3 != null);
}

test "fuzzy match scoring" {
    const score1 = fuzzyMatch("abc", "abc.zig").?;
    const score2 = fuzzyMatch("abc", "a_b_c.zig").?;

    // Consecutive matches should score higher
    try std.testing.expect(score1 > score2);
}

test "fuzzy match edge cases" {
    // Empty query should match everything
    try std.testing.expect(fuzzyMatch("", "any/path.txt") == 1000);

    // Very long paths should work
    const long_path = "very/long/path/with/many/nested/directories/and/a/file.txt";
    try std.testing.expect(fuzzyMatch("file", long_path) != null);

    // Unicode in paths should work
    try std.testing.expect(fuzzyMatch("café", "src/café.zig") != null);
    try std.testing.expect(fuzzyMatch("cafe", "src/café.zig") == null); // No match without exact chars

    // Case sensitivity
    try std.testing.expect(fuzzyMatch("ABC", "abc.zig") != null); // Case insensitive match
    try std.testing.expect(fuzzyMatch("abc", "ABC.zig") != null); // Case insensitive match

    // Query longer than path should not match
    try std.testing.expect(fuzzyMatch("verylongquery", "short") == null);

    // Multiple separators
    try std.testing.expect(fuzzyMatch("fz", "src/fuzzy.zig") != null);
    try std.testing.expect(fuzzyMatch("fz", "src\\fuzzy.zig") != null); // Windows paths
}

test "fuzzy match filename vs directory bonus" {
    // Filename matches should score higher than directory matches
    const filename_match = fuzzyMatch("test", "src/test.zig").?;
    const dir_match = fuzzyMatch("test", "test/src/main.zig").?;

    try std.testing.expect(filename_match > dir_match);
}
