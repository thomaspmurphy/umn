![umn](umn.png)

# umn - Async File Finder in Zig 0.16

A fast, interactive fuzzy file finder built with Zig 0.16's new `std.Io` interface.

## Quick Start

```bash
# Build (Debug)
zig build

# Build (optimized)
zig build -Doptimize=ReleaseFast

# Install to a prefix (puts binary under <prefix>/bin)
zig build -Doptimize=ReleaseFast -p ~/.local
# or manually copy the staged artifact
cp zig-out/bin/umn ~/.local/bin/

# Run (current directory)
umn

# Run (specific directory, supports ~ expansion)
umn ~/projects
```

## Running Tests

```bash
# Run all tests (silent on success)
zig build test

# Run tests with detailed feedback
zig build test --summary all

# Format code (recommended before committing)
zig fmt .
```

Artifacts are staged under `zig-out/` by default. When installing to a prefix, ensure `<prefix>/bin` is in your `PATH` (e.g. `~/.local/bin`).

## Usage

Once running, use:
- **Type** to filter files
- **↑/↓** arrow keys to navigate
- **Enter** to select a file
- **Backspace** to delete query characters
- **Esc** or **Ctrl-C** to exit

## Requirements

- Zig 0.16.0-dev or later
- Unix-like system (Linux, macOS, BSD) or Windows
- Terminal with ANSI escape code support
 
Verify your Zig version:

```bash
zig version
```

## Tutorial

See [TUTORIAL.md](TUTORIAL.md) for a comprehensive guide covering:
- Zig 0.16 I/O interface changes
- Terminal raw mode and ANSI codes
- Fuzzy matching algorithms
- Interactive UI development
- Future async/await patterns

## Architecture

```
src/
├── main.zig       # Entry point & file collection
├── fuzzy.zig      # Fuzzy matching algorithm
├── terminal.zig   # Terminal control & raw mode
└── ui.zig         # Interactive UI loop
```

The fuzzy matching algorithm adapts sequence alignment techniques from computational biology, particularly the Smith-Waterman algorithm (1981) for local sequence alignment, which established the scoring approach used in modern fuzzy finders.

## Related Projects

- [zio](https://github.com/lalinsky/zio) - Full async I/O framework for Zig
- [fzf](https://github.com/junegunn/fzf) - The original fuzzy finder (Go)
- [skim](https://github.com/lotabout/skim) - Fuzzy finder in Rust

## Resources
- [Zig Documentation](https://ziglang.org/documentation/master/)
- [std.Io API Reference](https://ziglang.org/documentation/master/std/#std.Io)
