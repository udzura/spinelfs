# The spinelfs Ruby API

**Design proposal.** The examples describe the planned API. The
[current prototype](development.md) still defines its two files in
[`Request`](../request.rb).

## Mount a directory of Ruby objects

Build a filesystem by assigning objects to names in a directory. This is how
an application would reproduce the existing `/hello` and `/world` example.

```ruby
require "spinelfs"

root = SpinelFS::Directory.new
root["hello"] = SpinelFS::StringFile.new("Hello from Spinel!\n")
root["world"] = SpinelFS::StringFile.new("World from Spinel!\n")

SpinelFS.mount(root, at: ARGV.fetch(0))
```

The first version targets one read-only mount per process on 64-bit Linux.
Build the directory tree before mounting it. Names and inode numbers stay
fixed for the session, but a file can produce different data on each open.

### Names belong to directories

A `Node` instance represents an inode. Its class defines its behavior. A
directory entry pairs a name with a node, so the node needs no path or name
of its own. Both `Directory` and `File` inherit from `Node`.

Directories compose like ordinary Ruby objects. For example, add a subtree
before calling `mount`.

```ruby
class ConfigDirectory < SpinelFS::Directory
  def initialize(version)
    super()
    self["version"] = SpinelFS::StringFile.new("#{version}\n")
  end
end

root["etc"] = ConfigDirectory.new("0.1.0")
etc = root.lookup("etc")
etc["version"]                            # the node at /etc/version
etc.readdir { |name, node| puts name }    # prints version
```

The default directory uses one mapping for lookup and enumeration. A custom
directory must return the same node instances from both operations and keep
the enumeration order stable across partial reads. A missing name returns
`nil`. The library supplies `.` and `..`.

Two distinct file objects with identical contents have distinct inodes.
Giving the *same* file object two names would express a hard link. Supporting
that case requires counting directory entries for `nlink` and is deferred.

### Implement a file with positional reads

For a file with no state specific to an open, implement `size` and `pread`.
This example exposes a 1 GiB file while allocating only the bytes requested.

```ruby
class ZeroFile < SpinelFS::File
  attr_reader :size

  def initialize(size)
    @size = size
  end

  def pread(length, offset)
    return "" if offset >= @size

    "\0" * [length, @size - offset].min
  end
end

root["zero"] = ZeroFile.new(1024 * 1024 * 1024)
```

Sizes, lengths and offsets count bytes. Return at most `length` bytes, with
an empty string at or beyond EOF. For string data, use `bytesize` and
`byteslice`. Each request carries its own offset, so reads need no shared
cursor. The default permissions are `0444` for files and `0555` for directories.

## Give each open its own state

Several readers can open the same file. Each open can span many requests.

| Object | What it represents | Lifetime |
| --- | --- | --- |
| `File` | One inode and the state its readers share | The mount |
| `Handle` | One open of that file, including any snapshot or open resource | From `open` to `release` |
| `Request` (internal) | One operation, such as a single read | From dispatch to the reply attempt |

By default, `File#open` creates a `DefaultHandle` whose `pread` calls the file's
`pread`. This is all `ZeroFile` needs. The library provides two `Handle`
subclasses, `DefaultHandle` and `StringHandle`. Applications can define
their own file handles from the first version.

### Capture a snapshot at open

Suppose an application publishes a status line. A reader that opens the file
while the status is `idle` should finish reading that value even if the
application becomes `busy` between reads.

```ruby
class StatusFile < SpinelFS::File
  def initialize(status)
    @status = status
  end

  def size
    @status.bytesize
  end

  def open
    SnapshotHandle.new(@status)
  end
end

class SnapshotHandle < SpinelFS::Handle
  def initialize(status)
    @snapshot = status.dup
  end

  def pread(length, offset)
    @snapshot.byteslice(offset, length) || ""
  end
end
```

The application can test this behavior directly in Ruby without a mount.

```ruby
status = String.new("idle\n")
file = StatusFile.new(status)
first = file.open
raise unless first.read(2, 0) == "id"

status.replace("busy\n")
second = file.open
raise unless first.read(3, 2) == "le\n"
raise unless second.read(5, 0) == "busy\n"

first.release
second.release
```

