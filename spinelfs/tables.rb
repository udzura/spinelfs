require "spinelfs/model"

module SpinelFS
  class InodeTable
    class Entry
      attr_reader :node
      attr_accessor :parent, :links, :lookups, :pins

      def initialize(node, parent)
        @node = node
        @parent = parent
        @links = node.is_a?(Directory) ? 2 : 1
        @lookups = 0
        @pins = 0
      end
    end

    def initialize(root)
      raise ArgumentError, "root must be a Directory" unless root.is_a?(Directory)
      @lock = Mutex.new
      @entries = {}
      @numbers = {}
      @next_ino = 0
      register(root, 1)
      # Leave the whole tree editable if any entry fails validation.
      @entries.each_value { |e| e.node.seal! if e.node.is_a?(Directory) }
    end

    # Callers hold this lock across each namespace operation and its reply.
    def synchronize(&block)
      @lock.synchronize(&block)
    end

    def register(node, parent)
      raise ArgumentError, "expected a Node" unless node.is_a?(Node)
      existing = @numbers[node.object_id]
      if existing
        raise ArgumentError, "duplicate directory or cycle" if node.is_a?(Directory)
        @entries[existing].links += 1
        return node
      end

      @next_ino += 1
      ino = @next_ino
      @entries[ino] = Entry.new(node, parent)
      @numbers[node.object_id] = ino
      if node.is_a?(Directory)
        @entries[parent].links += 1 unless ino == 1
        names = {}
        node.readdir do |name, child|
          unless name.is_a?(String) && !name.empty? && name != "." && name != ".." &&
                 !name.include?("/") && !name.include?("\0") && !names.key?(name)
            raise ArgumentError, "invalid or duplicate directory entry"
          end
          names[name] = true
          register(child, ino)
        end
      end
      node
    end

    def [](ino)
      entry = @entries[ino]
      entry && entry.node
    end

    def number(node)
      @numbers.fetch(node.object_id)
    end

    def parent(ino)
      @entries.fetch(ino).parent
    end

    def links(ino)
      @entries.fetch(ino).links
    end

    def create(ino, name, permissions, flags)
      file, handle = mutable(ino).create(name, permissions, flags)
      register(file, ino)
      [file, handle]
    end

    def mkdir(ino, name, permissions = 0o755)
      child = mutable(ino).mkdir(name, permissions)
      child.seal!
      register(child, ino)
    end

    def mknod(ino, name, type, permissions, device = nil)
      register(mutable(ino).mknod(name, type, permissions, device), ino)
    end

    def link(ino, name, target_ino)
      node = self[target_ino]
      raise Errno::ENOENT unless node && links(target_ino) > 0
      register(mutable(ino).link(name, node), ino)
    end

    def symlink(ino, target, name)
      register(mutable(ino).symlink(target, name), ino)
    end

    def unlink(ino, name)
      detach(ino, mutable(ino).unlink(name))
    end

    def rmdir(ino, name)
      detach(ino, mutable(ino).rmdir(name))
    end

    def rename(ino, name, new_parent, new_name, flags = 0)
      dir = mutable(ino)
      node = dir[name]
      replaced = dir.rename(name, mutable(new_parent), new_name, flags)
      detach(new_parent, replaced) if replaced
      if ino != new_parent && node.is_a?(Directory)
        @entries[ino].links -= 1
        @entries[new_parent].links += 1
        @entries[number(node)].parent = new_parent
      end
    end

    # Kernel name lookups and open handles have independent lifetimes.
    def remember(ino)
      @entries.fetch(ino).lookups += 1
    end

    def forget(ino, count)
      entry = @entries[ino]
      return unless entry
      entry.lookups = [entry.lookups - count, 0].max
      collect(ino, entry)
    end

    def pin(ino)
      @entries.fetch(ino).pins += 1
    end

    def unpin(ino)
      entry = @entries.fetch(ino)
      entry.pins -= 1
      collect(ino, entry)
    end

    private

    def mutable(ino)
      dir = self[ino]
      raise Errno::ENOENT unless dir && links(ino) > 0
      raise Errno::ENOTDIR unless dir.is_a?(Directory)
      raise Errno::EROFS unless dir.is_a?(MemoryDirectory)
      dir
    end

    def detach(parent, node)
      ino = number(node)
      entry = @entries.fetch(ino)
      if node.is_a?(Directory)
        @entries[parent].links -= 1
        entry.links = 0
      else
        entry.links -= 1
      end
      collect(ino, entry)
    end

    def collect(ino, entry)
      return unless entry.links == 0 && entry.lookups == 0 && entry.pins == 0
      @numbers.delete(entry.node.object_id)
      @entries.delete(ino)
    end
  end

  # File and directory handles share one ID space. Never run application
  # methods or acquire the namespace lock while holding the handle lock.
  class HandleTable
    def initialize(inodes = nil)
      @inodes = inodes
      @lock = Mutex.new
      @handles = {}
      @next_id = 0
    end

    # Called under the namespace lock. A snapshot must keep its original
    # inode numbers even after an unlink and FORGET.
    def add(handle, ino = nil)
      unless handle.is_a?(Handle) || handle.is_a?(DirectoryHandle)
        raise TypeError, "invalid open handle"
      end
      pins = []
      if @inodes && ino
        pins << ino
        if handle.is_a?(DirectoryHandle)
          handle.readdir { |_name, child| pins << @inodes.number(child) }
        end
        pins.each { |id| @inodes.pin(id) }
      end
      @lock.synchronize do
        @next_id += 1
        @handles[@next_id] = [handle, pins]
        @next_id
      end
    end

    def fetch(id)
      pair = @lock.synchronize { @handles[id] }
      raise Errno::EBADF unless pair
      pair[0]
    end

    # Called outside the namespace lock, including abandoned OPEN replies.
    def release(id)
      pair = @lock.synchronize { @handles.delete(id) }
      raise Errno::EBADF unless pair
      handle, pins = pair
      begin
        if handle.is_a?(DirectoryHandle)
          handle.releasedir
        else
          handle.release
        end
      ensure
        @inodes.synchronize { pins.each { |ino| @inodes.unpin(ino) } } if @inodes
      end
    end

    # Called after both workers have joined.
    def close_all
      @handles.keys.each do |id|
        begin
          release(id)
        rescue StandardError => e
          warn "close: #{e.message}"
        end
      end
    end
  end
end
