#!/bin/sh
# Run as the guest's regular user with clockfs on PATH.
set -eu
mnt=$(mktemp -d)
SPINEL_WORKERS=1 clockfs "$mnt" </dev/null &
pid=$!
mounted() { grep -q " $mnt fuse " /proc/mounts; }
cleanup() {
  if mounted; then fusermount3 -u "$mnt"; else kill "$pid" 2>/dev/null || :; fi
  wait "$pid"
  rmdir "$mnt"
}
trap cleanup EXIT

tries=0
until mounted; do
  kill -0 "$pid"
  tries=$((tries + 1))
  [ "$tries" -lt 100 ] || { echo "Mount timed out" >&2; exit 1; }
  sleep 0.1
done
cat "$mnt/README"
ls -li "$mnt/utc"
test "$(wc -c < "$mnt/utc/date")" -eq 11
test "$(wc -c < "$mnt/utc/time")" -eq 9

# Read the date and time from the same open, with a pause between them.
before=$(date -u +%Y-%m-%dT%H:%M:%SZ)
exec 3< "$mnt/utc/timestamp"
after=$(date -u +%Y-%m-%dT%H:%M:%SZ)
prefix=$(dd bs=1 count=11 <&3 2>/dev/null)
sleep 2
held="$prefix$(cat <&3)"
exec 3<&-
fresh=$(cat "$mnt/utc/timestamp")
printf 'Same open    %s\nFresh open   %s\n' "$held" "$fresh"
[ "$held" = "$before" ] || [ "$held" = "$after" ]
[ "$fresh" != "$held" ]
