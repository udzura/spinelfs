require "fcntl"

module SpinelFS
  class OpenFlags
    def initialize(flags)
      raise TypeError, "expected integer open flags" unless flags.is_a?(Integer)
      @flags = flags
    end

    def to_i
      @flags
    end

    def readable?
      mode = @flags & Fcntl::O_ACCMODE
      mode == Fcntl::O_RDONLY || mode == Fcntl::O_RDWR
    end

    def writable?
      mode = @flags & Fcntl::O_ACCMODE
      mode == Fcntl::O_WRONLY || mode == Fcntl::O_RDWR
    end

    def append?
      (@flags & Fcntl::O_APPEND) != 0
    end

    def truncate?
      (@flags & Fcntl::O_TRUNC) != 0
    end

    def nonblock?
      (@flags & Fcntl::O_NONBLOCK) != 0
    end
  end

  class MemoryFile < File
    # Holes cost real memory in the backing string. Bound growth before padding.
    DEFAULT_MAX_SIZE = 64 * 1024 * 1024

    attr_reader :permissions

    def initialize(data = "", permissions: 0o644, max_size: DEFAULT_MAX_SIZE)
      raise ArgumentError, "invalid size limit" unless max_size.is_a?(Integer) && max_size >= 0
      @data = data.b
      raise Errno::EFBIG if @data.bytesize > max_size
      @permissions = permissions
      @max_size = max_size
      @lock = Mutex.new
    end

    def size
      @lock.synchronize { @data.bytesize }
    end

    # Writes have already reached the in-memory backing store.
    def fsync(data_only: false)
    end

    def pread(length, offset)
      raise Errno::EINVAL if length < 0 || offset < 0
      @lock.synchronize { @data.byteslice(offset, length) || "".b }
    end

    def pwrite(data, offset)
      raise Errno::EINVAL if offset < 0
      bytes = data.b
      length = bytes.bytesize
      return 0 if length == 0
      raise Errno::EFBIG if offset > @max_size - length

      @lock.synchronize do
        gap = offset - @data.bytesize
        @data << "\0" * gap if gap > 0
        @data[offset, length] = bytes
      end
      length
    end

    def append(data)
      bytes = data.b
      length = bytes.bytesize
      # Find EOF and write under one lock, even across independent opens.
      @lock.synchronize do
        raise Errno::EFBIG if @data.bytesize > @max_size - length
        @data << bytes
      end
      length
    end

    def truncate(length)
      raise Errno::EINVAL if length < 0
      raise Errno::EFBIG if length > @max_size
      @lock.synchronize do
        gap = length - @data.bytesize
        if gap > 0
          @data << "\0" * gap
        elsif gap < 0
          @data = @data.byteslice(0, length)
        end
      end
      nil
    end
  end
end
