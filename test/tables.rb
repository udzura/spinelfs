require "spinelfs/tables"

root = SpinelFS::Directory.new
dir = SpinelFS::Directory.new
a = SpinelFS::StringFile.new("same")
b = SpinelFS::StringFile.new("same")
root["a"] = a
root["sub"] = dir
dir["b"] = b
inodes = SpinelFS::InodeTable.new(root)
raise unless inodes.number(root) == 1 && inodes.number(a) == 2
raise unless inodes[3].equal?(dir) && inodes[4].equal?(b)
raise unless inodes.parent(1) == 1 && inodes.parent(4) == 3
raise unless inodes.links(1) == 3 && inodes.links(3) == 2 && inodes.links(4) == 1
begin
  dir["c"] = b
  raise "child directory not sealed"
rescue FrozenError
end

def invalid_tree(root)
  SpinelFS::InodeTable.new(root)
  raise "invalid tree accepted"
rescue ArgumentError
end

["", ".", "..", "a/b", "a\0b"].each do |name|
  bad = SpinelFS::Directory.new
  bad[name] = a
  invalid_tree(bad)
end
bad = SpinelFS::Directory.new
bad["self"] = bad
invalid_tree(bad)
bad = SpinelFS::Directory.new
bad["one"] = a
bad["two"] = a
linked = SpinelFS::InodeTable.new(bad)
raise unless linked.links(linked.number(a)) == 2
child = SpinelFS::Directory.new
bad = SpinelFS::Directory.new
bad["child"] = child
bad["again"] = child
invalid_tree(bad)
child["still-editable"] = a

class TestHandle < SpinelFS::Handle
  attr_reader :closed

  def initialize
    @closed = 0
  end

  def close
    @closed += 1
  end
end

class TestDirectoryHandle < SpinelFS::DirectoryHandle
  attr_reader :closed

  def close
    @closed = true
  end
end

handles = SpinelFS::HandleTable.new
first = TestHandle.new
second = TestHandle.new
listing = TestDirectoryHandle.new(dir)
id = handles.add(first)
other = handles.add(second)
dh = handles.add(listing)
raise unless handles.fetch(id).equal?(first) && handles.fetch(other).equal?(second)
handles.release(id)
raise unless first.closed == 1 && second.closed == 0
begin
  handles.release(id)
  raise "released twice"
rescue Errno::EBADF
end
handles.release(dh)
raise unless listing.closed
handles.close_all
handles.close_all
raise unless first.closed == 1 && second.closed == 1
puts "Inode and handle tables passed"
