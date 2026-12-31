require "fcntl"
require "spinelfs/tables"

module SpinelFS
  class Request
    TYPE_BITS = {
      fifo: 0o010000, character_device: 0o020000, directory: 0o040000,
      block_device: 0o060000, file: 0o100000, symlink: 0o120000, socket: 0o140000
    }.freeze

    def initialize(op, req, ino, name, flags, size, offset, fh, payload = "")
      @op = op
      @req = req
      @ino = ino
      @name = name
      @flags = flags
      @size = size
      @offset = offset
      @fh = fh
      @payload = payload
      @abandoned = 0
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

    def attributes(inodes, node, entry, created_fh = 0)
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
      major = stat.rdev_major
      minor = stat.rdev_minor
      unless major.is_a?(Integer) && major.between?(0, 0xfff) &&
             minor.is_a?(Integer) && minor.between?(0, 0xfffff)
        raise Errno::EIO
      end
      result = Fuse.sf_reply_stat(take, entry, ino, mode, links, size,
                                  Process.uid, Process.gid, created_fh, major, minor)
      inodes.remember(ino) if result == 0 && entry == 1
      result
    end

    def open_handle(handles, handle, direct_io, truncate = false)
      @abandoned = handles.add(handle, @ino)
      handle.truncate(0) if truncate
      result = Fuse.sf_reply_open(take, direct_io, @abandoned)
      @abandoned = 0 if result == 0
      result
    end

    def create(inodes, handles)
      node, handle = inodes.create(@ino, @name, @size, OpenFlags.new(@flags))
      @abandoned = handles.add(handle, inodes.number(node))
      result = attributes(inodes, node, 1, @abandoned)
      @abandoned = 0 if result == 0
      result
    end

    def read(handle)
      return status(Errno::EINVAL::Errno) if @offset < 0
      data = handle.read(@size, @offset)
      raise Errno::EIO unless data.is_a?(String)
      length = data.bytesize
      raise Errno::EIO if length > @size
      Fuse.fuse_reply_buf(take, data, length)
    end

    def write(handle)
      raise Errno::EINVAL if @offset < 0
      data = @payload
      raise Errno::EIO unless data.bytesize == @size
      count = if (@flags & Fcntl::O_APPEND) != 0
        handle.append(data)
      else
        handle.write(data, @offset)
      end
      raise Errno::EIO unless count.is_a?(Integer) && count.between?(0, @size)
      Fuse.fuse_reply_write(take, count)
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

    # File I/O and close may block. They use a pinned handle and never
    # take the namespace lock while running application code.
    def handle(inodes, handles, read_only)
      case @op
      when "read" then read(handles.fetch(@fh))
      when "write"
        raise Errno::EROFS if read_only
        write(handles.fetch(@fh))
      when "flush"
        handles.fetch(@fh).flush
        status(0)
      when "fsync"
        handles.fetch(@fh).fsync(data_only: @flags != 0)
        status(0)
      when "release", "releasedir"
        handles.release(@fh)
        status(0)
      else
        begin
          inodes.synchronize { namespace(inodes, handles, read_only) }
        ensure
          # No RELEASE follows a rejected OPEN or CREATE reply.
          handles.release(@abandoned) unless @abandoned == 0
        end
      end
    end

    def namespace(inodes, handles, read_only)
      if @op == "forget"
        inodes.forget(@ino, @size)
        Fuse.fuse_reply_none(take)
        return 0
      end
      node = inodes[@ino]
      return status(Errno::ENOENT::Errno) unless node

      case @op
      when "create"
        raise Errno::EROFS if read_only
        create(inodes, handles)
      when "mknod"
        raise Errno::EROFS if read_only
        type = TYPE_BITS.key(@flags)
        device = [@offset, @fh] if type == :character_device || type == :block_device
        attributes(inodes, inodes.mknod(@ino, @name, type, @size, device), 1)
      when "mkdir"
        raise Errno::EROFS if read_only
        attributes(inodes, inodes.mkdir(@ino, @name, @size), 1)
      when "link"
        raise Errno::EROFS if read_only
        attributes(inodes, inodes.link(@ino, @name, @offset), 1)
      when "symlink"
        raise Errno::EROFS if read_only
        attributes(inodes, inodes.symlink(@ino, @payload, @name), 1)
      when "unlink"
        raise Errno::EROFS if read_only
        inodes.unlink(@ino, @name)
        status(0)
      when "rmdir"
        raise Errno::EROFS if read_only
        inodes.rmdir(@ino, @name)
        status(0)
      when "rename"
        raise Errno::EROFS if read_only
        inodes.rename(@ino, @name, @offset, @payload, @flags)
        status(0)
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
        flags = OpenFlags.new(@flags)
        if flags.writable? || flags.truncate?
          raise Errno::EROFS if read_only
          raise Errno::EACCES if (node.getattr.permissions & 0o222) == 0
        end
        open_handle(handles, node.open(flags), 1, flags.truncate?)
      when "setattr"
        raise Errno::EROFS if read_only
        raise Errno::EINVAL unless node.is_a?(File) && @offset >= 0
        raise Errno::EACCES if (node.getattr.permissions & 0o222) == 0
        target = @fh == 0 ? node : handles.fetch(@fh)
        target.truncate(@offset)
        attributes(inodes, node, 0)
      else status(Errno::ENOSYS::Errno)
      end
    end

    def serve(inodes, handles, read_only = true)
      result = handle(inodes, handles, read_only)
      warn "#{@op} reply failed: #{result}" if result < 0
    rescue SystemCallError => e
      status(e.errno || Errno::EIO::Errno) unless @replied
    rescue StandardError => e
      status(Errno::EIO::Errno) unless @replied
      warn "#{@op}: #{e.message}"
    end
  end
end
