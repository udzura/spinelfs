require "fuse"
require "fcntl"

class Request
  ROOT = 1
  HELLO = 2
  WORLD = 3
  DIRECTORY = 0o040555
  REGULAR = 0o100444

  def initialize(op, req, ino, name, flags, size, offset)
    @op = op
    @req = req
    @ino = ino
    @name = name
    @flags = flags
    @size = size
    @offset = offset
    @replied = false
  end

  def contents(ino)
    ino == HELLO ? "Hello from Spinel!\n" : "World from Spinel!\n"
  end

  # A reply consumes fuse_req_t even if the kernel rejects it.
  def take
    raise "duplicate reply" if @replied
    @replied = true
    @req
  end

  def error(number)
    Fuse.fuse_reply_err(take, number)
  end

  def attributes(ino, entry)
    dir = ino == ROOT
    size = dir ? 0 : contents(ino).bytesize
    Fuse.sf_reply_stat(take, entry, ino, dir ? DIRECTORY : REGULAR,
                       dir ? 2 : 1, size, Process.uid, Process.gid)
  end

  def lookup
    return error(Errno::ENOTDIR::Errno) unless @ino == ROOT
    case @name
    when "hello" then attributes(HELLO, 1)
    when "world" then attributes(WORLD, 1)
    else error(Errno::ENOENT::Errno)
    end
  end

  def readdir
    return error(Errno::ENOTDIR::Errno) unless @ino == ROOT
    return error(Errno::EINVAL::Errno) if @offset < 0
    # Each cookie indexes the next entry. Never return a partial dirent.
    capacity = [@size, 4096].min
    buf = IO::Buffer.new(capacity)
    used = 0
    [".", "..", "hello", "world"].each_with_index do |name, i|
      next if i < @offset
      ino = i < 2 ? ROOT : i
      mode = ino == ROOT ? DIRECTORY : REGULAR
      len = Fuse.sf_add_direntry(@req, buf, capacity, used, name, ino, mode, i + 1)
      break if used + len > capacity
      used += len
    end
    data = buf.get_string(0, used)
    Fuse.fuse_reply_buf(take, data, used)
  end

  def read
    return error(Errno::EISDIR::Errno) if @ino == ROOT
    return error(Errno::EINVAL::Errno) if @offset < 0
    data = contents(@ino).byteslice(@offset, @size) || ""
    Fuse.fuse_reply_buf(take, data, data.bytesize)
  end

  def handle
    if @op == "forget"
      # Static inodes live for the whole session, independent of lookup counts.
      Fuse.fuse_reply_none(take)
      return 0
    end
    return error(Errno::ENOENT::Errno) unless @ino == ROOT || @ino == HELLO || @ino == WORLD

    case @op
    when "lookup" then lookup
    when "getattr" then attributes(@ino, 0)
    when "readdir" then readdir
    when "open"
      return error(Errno::EISDIR::Errno) if @ino == ROOT
      return error(Errno::EROFS::Errno) unless (@flags & Fcntl::O_ACCMODE) == Fcntl::O_RDONLY
      Fuse.sf_reply_open(take, 1) # direct_io bypasses the page cache
    when "read" then read
    when "write" then error(Errno::EROFS::Errno)
    when "release" then error(0)
    else error(Errno::ENOSYS::Errno)
    end
  end

  def serve
    result = handle
    warn "#{@op} reply failed: #{result}" if result < 0
  rescue StandardError => e
    error(Errno::EIO::Errno) unless @replied
    warn "#{@op}: #{e.message}"
  end
end
