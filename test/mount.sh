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
  rm -f "$tmp/want"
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

file=$mnt/data
test "$(stat -c %a "$file")" = 644
echo abc > "$file"
echo def >> "$file"
printf 'abc\ndef\n' > "$tmp/want"
cmp "$tmp/want" "$file"
truncate -s 3 "$file"
test "$(cat "$file")" = abc

# Seek past EOF and send a NUL and a non-UTF-8 byte in the same write.
printf 'A\000\377' | dd of="$file" bs=3 seek=2 conv=notrunc
printf 'abc\000\000\000A\000\377' > "$tmp/want"
cmp "$tmp/want" "$file"
if (echo bad > "$mnt/hello") 2>/dev/null; then
  echo "wrote to a read-only file" >&2
  exit 1
fi
test "$(cat "$mnt/hello")" = hello

fusermount3 -u "$mnt"
wait "$pid"
pid=
echo "mount tests passed"
