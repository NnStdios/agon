#!/usr/bin/env sh
# Builds and runs the client; anything after the mode goes to the client.
#   ./run.sh              release build (ReleaseFast): real frame times
#   ./run.sh debug        debug build, validation on, sync validation off
#   ./run.sh sync         debug build with full sync validation (slow)
set -eu
cd "$(dirname "$0")"

mode="${1:-release}"
[ $# -gt 0 ] && shift

case "$mode" in
  release) exec zig build run -Doptimize=ReleaseFast -- "$@" ;;
  debug) exec env VK_KHRONOS_VALIDATION_VALIDATE_SYNC=false zig build run -- "$@" ;;
  sync) exec zig build run -- "$@" ;;
  *) echo "usage: $0 [release|debug|sync] [client args...]" >&2; exit 2 ;;
esac
