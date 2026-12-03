#!/usr/bin/env sh
# Builds and runs the client; anything after the mode goes to the client.
#   ./run.sh              release build (ReleaseFast): real frame times
#   ./run.sh debug        debug build with validation (sync validation is off)
#   ./run.sh sync         debug build with sync validation too (slow)
set -eu
cd "$(dirname "$0")"

mode="${1:-release}"
[ $# -gt 0 ] && shift

case "$mode" in
  release) exec zig build run -Doptimize=ReleaseFast -- "$@" ;;
  debug) exec zig build run -- "$@" ;;
  sync) exec env VK_KHRONOS_VALIDATION_VALIDATE_SYNC=1 zig build run -- "$@" ;;
  *) echo "usage: $0 [release|debug|sync] [client args...]" >&2; exit 2 ;;
esac
