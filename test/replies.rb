require "request"

# Model interruption between open and the kernel accepting its reply.
# There is no RELEASE in this case. The request cannot be used again.
module Fuse
  def self.sf_reply_open(replies, direct_io, id)
    replies << [direct_io, id]
    -Errno::ENOENT::Errno
  end

  def self.fuse_reply_err(replies, number)
    replies << number
    0
  end
end

class InterruptedOpen < SpinelFS::File
  attr_reader :handle

  def open(flags)
    @handle = InterruptedHandle.new
  end
end

class InterruptedHandle < SpinelFS::Handle
  attr_reader :closed

  def close
    @closed = true
    raise Errno::EIO
  end
end

root = SpinelFS::Directory.new
file = InterruptedOpen.new
root["file"] = file
inodes = SpinelFS::InodeTable.new(root)
handles = SpinelFS::HandleTable.new
replies = []
request = SpinelFS::Request.new("open", replies, 2, "", 0, 0, 0, 0)
request.serve(inodes, handles)
raise unless file.handle.closed && replies.length == 1 && replies[0][0] == 1
begin
  handles.fetch(replies[0][1])
  raise "abandoned handle still registered"
rescue Errno::EBADF
end
puts "Interrupted open cleanup passed"

class InvalidSize < SpinelFS::File
  def size
    "unknown"
  end
end

root = SpinelFS::Directory.new
root["bad"] = InvalidSize.new
inodes = SpinelFS::InodeTable.new(root)
replies = []
request = SpinelFS::Request.new("lookup", replies, 1, "bad", 0, 0, 0, 0)
request.serve(inodes, handles)
raise unless replies == [Errno::EIO::Errno]
puts "Invalid attributes return EIO before consuming the request"

module Fuse
  def self.fuse_reply_write(replies, count)
    replies << [:write, count]
    0
  end
end

class BadWriter < SpinelFS::Handle
  def pwrite(data, offset)
    data.bytesize + 1
  end
end

root = SpinelFS::Directory.new
root["data"] = SpinelFS::MemoryFile.new
inodes = SpinelFS::InodeTable.new(root)
id = handles.add(root["data"].open(SpinelFS::OpenFlags.new(Fcntl::O_RDWR)))
bad = handles.add(BadWriter.new)
replies = []
SpinelFS::Request.new("write", replies, 2, "", 0, 2, 0, id, "no").serve(inodes, handles)
SpinelFS::Request.new("write", replies, 2, "", 0, 2, 0, bad, "no").serve(inodes, handles, false)
SpinelFS::Request.new("write", replies, 2, "", 0, 2, 1, id, "x\0").serve(inodes, handles, false)
raise unless replies == [Errno::EROFS::Errno, Errno::EIO::Errno, [:write, 2]]
raise unless root["data"].pread(3, 0) == "\0x\0"
handles.close_all
puts "Write replies and read-only guard passed"

class SyncHandle < SpinelFS::Handle
  attr_reader :events

  def initialize
    @events = []
  end

  def flush
    @events << :flush
  end

  def fsync(data_only: false)
    @events << (data_only ? :data : :all)
    raise Errno::ENOSPC unless data_only
  end

  def close
    @events << :close
  end
end

sync = SyncHandle.new
id = handles.add(sync)
replies = []
["flush", "fsync", "fsync", "flush", "release"].each_with_index do |op, i|
  SpinelFS::Request.new(op, replies, 2, "", i == 1 ? 1 : 0, 0, 0, id).serve(inodes, handles, false)
end
raise unless replies == [0, 0, Errno::ENOSPC::Errno, 0, 0]
raise unless sync.events == [:flush, :data, :all, :flush, :close]
puts "Flush, fsync and release passed"

# CREATE returns both an entry and a handle. A rejected reply contributes
# neither a kernel lookup nor a live open. The name itself was already made.
module Fuse
  def self.sf_reply_stat(replies, entry, ino, mode, links, size, uid, gid, created_fh, major, minor)
    replies << [entry, ino, created_fh]
    -Errno::ENOENT::Errno
  end
end

root = SpinelFS::MemoryDirectory.new
inodes = SpinelFS::InodeTable.new(root)
handles = SpinelFS::HandleTable.new(inodes)
replies = []
request = SpinelFS::Request.new("create", replies, 1, "new", Fcntl::O_RDWR, 0o600, 0, 0)
request.serve(inodes, handles, false)
raise unless replies == [[1, 2, 1]] && root["new"].permissions == 0o600
begin
  handles.fetch(1)
  raise "abandoned CREATE leaked a handle"
rescue Errno::EBADF
end
inodes.unlink(1, "new")
raise unless inodes[2].nil?
puts "Interrupted create cleanup passed"
