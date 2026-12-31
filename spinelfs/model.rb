module SpinelFS
  class Stat
    attr_reader :permissions, :size, :type, :nlink, :rdev_major, :rdev_minor

    def initialize(permissions, size, type: :file, nlink: 1, rdev_major: 0, rdev_minor: 0)
      @rdev_major = rdev_major
      @rdev_minor = rdev_minor
      @nlink = nlink
      @type = type
      @permissions = permissions
      @size = size
    end
  end

  class Node
    def stat
      Stat.new(permissions, size, type: type, nlink: nlink)
    end

    def getattr
      stat
    end

    # Count names in the Ruby tree even before mounting. The kernel's
    # counts are scoped to its mount, including custom directory listings.
    def nlink
      @nlink || 0
    end

    protected

    def change_links(delta)
      @nlink = nlink + delta
    end
  end

  class Directory < Node
    def type
      :directory
    end

    def initialize
      @entries = {}
      @nlink = 2
    end

    def permissions
      0o555
    end

    def size
      0
    end

    def [](name)
      @entries[name]
    end

    def []=(name, node)
      store_entry(name, node)
    end

    def seal!
      @entries.freeze
    end

    def lookup(name)
      self[name]
    end

    def each_pair(&block)
      @entries.each_pair(&block)
    end

    def readdir(&block)
      each_pair(&block)
    end

    def opendir
      DirectoryHandle.new(self)
    end

    protected

    def store_entry(name, node)
      old = @entries[name]
      @entries[name] = node
      count_entry(old, -1) if old
      count_entry(node, 1)
      node
    end

    def remove_entry(name)
      node = @entries.delete(name)
      count_entry(node, -1)
      node
    end

    def count_entry(node, delta)
      if node.is_a?(Directory)
        change_links(delta)
      elsif node.is_a?(Node)
        node.change_links(delta)
      end
    end
  end

  class File < Node
    def type
      :file
    end

    def permissions
      0o444
    end

    def open(flags)
      DefaultHandle.new(self)
    end

    def pwrite(data, offset)
      raise Errno::EACCES
    end

    def append(data)
      raise Errno::EOPNOTSUPP
    end

    def truncate(size)
      raise Errno::EACCES
    end

    def fsync(data_only: false)
      raise Errno::EOPNOTSUPP
    end
  end

  class Symlink < Node
    attr_reader :target

    def initialize(target)
      raise ArgumentError, "invalid symlink target" if target.empty? || target.include?("\0")
      @target = target.dup.freeze
    end

    def type
      :symlink
    end

    def permissions
      0o777
    end

    def size
      target.bytesize
    end

    def readlink
      target
    end
  end

  class StringFile < File
    def initialize(data)
      @data = data.dup.freeze
    end

    def size
      @data.bytesize
    end

    def pread(length, offset)
      @data.byteslice(offset, length) || ""
    end
  end

  class Handle
    def read(length, offset)
      pread(length, offset)
    end

    def write(data, offset)
      pwrite(data, offset)
    end

    def pwrite(data, offset)
      raise Errno::EBADF
    end

    def append(data)
      raise Errno::EOPNOTSUPP
    end

    def truncate(size)
      raise Errno::EOPNOTSUPP
    end

    def flush
    end

    def fsync(data_only: false)
      raise Errno::EOPNOTSUPP
    end

    def close
    end

    def release
      close
    end
  end

  class DefaultHandle < Handle
    def initialize(file)
      @file = file
    end

    def pread(length, offset)
      @file.pread(length, offset)
    end

    def pwrite(data, offset)
      @file.pwrite(data, offset)
    end

    def append(data)
      @file.append(data)
    end

    def truncate(size)
      @file.truncate(size)
    end

    def fsync(data_only: false)
      @file.fsync(data_only: data_only)
    end
  end

  class StringHandle < Handle
    def initialize(data)
      @data = data
    end

    def pread(length, offset)
      @data.byteslice(offset, length) || ""
    end
  end

  class DirectoryHandle
    def initialize(directory)
      # Cookies index this open's snapshot, even across rename and unlink.
      @entries = []
      directory.readdir { |name, node| @entries << [name, node] }
    end

    def readdir
      @entries.each { |name, node| yield name, node }
    end

    def close
    end

    def releasedir
      close
    end
  end
end

require "spinelfs/writable"
require "spinelfs/special"
require "spinelfs/directory"
