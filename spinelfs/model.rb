module SpinelFS
  class Stat
    attr_reader :permissions, :size

    def initialize(permissions, size)
      @permissions = permissions
      @size = size
    end
  end

  class Node
    def stat
      Stat.new(permissions, size)
    end

    def getattr
      stat
    end
  end

  class Directory < Node
    def initialize
      @entries = {}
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
      @entries[name] = node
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
  end

  class File < Node
    def permissions
      0o444
    end

    def open
      DefaultHandle.new(self)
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
      @directory = directory
    end

    def readdir(&block)
      @directory.readdir(&block)
    end

    def close
    end

    def releasedir
      close
    end
  end
end
