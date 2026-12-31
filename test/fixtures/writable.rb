require "spinelfs"

class TrackedHandle < SpinelFS::DefaultHandle
  def pwrite(data, offset)
    @wrote = true
    super(data, offset)
  end

  def flush
    @flushed = true
  end

  def fsync(data_only: false)
    @synced = !data_only
  end

  def close
    File.write(ENV.fetch("SPINELFS_EVENTS"), "#{@wrote} #{@synced} #{@flushed}")
  end
end

class TrackedFile < SpinelFS::MemoryFile
  def open(flags)
    return super(flags) unless flags.writable?
    TrackedHandle.new(self)
  end
end

root = SpinelFS::MemoryDirectory.new
root["hello"] = SpinelFS::StringFile.new("hello\n")
root["alias"] = root["hello"]
root["link"] = SpinelFS::Symlink.new("hello")
root["dangling"] = SpinelFS::Symlink.new("missing")
root["data"] = SpinelFS::MemoryFile.new("initial data", permissions: 0o644)
root["tracked"] = TrackedFile.new("", permissions: 0o644)
root["pipe"] = SpinelFS::FIFO.new(permissions: 0o600)
root["socket"] = SpinelFS::SocketNode.new(permissions: 0o600)
root["char"] = SpinelFS::CharacterDevice.new(major: 1, minor: 3, permissions: 0o600)
root["block"] = SpinelFS::BlockDevice.new(major: 8, minor: 0, permissions: 0o600)

SpinelFS.mount(root, at: ARGV.fetch(0), read_only: false)
