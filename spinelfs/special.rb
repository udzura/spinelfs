module SpinelFS
  # Linux supplies the I/O semantics for these inodes. No file handle
  # is opened by SpinelFS when a process connects to a FIFO or socket.
  class SpecialNode < Node
    attr_reader :permissions

    def initialize(permissions: 0o600)
      @permissions = permissions
    end

    def size
      0
    end
  end

  class FIFO < SpecialNode
    def type
      :fifo
    end
  end

  class SocketNode < SpecialNode
    def type
      :socket
    end
  end

  class Device < SpecialNode
    attr_reader :major, :minor

    def initialize(major:, minor:, permissions: 0o600)
      super(permissions: permissions)
      # Linux dev_t has 12 major and 20 minor bits in the kernel.
      unless major.is_a?(Integer) && major.between?(0, 0xfff) &&
             minor.is_a?(Integer) && minor.between?(0, 0xfffff)
        raise ArgumentError, "invalid Linux device number"
      end
      @major = major
      @minor = minor
    end

    def stat
      Stat.new(permissions, size, type: type, nlink: nlink,
               rdev_major: @major, rdev_minor: @minor)
    end
  end

  class CharacterDevice < Device
    def type
      :character_device
    end
  end

  class BlockDevice < Device
    def type
      :block_device
    end
  end
end