Both values occupy five bytes. The policy for reporting `stat` size when
snapshots differ in length remains open. For a plain string snapshot,
`open` can also return `SpinelFS::StringHandle.new(@status.dup)`. A custom
handle can override `close` to free resources it acquired at open.

## Public methods and dispatch

The dispatcher calls public methods named after FUSE operations. Where a
method delegates to a Ruby counterpart, applications can override either
method. Both take Ruby arguments and return Ruby values. Only the library
handles C structures and sends replies.

| Receiver | FUSE method | Default behavior |
| --- | --- | --- |
| `Node` | `getattr` | Call `stat` to collect attributes such as `permissions` and `size`. |
| `Directory` | `lookup(name)` | Return `self[name]`, a child node or `nil`. |
| `Directory` | `opendir` | Create a fresh internal `DirectoryHandle`. |
| `Directory` | `readdir` | Call `each_pair` and yield each name and child node. |
| `File` | `open` | Create a fresh `DefaultHandle` for this file. |
| `Handle` | `read(length, offset)` | Call `pread(length, offset)`. |
| `Handle` | `release` | Call `close`, which does nothing by default. |

Use forwarding methods for these pairs. Ruby's `alias` captures the
implementation in effect when the alias is defined. If a subclass later
overrides `[]`, an inherited `alias lookup []` would bypass that override.

```ruby
class SpinelFS::Directory
  def lookup(name)
    self[name]
  end

  def readdir(&block)
    each_pair(&block)
  end
end
```

Delegation goes one way. Overriding `lookup` changes what FUSE calls. Override
`[]` to change both `dir[name]` and the default `dir.lookup(name)`.

### Directory handles

Each `opendir` creates an instance of the single internal `DirectoryHandle`
class. Applications implement directory behavior on `Directory` alone.

```text
OPENDIR     Directory#opendir          -> DirectoryHandle
READDIR     DirectoryHandle#readdir    -> Directory#readdir -> Directory#each_pair
RELEASEDIR  DirectoryHandle#releasedir -> DirectoryHandle#close
```

`Request` uses the supplied offset to resume enumeration, adds `.` and `..`,
and packs only complete entries into the reply buffer. A future implementation
could snapshot entries at `opendir` if the tree becomes mutable.

## Integration with the prototype

- **Session and inodes.** At mount time, the `Session` builds an `InodeTable`
  that assigns numbers by object identity and retains nodes until unmount.
  Reserve inode 1 for the root. Keep the sample's inode numbers 2 and 3
  for `hello` and `world`.
  Fixed nodes survive `forget`, which still requires `fuse_reply_none`.
- **Open handles.** One `HandleTable` retains both file and directory handles.
  Return each handle's integer ID in `fi->fh`. [The C shim](../shim.c) and
  [FFI declarations](../fuse.rb) need to pass this ID by value for reads,
  directory reads and releases, and support `opendir` and `releasedir`.
  Never retain a pointer to `fuse_file_info` or the receive buffer. Retire a
  handle on release or if the open reply fails. Clean up any outstanding
  handles during shutdown.
- **Replies and errors.** `Request` translates a missing child to `ENOENT`
  and an exception such as `Errno::EACCES` to its errno. Unexpected
  `StandardError` exceptions before a reply produce `EIO`. Keep
  `Request#take` as the single point that consumes `fuse_req_t`, even when
  a reply fails.
- **Concurrency.** Keep the [receiver and two Ruby workers](../bin/spinelfs.rb).
  Protect shared table updates and release locks before invoking application
  methods. Stop receiving, drain the queue and join both workers before
  destroying the session.

The [integration test](../test/integration.py) must still show that, with
`SPINEL_WORKERS=1`, the Ruby handler for `/world` runs and its client finishes
while the first read of `/hello` remains suspended. Keep `direct_io` for that
test. Also test two independent opens of one file, partial directory reads
across multiple requests and cleanup after both kinds of release.

### Later extensions

The initial mount remains read-only. The proposed names for writable handles
are `write` (delegating to `pwrite`), `flush` and `fsync`. Other future work
includes dynamic inode lifetimes, symlinks and application-defined directory
handles.
