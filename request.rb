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

  def status(number)
    Fuse.fuse_reply_err(take, number)
  end

  def attributes(ino, entry)
    dir = ino == ROOT
    size = dir ? 0 : contents(ino).bytesize
    Fuse.sf_reply_stat(take, entry, ino, dir ? DIRECTORY : REGULAR,
                       dir ? 2 : 1, size, Process.uid, Process.gid)
  end

  def lookup
    return status(Errno::ENOTDIR::Errno) unless @ino == ROOT
    case @name
    when "hello" then attributes(HELLO, 1)
    when "world" then attributes(WORLD, 1)
    else status(Errno::ENOENT::Errno)
    end
  end

  def readdir
    return status(Errno::ENOTDIR::Errno) unless @ino == ROOT
    return status(Errno::EINVAL::Errno) if @offset < 0
    return Fuse.fuse_reply_buf(take, "", 0) if @size == 0
    # Each cookie indexes the next entry. Never return a partial dirent.
    capacity = [@size, 4096].min
    buf = IO::Buffer.new(capacity)
    used = 0
    inodes = [ROOT, ROOT, HELLO, WORLD]
    [".", "..", "hello", "world"].each_with_index do |name, i|
      next if i < @offset
      ino = inodes[i]
      mode = ino == ROOT ? DIRECTORY : REGULAR
      len = Fuse.sf_add_direntry(@req, buf, capacity, used, name, ino, mode, i + 1)
      break if used + len > capacity
      used += len
    end
    data = buf.get_string(0, used)
    Fuse.fuse_reply_buf(take, data, used)
  end

  # Test-only rendezvous on a separate filesystem. Each marker identifies
  # the OS thread that actually entered this READ handler.
  def wait_at_gate
    gate = ENV["SPINELFS_GATE"]
    return true unless gate
    return true if File.exist?("#{gate}/release")
    name = @ino == HELLO ? "hello" : "world"
    marker = "#{gate}/#{name}.entered"
    File.write(marker, "#{LibC.gettid}\n") unless File.exist?(marker)
    if @ino == HELLO
      until File.exist?("#{gate}/release")
        return false if $stop.closed?
        sleep 0.01
      end
    end
    true
  end

  def read
    return status(Errno::EISDIR::Errno) if @ino == ROOT
    return status(Errno::EINVAL::Errno) if @offset < 0
    return status(Errno::EINTR::Errno) unless wait_at_gate
    data = contents(@ino).byteslice(@offset, @size) || ""
    Fuse.fuse_reply_buf(take, data, data.bytesize)
  end

  def handle
    if @op == "forget"
      # Static inodes live for the whole session, independent of lookup counts.
      Fuse.fuse_reply_none(take)
      return 0
    end
    return status(Errno::ENOENT::Errno) unless @ino == ROOT || @ino == HELLO || @ino == WORLD

    case @op
    when "lookup" then lookup
    when "getattr" then attributes(@ino, 0)
    when "readdir" then readdir
    when "open"
      return status(Errno::EISDIR::Errno) if @ino == ROOT
      return status(Errno::EROFS::Errno) unless (@flags & Fcntl::O_ACCMODE) == Fcntl::O_RDONLY
      Fuse.sf_reply_open(take, 1) # direct_io bypasses the page cache
    when "read" then read
    when "write" then status(Errno::EROFS::Errno)
    when "release" then status(0)
    else status(Errno::ENOSYS::Errno)
    end
  end

  def serve
    result = handle
    warn "#{@op} reply failed: #{result}" if result < 0
  rescue StandardError => e
    status(Errno::EIO::Errno) unless @replied
    warn "#{@op}: #{e.message}"
  end
end
