# The spinelfs Ruby API

This document describes the Ruby API and the boundary between
[application objects](../spinelfs/model.rb) and the [FUSE session](../spinelfs/session.rb).
See the [README](../README.md) for the Linux build and mount instructions.

## Mount a directory of Ruby objects

Build a filesystem by assigning objects to names in a directory. To try
this example in the checkout, save it as `bin/demo.rb`, run `spin build demo`
and pass an empty mount point to `build/bin/demo`.

```ruby
require "spinelfs"

root = SpinelFS::Directory.new
root["hello"] = SpinelFS::StringFile.new("Hello from Spinel!\n")
root["world"] = SpinelFS::StringFile.new("World from Spinel!\n")

SpinelFS.mount(root, at: ARGV.fetch(0))
```

SpinelFS supports one mount per process on 64-bit Linux. Build
the initial tree before mounting it. Mounts are read-only by default.
Use `MemoryDirectory` to allow changes to names on a writable mount.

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
Two names for the same non-directory object are hard links. Directory
aliases and cycles are rejected at mount time.

```ruby
shared = SpinelFS::MemoryFile.new("hello")
root["one"] = shared
root["two"] = shared
root["one"].equal?(root["two"])  # => true
shared.stat.nlink                # => 2
```

The built-in directories count names in the Ruby tree before mounting.
The kernel sees the count within this mount, including custom listings.
Removing one name leaves all the others usable.

### Symbolic links

```ruby
root["latest"] = SpinelFS::Symlink.new("releases/current")
root["latest"].readlink  # => "releases/current"
```

A symlink has its own inode. Linux resolves the target string relative to
the directory containing the link, or from the process root for an absolute
path. Dangling links are valid. Override `target` for a computed path. Both
`size` and the default `readlink` use it. Node and stat objects expose
`type` as a symbol, including `:file`, `:directory` and `:symlink`.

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
Override `permissions` or return a `SpinelFS::Stat.new(permissions, size)`
from `stat` to supply both attributes together.

## Give each open its own state

Several readers can open the same file. Each open can span many requests.

| Object | What it represents | Lifetime |
| --- | --- | --- |
| `File` | One inode and the state its readers share | The mount |
| `Handle` | One open of that file, including any snapshot or open resource | From `open` to `release` |
| `Request` (internal) | One operation, such as a single read | From dispatch to the reply attempt |

By default, `File#open(flags)` creates a `DefaultHandle` whose `pread` calls the file's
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

  def open(flags)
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
Use `require "spinelfs/model"` and run the examples with `ruby -I.` or
`spinel -I. -E` from the project root. The [model tests](../test/model.rb)
include a complete example.

```ruby
status = String.new("idle\n")
file = StatusFile.new(status)
flags = SpinelFS::OpenFlags.new(Fcntl::O_RDONLY)
first = file.open(flags)
raise unless first.read(2, 0) == "id"

status.replace("busy\n")
second = file.open(flags)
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
| `File` | `open(flags)` | Create a fresh `DefaultHandle` for this file. |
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
OPENDIR     Directory#opendir          -> snapshot Directory#readdir
READDIR     DirectoryHandle#readdir    -> entries in this snapshot
RELEASEDIR  DirectoryHandle#releasedir -> DirectoryHandle#close
```

`Request` uses the supplied offset to resume enumeration, adds `.` and `..`,
and packs only complete entries into the reply buffer. A directory snapshot
keeps its entries and their inode numbers stable through concurrent changes.

## How the library handles requests

- **Session and inodes.** At mount time, the `Session` builds an [`InodeTable`](../spinelfs/tables.rb)
  that assigns increasing inode numbers by object identity.
  Inode 1 is the root. The sample assigns 2 and 3 to `hello` and `world`.
  Successful entry and create replies increment lookup counts. A FORGET
  drops its count. The last unlink removes the name immediately, but open
  handles, snapshots and outstanding lookups keep the inode alive.
- **Open handles.** One `HandleTable` retains both file and directory handles.
  [The C shim](../shim.c) returns each handle's integer ID in `fi->fh`.
  Subsequent reads and releases pass this ID by value through the
  [FFI declarations](../fuse.rb). Ruby never retains a pointer to
  `fuse_file_info` or the receive buffer. The table retires a handle on
  release or if the open reply fails, and closes outstanding handles at
  shutdown.
- **Replies and errors.** [`Request`](../request.rb) translates a missing child to `ENOENT`
  and an exception such as `Errno::EACCES` to its errno. Unexpected
  `StandardError` exceptions before a reply produce `EIO`. `Request#take`
  consumes `fuse_req_t` once, even when a reply fails.
- **Concurrency.** Two Ruby workers can call application methods concurrently.
  The library releases the handle table lock before calling those methods.
  Applications must synchronize access to their own mutable state. Shutdown
  stops the receiver, drains the queue and joins both workers before
  destroying the session.

The [integration test](../test/integration.py) verifies that even with
`SPINEL_WORKERS=1`, the Ruby handler for `/world` runs and its client finishes
while the first read of `/hello` remains suspended. File opens use `direct_io`
to bypass the page cache. A [second filesystem](../test/fixtures/mount.rb)
exercises independent opens, partial directory reads, and error handling.
The [table tests](../test/tables.rb) cover both kinds of release.

