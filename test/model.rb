require "spinelfs/model"

read_flags = SpinelFS::OpenFlags.new(Fcntl::O_RDONLY)

class ZeroFile < SpinelFS::File
  attr_reader :size

  def initialize(size)
    @size = size
  end

  def pread(length, offset)
    return "" if offset >= @size
    "\0" * [length, @size - offset].min
  end
end

class ConfigDirectory < SpinelFS::Directory
  def initialize(version)
    super()
    self["version"] = SpinelFS::StringFile.new("#{version}\n")
  end
end

root = SpinelFS::Directory.new
config = ConfigDirectory.new("0.1.0")
zero = ZeroFile.new(1024 * 1024 * 1024)
root["etc"] = config
root["zero"] = zero
root.seal!
begin
  root["etc"] = zero
  raise "mounted directory was modified"
rescue FrozenError
end
raise unless root.lookup("missing").nil? && root.lookup("etc").equal?(config)
raise unless root.getattr.permissions == 0o555 && root.getattr.size == 0
raise unless root["etc"]["version"].open(read_flags).read(10, 0) == "0.1.0\n"
first = root.opendir
second = root.opendir
raise if first.equal?(second)
entries = []
first.readdir { |name, node| entries << [name, node] }
raise unless entries == [["etc", config], ["zero", zero]]
first.releasedir
second.releasedir

raise unless zero.getattr.permissions == 0o444 && zero.getattr.size == 1024 * 1024 * 1024
handle = zero.open(read_flags)
raise unless handle.is_a?(SpinelFS::DefaultHandle)
raise if handle.equal?(zero.open(read_flags))
raise unless handle.read(10, zero.size - 3) == "\0\0\0"
raise unless handle.read(1, zero.size) == ""
handle.release

data = "あ\0b"
file = SpinelFS::StringFile.new(data)
raise unless file.stat.size == 5
raise unless file.pread(2, 3) == "\0b"
raise unless file.open(read_flags).read(10, 4) == "b"
raise unless file.open(read_flags).read(1, 6) == ""
snapshot = SpinelFS::StringHandle.new(data)
raise unless snapshot.read(1, 3) == "\0"
raise unless snapshot.read(4, 5) == "" && snapshot.read(4, 6) == ""

class StatusFile < SpinelFS::File
  def initialize(status)
    @status = status
  end

  def stat
    SpinelFS::Stat.new(0o400, @status.bytesize)
  end

  def open(flags)
    SnapshotHandle.new(@status)
  end
end

class SnapshotHandle < SpinelFS::Handle
  attr_reader :closed

  def initialize(status)
    @snapshot = status.dup
    @closed = false
  end

  def pread(length, offset)
    @snapshot.byteslice(offset, length) || ""
  end

  def close
    @closed = true
  end
end

status = String.new("idle\n")
file = StatusFile.new(status)
raise unless file.getattr.permissions == 0o400 && file.getattr.size == 5
first = file.open(read_flags)
raise unless first.read(2, 0) == "id"
status.replace("busy\n")
second = file.open(read_flags)
raise unless first.read(3, 2) == "le\n" && second.read(5, 0) == "busy\n"
first.release
raise unless first.closed && !second.closed
second.release
raise unless second.closed

class VirtualDirectory < SpinelFS::Directory
  def initialize(child)
    super()
    @child = child
  end

  def [](name)
    @child if name == "item"
  end

  def each_pair
    yield "item", @child
  end
end

# FUSE overrides are independent of their Ruby counterparts.
class HiddenDirectory < VirtualDirectory
  def lookup(name)
    nil
  end

  def readdir
  end

  def getattr
    SpinelFS::Stat.new(0o500, 0)
  end
end

class CustomHandle < SpinelFS::StringHandle
  def read(length, offset)
    super(length, offset).upcase
  end

  def release
    :released
  end
end

virtual = VirtualDirectory.new(zero)
raise unless virtual.lookup("item").equal?(zero) && virtual.lookup("other").nil?
entries = []
virtual.opendir.readdir { |name, node| entries << [name, node] }
raise unless entries == [["item", zero]]
hidden = HiddenDirectory.new(zero)
raise unless hidden.lookup("item").nil? && hidden["item"].equal?(zero)
hidden.opendir.readdir { raise "readdir bypassed the override" }
raise unless hidden.getattr.permissions == 0o500 && hidden.stat.permissions == 0o555
custom = CustomHandle.new("hello")
raise unless custom.read(2, 1) == "EL" && custom.pread(2, 1) == "el"
raise unless custom.release == :released
puts "Ruby object model passed"

path = String.new("../写真")
link = SpinelFS::Symlink.new(path)
path.clear
raise unless link.readlink == "../写真" && link.target.frozen?
raise unless link.stat.size == link.target.bytesize && link.stat.permissions == 0o777
raise unless link.stat.type == :symlink && root.stat.type == :directory && zero.stat.type == :file
["", "a\0b"].each do |invalid|
  begin
    SpinelFS::Symlink.new(invalid)
    raise "invalid target accepted"
  rescue ArgumentError
  end
end
puts "Symlink targets and node types passed"
