#!/bin/sh
# Run as a regular user in an Alpine guest with gcsfsrb on PATH.
set -eu
export LC_ALL=C
tmp=$(mktemp -d)
mnt=$tmp/mnt
mkdir "$mnt"
pid=
fail() { echo "gcsfsrb test: $*" >&2; exit 1; }
mounted() { grep -q " $mnt fuse " /proc/mounts; }
cleanup() {
  if [ -n "$pid" ]; then
    kill -KILL "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
  fi
  if mounted; then fusermount3 -uz "$mnt"; fi
  rm -f "$tmp/got" "$tmp/want" "$tmp/header"
  rmdir "$mnt" "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Bound the full run, including stalled reads and shutdown after unmount.
SPINEL_WORKERS=1 timeout -k 10 240 gcsfsrb "$@" gs://cloud-samples-data/storage/ "$mnt" </dev/null &
pid=$!
tries=0
until mounted; do
  kill -0 "$pid" 2>/dev/null || fail "server exited before mount"
  tries=$((tries + 1))
  [ "$tries" -lt 1200 ] || fail "mount timed out"
  sleep 0.1
done

index=$mnt/static-hosting/index.html
ls -1 "$mnt" "$mnt/static-hosting" "$mnt/transformations" > "$tmp/got"
cat "$tmp/got"
for name in static-hosting index.html transformations input.avro; do
  grep -Fxq "$name" "$tmp/got" || fail "missing entry: $name"
done
[ -d "$mnt/transformations" ] || fail "expected a directory for the empty marker"
[ "$(stat -c %s "$mnt/transformations/input.avro")" = 257 ] || fail "wrong input.avro size"
[ "$(stat -c %s "$index")" = 38 ] || fail "wrong index.html size"

check_bytes() {
  printf '%b' "$1" > "$tmp/want"
  cmp "$tmp/want" "$tmp/got" || fail "$2"
}
cat "$index" > "$tmp/got"
check_bytes '<html><body>hello there</body></html>\n' "wrong index.html"
cat "$mnt/transformations/input.avro" > "$tmp/got"
[ "$(wc -c < "$tmp/got")" -eq 257 ] || fail "incomplete binary read"
head -c 8 "$tmp/got" > "$tmp/header"
printf 'Obj\001\004\026av' > "$tmp/want"
cmp "$tmp/want" "$tmp/header" || fail "wrong Avro header"
# Give dd a seekable input. Each skip is in blocks of bs bytes.
dd if="$index" bs=12 skip=1 count=1 > "$tmp/got"
check_bytes 'hello there<' "wrong read at byte 12"
dd if="$index" bs=16 skip=2 count=1 > "$tmp/got"
check_bytes 'html>\n' "wrong short read at byte 32"
dd if="$index" bs=19 skip=2 count=1 > "$tmp/got"
check_bytes '' "expected EOF at byte 38"

expect_error() {
  message=$1
  shift
  if "$@" > /dev/null 2> "$tmp/got"; then fail "$* unexpectedly succeeded"; fi
  grep -Fq "$message" "$tmp/got" || { cat "$tmp/got" >&2; fail "expected $message"; }
}
expect_error "No such file or directory" cat "$mnt/missing"
grep -q " $mnt fuse ro," /proc/mounts || fail "mount is not read-only"
expect_error "Read-only file system" touch "$mnt/new"

fusermount3 -u "$mnt"
wait "$pid" || fail "server failed on shutdown"
pid=
if mounted; then fail "mount still present"; fi
echo "gcsfsrb mount test passed"
