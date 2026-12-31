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
  rm -f "$tmp/want" "$tmp/events"
  rmdir "$mnt" "$tmp"
}
export SPINELFS_EVENTS=$tmp/events
SPINEL_WORKERS=${SPINEL_WORKERS:-1} timeout -k 5 60 writable "$mnt" </dev/null &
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

# RELEASE may arrive after dd exits. Wait for the writing handle's close.
printf sync | dd of="$mnt/tracked" conv=fsync
tries=0
until [ -s "$tmp/events" ]; do
  tries=$((tries + 1))
  [ "$tries" -lt 100 ] || { echo "missing close" >&2; exit 1; }
  sleep 0.1
done
test "$(cat "$tmp/events")" = "true true true"
test "$(cat "$mnt/tracked")" = sync

mkdir "$mnt/dir"
touch "$mnt/dir/empty"
test -f "$mnt/dir/empty"
rm "$mnt/dir/empty"
echo held > "$mnt/dir/new"
test "$(ls -1 "$mnt/dir")" = new
if rmdir "$mnt/dir" 2>/dev/null; then
  echo "removed a nonempty directory" >&2
  exit 1
fi
mv "$mnt/dir/new" "$mnt/moved"
rmdir "$mnt/dir"
test ! -e "$mnt/dir"

# Removing the last name must not invalidate an existing open.
exec 3< "$mnt/moved"
rm "$mnt/moved"
test ! -e "$mnt/moved"
test "$(cat <&3)" = held
exec 3<&-

test "$(stat -c %i "$mnt/hello")" = "$(stat -c %i "$mnt/alias")"
test "$(stat -c %h "$mnt/alias")" = 2
ln "$file" "$mnt/hard"
ln -s hard "$mnt/soft"
test "$(readlink "$mnt/soft")" = hard
test "$(stat -c %i "$file")" = "$(stat -c %i "$mnt/hard")"
test "$(stat -c %h "$file")" = 2
echo shared > "$mnt/soft"
test "$(cat "$file")" = shared
rm "$mnt/hard"
test "$(stat -c %h "$file")" = 1
test ! -e "$mnt/soft"
test -L "$mnt/soft"
rm "$mnt/soft"

# Inspect device metadata only. No device access or privileged mknod.
test -p "$mnt/pipe"
test -S "$mnt/socket"
test -c "$mnt/char"
test -b "$mnt/block"
test "$(stat -c %a:%t:%T "$mnt/char")" = 600:1:3
test "$(stat -c %a:%t:%T "$mnt/block")" = 600:8:0
mkfifo "$mnt/new-pipe"
test -p "$mnt/new-pipe"
timeout 10 cat "$mnt/new-pipe" > "$tmp/want" &
reader=$!
timeout 10 sh -c 'echo message > "$1"' sh "$mnt/new-pipe"
wait "$reader"
test "$(cat "$tmp/want")" = message
rm "$mnt/new-pipe"

# The Python integration environment can also bind a fresh socket. The
# predeclared socket above has a type and permissions but no listener.
if command -v python3 >/dev/null 2>&1; then
  timeout 10 python3 - "$mnt" <<'PY'
import os
import socket
import stat
import sys

os.chdir(sys.argv[1])
with socket.socket(socket.AF_UNIX) as server, socket.socket(socket.AF_UNIX) as client:
    server.bind("live.sock")
    assert stat.S_ISSOCK(os.stat("live.sock").st_mode)
    server.listen(1)
    client.connect("live.sock")
    with server.accept()[0] as peer:
        client.sendall(b"x")
        assert peer.recv(1) == b"x"
os.unlink("live.sock")
PY
fi

fusermount3 -u "$mnt"
wait "$pid"
pid=
echo "mount tests passed"
