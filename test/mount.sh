#!/bin/sh
# Run on Linux as a regular user with writable and fusermount3 on PATH.
set -eu
tmp=$(mktemp -d)
mnt=$tmp/mnt
mkdir "$mnt"
mounted() { grep -q " $mnt fuse " /proc/mounts; }
cleanup() {
  if mounted; then fusermount3 -uz "$mnt"; fi
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
  fi
  rmdir "$mnt" "$tmp"
}
SPINEL_WORKERS=1 timeout -k 5 60 writable "$mnt" </dev/null &
pid=$!
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
until mounted; do
  kill -0 "$pid" || { echo "writable exited before mount" >&2; exit 1; }
  sleep 0.1
done

ls -l "$mnt"
test "$(readlink "$mnt/link")" = hello
test "$(cat "$mnt/link")" = hello
test "$(readlink "$mnt/dangling")" = missing
test ! -e "$mnt/dangling"

fusermount3 -u "$mnt"
wait "$pid"
pid=
echo "mount tests passed"
