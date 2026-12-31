require "spinelfs/model"

module SpinelFS
  # The table retains every node, so object IDs stay unique for this mount.
  class InodeTable
    def initialize(root)
      raise ArgumentError, "root must be a Directory" unless root.is_a?(Directory)
      @nodes = {}
      @numbers = {}
      @parents = {}
      @links = {}
      register(root, 1)
      # Leave the whole tree editable if any entry fails validation.
      @nodes.each_value { |node| node.seal! if node.is_a?(Directory) }
    end

    def register(node, parent)
      unless node.is_a?(Directory) || node.is_a?(File) || node.is_a?(Symlink)
        raise ArgumentError, "expected a filesystem node"
      end
      raise ArgumentError, "duplicate node or cycle" if @numbers.key?(node.object_id)

      ino = @nodes.size + 1
      @nodes[ino] = node
      @numbers[node.object_id] = ino
      @parents[ino] = parent
      links = 1
      if node.is_a?(Directory)
        links = 2
        names = {}
        node.readdir do |name, child|
          unless name.is_a?(String) && !name.empty? && name != "." && name != ".." &&
                 !name.include?("/") && !name.include?("\0") && !names.key?(name)
            raise ArgumentError, "invalid or duplicate directory entry"
          end
          names[name] = true
          register(child, ino)
          links += 1 if child.is_a?(Directory)
        end
      end
      @links[ino] = links
    end

    def [](ino)
      @nodes[ino]
    end

    def number(node)
      @numbers.fetch(node.object_id)
    end

    def parent(ino)
      @parents.fetch(ino)
    end

    def links(ino)
      @links.fetch(ino)
    end
  end

  # File and directory handles share one ID space. No application method
  # runs under the table lock, including close on an abandoned open.
  class HandleTable
    def initialize
      @lock = Mutex.new
      @handles = {}
      @next_id = 0
    end

    def add(handle)
      unless handle.is_a?(Handle) || handle.is_a?(DirectoryHandle)
        raise TypeError, "invalid open handle"
      end
      @lock.synchronize do
        @next_id += 1
        @handles[@next_id] = handle
        @next_id
      end
    end

    def fetch(id)
      handle = @lock.synchronize { @handles[id] }
      raise Errno::EBADF unless handle
      handle
    end

    def release(id)
      handle = @lock.synchronize { @handles.delete(id) }
      raise Errno::EBADF unless handle
      if handle.is_a?(DirectoryHandle)
        handle.releasedir
      else
        handle.release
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
