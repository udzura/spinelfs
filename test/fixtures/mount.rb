require "spinelfs"

class VersionHandle < SpinelFS::StringHandle
  def initialize(version)
    @version = version
    super("v#{version}")
  end

  def close
    gate = ENV.fetch("SPINELFS_GATE")
    File.write("#{gate}/closed-#{@version}", "")
  end
end

class VersionFile < SpinelFS::File
  def initialize
    @version = 0
  end

  def getattr
    SpinelFS::Stat.new(0o400, 2)
  end

  def open(flags)
    @version += 1
    VersionHandle.new(@version)
  end
end

class FailingFile < SpinelFS::File
  def size
    2
  end

  def pread(length, offset)
    raise Errno::EACCES if offset == 0
    raise "intentional error for the EIO test"
  end
end

root = SpinelFS::Directory.new
root["version"] = VersionFile.new
root["errors"] = FailingFile.new
many = SpinelFS::Directory.new
512.times do |i|
  many["entry-#{i}"] = SpinelFS::StringFile.new("a\0\xffz")
end
root["many"] = many

SpinelFS.mount(root, at: ARGV.fetch(0))
