module SpinelFS
  class MemoryDirectory < Directory
    RENAME_NOREPLACE = 1

    attr_reader :permissions

    def initialize(permissions: 0o755)
      super()
      @permissions = permissions
      @sealed = false
    end

    # After mounting, every change must also update the inode table.
    def seal!
      @sealed = true
    end

    def []=(name, node)
      raise FrozenError, "mounted directory" if @sealed
      super(name, node)
    end

    def create(name, permissions, flags)
      check_new_name(name)
      file = MemoryFile.new("", permissions: permissions)
      handle = file.open(flags)
      store_entry(name, file)
      [file, handle]
    end

    def mkdir(name, permissions = 0o755)
      check_new_name(name)
      store_entry(name, MemoryDirectory.new(permissions: permissions))
    end

    def mknod(name, type, permissions, device = nil)
      check_new_name(name)
      node = case type
             when :file then MemoryFile.new("", permissions: permissions)
             when :fifo then FIFO.new(permissions: permissions)
             when :socket then SocketNode.new(permissions: permissions)
             when :character_device, :block_device
               raise Errno::EINVAL unless device && device.size == 2
               if type == :character_device
                 CharacterDevice.new(major: device[0], minor: device[1], permissions: permissions)
               else
                 BlockDevice.new(major: device[0], minor: device[1], permissions: permissions)
               end
             else raise Errno::EINVAL
             end
      store_entry(name, node)
    end

    def link(name, node)
      check_new_name(name)
      raise Errno::EPERM if node.is_a?(Directory)
      raise Errno::EINVAL unless node.is_a?(Node)
      store_entry(name, node)
    end

    def symlink(target, name)
      check_new_name(name)
      raise Errno::ENOENT if target.empty?
      raise Errno::EINVAL if target.include?("\0")
      store_entry(name, Symlink.new(target))
    end

    def unlink(name)
      node = @entries[name]
      raise Errno::ENOENT unless node
      raise Errno::EISDIR if node.is_a?(Directory)
      remove_entry(name)
    end

    def rmdir(name)
      node = @entries[name]
      raise Errno::ENOENT unless node
      raise Errno::ENOTDIR unless node.is_a?(Directory)
      node.readdir { raise Errno::ENOTEMPTY }
      remove_entry(name)
    end

    # Validate both ends before mutating either. Return the displaced node.
    def rename(name, new_parent, new_name, flags = 0)
      raise Errno::EINVAL unless flags == 0 || flags == RENAME_NOREPLACE
      raise Errno::ENOTDIR unless new_parent.is_a?(Directory)
      raise Errno::EROFS unless new_parent.is_a?(MemoryDirectory)
      node = @entries[name]
      raise Errno::ENOENT unless node
      check_name(new_name)
      target = new_parent[new_name]
      raise Errno::EEXIST if target && flags == RENAME_NOREPLACE
      return nil if node.equal?(target)
      if node.is_a?(Directory)
        raise Errno::EINVAL if contains?(node, new_parent)
        if target
          raise Errno::ENOTDIR unless target.is_a?(Directory)
          target.readdir { raise Errno::ENOTEMPTY }
        end
      elsif target.is_a?(Directory)
        raise Errno::EISDIR
      end
      new_parent.store_entry(new_name, node)
      remove_entry(name)
      target
    end

    private

    def check_new_name(name)
      check_name(name)
      raise Errno::EEXIST if @entries.key?(name)
    end

    def check_name(name)
      unless name.is_a?(String) && !name.empty? && name != "." && name != ".." &&
             !name.include?("/") && !name.include?("\0")
        raise Errno::EINVAL
      end
      raise Errno::ENAMETOOLONG if name.bytesize > 255
    end

    def contains?(dir, target)
      return true if dir.equal?(target)
      dir.readdir do |_name, child|
        return true if child.is_a?(Directory) && contains?(child, target)
      end
      false
    end
  end
end
