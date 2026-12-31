require "spinelfs/model"

module GCSFS
  # All opens of a node refer to the generation seen during LIST.
  class ObjectFile < SpinelFS::File
    attr_reader :size

    def initialize(bucket, name, generation, size)
      @bucket = bucket
      @name = name
      @generation = generation
      @size = size
    end

    def pread(length, offset)
      return "" if length == 0 || offset >= @size
      count = [length, @size - offset].min
      @bucket.read(@name, @generation, @size, offset, count)
    end
  end

  def self.root(bucket, prefix)
    root = SpinelFS::Directory.new
    bucket.each_object(prefix) do |name, generation, size|
      raise "object outside prefix" unless name.start_with?(prefix)
      relative = name.delete_prefix(prefix)
      marker = name.end_with?("/")
      raise "nonempty directory marker: #{name}" if marker && size != 0
      next if marker && relative.empty?
      raise "empty path component: #{name}" if relative.empty? || relative.start_with?("/")

      parts = relative.delete_suffix("/").split("/", -1)
      dir = root
      parts.each_with_index do |part, i|
        if part.empty? || part == "." || part == ".." || part.include?("\0") || part.bytesize > 255
          raise "unrepresentable path: #{name}"
        end

        if i == parts.size - 1 && !marker
          raise "path conflict: #{name}" if dir[part]
          dir[part] = ObjectFile.new(bucket, name, generation, size)
        else
          child = dir[part]
          unless child
            child = SpinelFS::Directory.new
            dir[part] = child
          end
          raise "path conflict: #{name}" unless child.is_a?(SpinelFS::Directory)
          dir = child
        end
      end
    end
    root
  end
end
