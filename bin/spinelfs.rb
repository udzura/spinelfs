require "spinelfs"

module LibC
  ffi_func :gettid, [], :int
end

# The integration test suspends one reader on a separate filesystem.
class GreetingFile < SpinelFS::StringFile
  def initialize(name, data)
    super(data)
    @name = name
  end

  def pread(length, offset)
    gate = ENV["SPINELFS_GATE"]
    if gate && !File.exist?("#{gate}/release")
      marker = "#{gate}/#{@name}.entered"
      File.write(marker, "#{LibC.gettid}\n") unless File.exist?(marker)
      if @name == "hello"
        until File.exist?("#{gate}/release")
          raise Errno::EINTR if SpinelFS::Session.stopping?
          sleep 0.01
        end
      end
    end
    super(length, offset)
  end
end

abort "usage: spinelfs MOUNTPOINT" unless ARGV.size == 1
root = SpinelFS::Directory.new
root["hello"] = GreetingFile.new("hello", "Hello from Spinel!\n")
root["world"] = GreetingFile.new("world", "World from Spinel!\n")
SpinelFS.mount(root, at: ARGV.fetch(0))
