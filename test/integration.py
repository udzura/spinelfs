"""Run from the project root on Linux with access to /dev/fuse."""

import errno
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time


TIMEOUT = 10
HELLO = b"Hello from Spinel!\n"
WORLD = b"World from Spinel!\n"


def check_io(mount):
    # These syscalls run in a child so a lost FUSE reply cannot hang the driver.
    with (mount / "hello").open("rb", buffering=0) as f:
        assert os.pread(f.fileno(), 4, 2) == HELLO[2:6]
        assert os.pread(f.fileno(), 20, len(HELLO) - 2) == HELLO[-2:]
        assert os.pread(f.fileno(), 1, len(HELLO)) == b""
        assert os.pread(f.fileno(), 1, len(HELLO) + 1) == b""
    for name, flags, expected in [
        ("missing", os.O_RDONLY, errno.ENOENT),
        ("hello", os.O_WRONLY, errno.EROFS),
        ("new", os.O_WRONLY | os.O_CREAT | os.O_EXCL, errno.EROFS),
    ]:
        try:
            os.close(os.open(mount / name, flags))
        except OSError as e:
            assert e.errno == expected, (name, e)
        else:
            raise AssertionError(f"unexpected success opening {name} with flags {flags}")


def integration(gate):
    mount = gate / "mnt"
    mount.mkdir()
    children = []
    hello_marker = gate / "hello.entered"
    world_marker = gate / "world.entered"
    release = gate / "release"

    def hello_waiting():
        return hello_marker.exists() and hello_marker.stat().st_size > 0

    def mounted():
        # Check mountinfo without issuing a potentially blocking getattr.
        with open("/proc/self/mountinfo") as info:
            return any(line.split()[4] == str(mount) for line in info)

    def start(*args, **kwargs):
        child = subprocess.Popen(args, **kwargs)
        children.append(child)
        return child

    def result(child):
        out, _ = child.communicate(timeout=TIMEOUT)
        if child.returncode:
            raise subprocess.CalledProcessError(child.returncode, child.args)
        return out

    def wait_for(description, ready, *live):
        deadline = time.monotonic() + TIMEOUT
        while not ready():
            for child in live:
                if child.poll() is not None:
                    raise RuntimeError(f"{child.args} exited before {description}")
            if time.monotonic() >= deadline:
                raise TimeoutError(description)
            time.sleep(0.01)

    try:
        env = dict(os.environ, SPINELFS_GATE=str(gate))
        server = start("./build/bin/spinelfs", mount, env=env)
        wait_for("mount", mounted, server)

        # First reads on this mount. Only the Ruby READ handlers create markers.
        a = start("cat", mount / "hello", stdout=subprocess.PIPE)
        wait_for("hello READ", hello_waiting, server, a)
        assert not world_marker.exists()
        assert a.poll() is None
        b = start("cat", mount / "world", stdout=subprocess.PIPE)
        wait_for("world READ", world_marker.exists, server, a)
        world_data = result(b)
        assert world_data == WORLD, world_data
        assert not release.exists()
        assert a.poll() is None and not select.select([a.stdout], [], [], 0)[0]
        a_tid = int(hello_marker.read_text())
        b_tid = int(world_marker.read_text())
        if os.environ.get("SPINEL_WORKERS") == "1":
            assert a_tid == b_tid == server.pid
        if os.environ.get("SPINEL_WORKERS") == "3":
            assert a_tid != b_tid, (a_tid, b_tid)
        print(f"world READ (tid {b_tid}) completed while hello READ (tid {a_tid}) was gated",
              flush=True)
        release.touch()
        hello_data = result(a)
        assert hello_data == HELLO, hello_data

        listing = result(start("ls", "-1", mount, stdout=subprocess.PIPE))
        assert sorted(listing.splitlines()) == [b"hello", b"world"], listing
        stats = start("stat", "-c", "%i:%s", mount, mount / "hello", mount / "world",
                      stdout=subprocess.PIPE)
        root, hello, world = result(stats).decode().splitlines()
        assert root.startswith("1:") and hello == f"2:{len(HELLO)}" and world == f"3:{len(WORLD)}"
        result(start(sys.executable, __file__, "--io", mount))
        result(start("fusermount3", "-u", mount))
        result(server)
        assert not mounted()
        print("mount, ls, stat, cat, pread, errno, unmount and shutdown passed")

        # Stop with a READ still in flight and no new fd activity to wake the loop.
        release.unlink()
        hello_marker.unlink()
        server = start("./build/bin/spinelfs", mount, env=env)
        wait_for("remount", mounted, server)
        blocked = start("cat", mount / "hello", stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        wait_for("blocked READ", hello_waiting, server, blocked)
        server.terminate()
        result(server)
        output, _ = blocked.communicate(timeout=TIMEOUT)
        assert blocked.returncode != 0 and not output
        assert not mounted()
        print("SIGTERM while gated unmounted the filesystem and stopped both workers")
    finally:
        release.touch()
        for child in children:
            if child.poll() is None:
                child.kill()
        if mounted():
            subprocess.run(["fusermount3", "-uz", mount], check=True, timeout=TIMEOUT)
        for child in children:
            child.wait(timeout=TIMEOUT)
        if not mounted():
            shutil.rmtree(gate)


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Tests require Python assertions enabled")
    if sys.argv[1:2] == ["--io"]:
        check_io(Path(sys.argv[2]))
    else:
        signal.signal(signal.SIGTERM, lambda sig, frame: sys.exit(128 + sig))
        integration(Path(tempfile.mkdtemp(prefix="spinelfs-", dir="/tmp")))
