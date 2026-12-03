#!/usr/bin/env sh
# Deletes a project's whole .zig-cache once it grows past size_max_gb. Zig never
# removes old outputs, and deleting only some of them breaks later builds.
#   tools/trim_cache.sh             this repo's cache
#   tools/trim_cache.sh ../ousia    another project's
set -eu

size_max_gb=10

project="${1:-$(dirname "$0")/..}"
cache="$project/.zig-cache"
[ -d "$cache" ] || exit 0

size_gb=$(du -s --block-size=1G "$cache" | cut -f1)
if [ "$size_gb" -gt "$size_max_gb" ]; then
  echo "trim_cache: $cache is $size_gb GB, over $size_max_gb GB; deleting it" >&2
  rm -rf "$cache"
fi
