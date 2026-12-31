require "fcntl"
require "spinelfs/tables"

module SpinelFS
  class Request
    TYPE_BITS = { directory: 0o040000, file: 0o100000, symlink: 0o120000 }.freeze

    def initialize(op, req, ino, name, flags, size, offset, fh)
      @op = op
      @req = req
      @ino = ino
      @name = name
      @flags = flags
      @size = size
      @offset = offset
      @fh = fh
      @replied = false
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

    def attributes(inodes, node, entry)
      stat = node.getattr
      # FFI conversion happens after take. Reject bad application values
      # while the request can still receive an error reply.
      size = stat.size
      unless size.is_a?(Integer) && size >= 0 && size <= 0x7fff_ffff_ffff_ffff
        raise Errno::EIO
      end
      ino = inodes.number(node)
      mode = TYPE_BITS.fetch(node.type) | (stat.permissions & 0o7777)
      links = inodes.links(ino)
      Fuse.sf_reply_stat(take, entry, ino, mode, links, size, Process.uid, Process.gid)
    end

    def open_handle(handles, handle, direct_io)
      id = handles.add(handle)
      accepted = false
      begin
        result = Fuse.sf_reply_open(take, direct_io, id)
        accepted = result == 0
        result
      ensure
        # An interrupted open gets no subsequent RELEASE from the kernel.
        handles.release(id) unless accepted
      end
    end

    def read(handle)
      return status(Errno::EINVAL::Errno) if @offset < 0
      data = handle.read(@size, @offset)
      raise Errno::EIO unless data.is_a?(String)
      length = data.bytesize
      raise Errno::EIO if length > @size
      Fuse.fuse_reply_buf(take, data, length)
    end

    def entries(inodes, handle)
      yield ".", @ino, 0o040000
      yield "..", inodes.parent(@ino), 0o040000
      handle.readdir do |name, child|
        yield name, inodes.number(child), TYPE_BITS.fetch(child.type)
      end
    end

    def readdir(inodes, handle)
      return status(Errno::EINVAL::Errno) if @offset < 0
      return Fuse.fuse_reply_buf(take, "", 0) if @size == 0
      # Each cookie indexes the next entry. Never return a partial dirent.
      capacity = [@size, 4096].min
      buf = IO::Buffer.new(capacity)
      used = 0
      index = 0
      entries(inodes, handle) do |name, ino, mode|
        index += 1
        next if index <= @offset
        len = Fuse.sf_add_direntry(@req, buf, capacity, used, name, ino, mode, index)
        break if used + len > capacity
        used += len
      end
      data = buf.get_string(0, used)
      Fuse.fuse_reply_buf(take, data, used)
    end

    def handle(inodes, handles)
      if @op == "forget"
        Fuse.fuse_reply_none(take)
        return 0
      end
      node = inodes[@ino]
      return status(Errno::ENOENT::Errno) unless node

      case @op
      when "lookup"
        return status(Errno::ENOTDIR::Errno) unless node.is_a?(Directory)
        child = node.lookup(@name)
        return status(Errno::ENOENT::Errno) unless child
        attributes(inodes, child, 1)
      when "getattr" then attributes(inodes, node, 0)
      when "readlink"
        return status(Errno::EINVAL::Errno) unless node.is_a?(Symlink)
        target = node.readlink
        raise Errno::EIO unless target.is_a?(String) && !target.empty? && !target.include?("\0")
        Fuse.fuse_reply_readlink(take, target)
      when "opendir"
        return status(Errno::ENOTDIR::Errno) unless node.is_a?(Directory)
        open_handle(handles, node.opendir, 0)
      when "readdir" then readdir(inodes, handles.fetch(@fh))
      when "open"
        return status(Errno::EISDIR::Errno) unless node.is_a?(File)
        return status(Errno::EROFS::Errno) unless (@flags & Fcntl::O_ACCMODE) == Fcntl::O_RDONLY
        open_handle(handles, node.open, 1) # direct_io bypasses the page cache
      when "read" then read(handles.fetch(@fh))
      when "write" then status(Errno::EROFS::Errno)
      when "release", "releasedir"
        handles.release(@fh)
        status(0)
      else status(Errno::ENOSYS::Errno)
      end
    end

    def serve(inodes, handles)
      result = handle(inodes, handles)
      warn "#{@op} reply failed: #{result}" if result < 0
    rescue SystemCallError => e
      status(e.errno || Errno::EIO::Errno) unless @replied
    rescue StandardError => e
      status(Errno::EIO::Errno) unless @replied
      warn "#{@op}: #{e.message}"
    end
  end
end
