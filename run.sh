#!/usr/bin/env sh
# Builds and runs the client; anything after the mode goes to the client.
#   ./run.sh              release build (ReleaseFast): real frame times
#   ./run.sh debug        debug build with validation (sync validation is off)
#   ./run.sh sync         debug build with sync validation too (slow)
#   ./run.sh watch        rebuilds on every save, in place, in well under a second;
#                         the rest goes to zig build (./run.sh watch test,
#                         ./run.sh watch --fork=../ousia); run zig-out/bin/client yourself
# Every mode first deletes .zig-cache when it is too big (tools/trim_cache.sh).
set -eu
cd "$(dirname "$0")"

mode="${1:-release}"
[ $# -gt 0 ] && shift

tools/trim_cache.sh

case "$mode" in
  release) exec zig build run -Doptimize=ReleaseFast -- "$@" ;;
  debug) exec zig build run -- "$@" ;;
  sync) exec env VK_KHRONOS_VALIDATION_VALIDATE_SYNC=1 zig build run -- "$@" ;;
  watch) exec zig build -fincremental --watch "$@" ;;
  *) echo "usage: $0 [release|debug|sync|watch] [args...]" >&2; exit 2 ;;
esac
