#!/bin/bash

set -e

echo "Building umn (optimized)..."
zig build -Doptimize=ReleaseFast

echo "Creating ~/.local/bin if it doesn't exist..."
mkdir -p ~/.local/bin

echo "Installing umn to ~/.local/bin..."
cp zig-out/bin/umn ~/.local/bin/

echo "✓ umn installed successfully!"
echo ""
echo "Make sure ~/.local/bin is in your PATH:"
echo "  export PATH=\"\$HOME/.local/bin:\$PATH\""
echo ""
echo "Usage:"
echo "  umn [directory]    # Interactive fuzzy finder"
echo "  umn -f <query>     # Filter mode"