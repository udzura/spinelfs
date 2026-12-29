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

  def open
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