## Writing to existing files

```ruby
root = SpinelFS::Directory.new
root["memo"] = SpinelFS::MemoryFile.new("hello\n")
root["about"] = SpinelFS::StringFile.new("Read only\n")
SpinelFS.mount(root, at: ARGV.fetch(0), read_only: false)
```

Writable mounts use kernel permission checks. A directory may have a
fixed set of names while some files inside it accept writes. MemoryFile
defaults to 0644 and a 64 MiB limit per file, configurable with
`permissions:` and `max_size:`. It zero-fills gaps and raises
`Errno::EFBIG` before exceeding the limit. Data lives only in memory.

`File#open(flags)` always receives an `OpenFlags` object. Query `readable?`,
`writable?`, `append?`, `truncate?`, `nonblock?` or `to_i`. For example,
a file can return different handles for readers and writers. To test
without mounting, use `file.open(SpinelFS::OpenFlags.new(Fcntl::O_RDWR))`.

- For positional writes, implement `pwrite(data, offset)` on the file or
  handle. The default `Handle#write` forwards to it. Return the number
  of bytes accepted or raise an Errno exception.
- Appending calls `append(data)` using the current WRITE flags. Choose EOF
  and write under one lock shared by all opens, as MemoryFile does.
- Implement `truncate(size)` for size changes. SETATTR selects the handle
  when supplied, otherwise the file. OPEN with O_TRUNC truncates the
  returned handle before replying. A kernel may send a separate SETATTR.
- DefaultHandle forwards all three methods to the file. Each write buffer
  is copied into a Ruby string before queueing the request.

### Handle lifetime and synchronization

```ruby
class TrackedFile < SpinelFS::MemoryFile
  def open(flags)
    return super(flags) unless flags.writable?
    TrackedHandle.new(self)
  end
end

class TrackedHandle < SpinelFS::DefaultHandle
  def pwrite(data, offset)
    written = super(data, offset)
    warn "wrote #{written} bytes at #{offset}"
    written
  end
end
```

- `Handle#flush` can run more than once for a single open, or never.
  It is a no-op by default. Raise an Errno exception to report delayed errors.
- `Handle#fsync(data_only: false)` synchronizes the backing store.
  `fdatasync` passes `data_only: true`. DefaultHandle delegates to the file.
  MemoryFile already stores every write in memory. The base implementation
  raises `Errno::EOPNOTSUPP` so a backend must opt into this guarantee.
- `Handle#release` calls `close` to free resources. The kernel cannot
  report a release error to the closing process. An interrupted OPEN
  or a session shutdown can also trigger cleanup.

## Changing directory entries

```ruby
root = SpinelFS::Directory.new
root["tmp"] = SpinelFS::MemoryDirectory.new(permissions: 0o755)
SpinelFS.mount(root, at: ARGV.fetch(0), read_only: false)
```

The root keeps a fixed set of names. Inside `tmp`, callers can create,
move and remove entries. New files are MemoryFile instances. New
directories are MemoryDirectory instances. Override these methods on
a MemoryDirectory subclass to customize behavior.

| Callback | Result |
| --- | --- |
| `create(name, permissions, flags)` | A pair `[file, handle]` for one CREATE reply |
| `mkdir(name, permissions)` | The new directory |
| `link(name, node)` | The existing non-directory node |
| `symlink(target, name)` | A new Symlink storing the target path |
| `unlink(name)` | The detached file or symlink |
| `rmdir(name)` | The detached empty directory |
| `rename(name, new_parent, new_name, flags)` | The displaced node, or nil |

Rename accepts ordinary replacement and RENAME_NOREPLACE. The library
serializes namespace changes and replies with the inode table. Use
`[]=` to populate the initial tree. Once mounted, let the dispatcher call
these methods so the table observes every change. File reads, writes,
flushes, syncs and releases run outside the namespace lock.

## FIFOs, sockets and devices

```ruby
root = SpinelFS::MemoryDirectory.new
root["events"] = SpinelFS::FIFO.new(permissions: 0o600)
root["socket"] = SpinelFS::SocketNode.new(permissions: 0o660)
root["char"] = SpinelFS::CharacterDevice.new(major: 1, minor: 3)
root["block"] = SpinelFS::BlockDevice.new(major: 8, minor: 0)
```

These are special inodes with zero size. The default mode is 0600.
Their types are `:fifo`, `:socket`, `:character_device` and `:block_device`.
Devices expose `major` and `minor` on the node, and `rdev_major` and
`rdev_minor` on its stat. The mount explicitly uses `nodev,nosuid`.
Device entries expose metadata only.

On writable mounts the kernel can request
`MemoryDirectory#mknod(name, type, permissions, device)`. The device
argument is a pair of major and minor numbers for devices and nil
otherwise. This method also accepts `:file` for regular files.

Linux handles FIFO and Unix socket I/O itself. A predeclared socket
node has no listening process. To start a server, bind a socket to a
fresh name inside a writable MemoryDirectory. No Ruby file handle is
involved in the data exchange.
