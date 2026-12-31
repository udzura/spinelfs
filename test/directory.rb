require "spinelfs/tables"
require "fcntl"

def expect_errno(number)
  yield
  raise "expected errno #{number}"
rescue SystemCallError => e
  raise unless e.errno == number
end

root = SpinelFS::MemoryDirectory.new
root["frozen"] = SpinelFS::Directory.new
table = SpinelFS::InodeTable.new(root)
handles = SpinelFS::HandleTable.new(table)
flags = SpinelFS::OpenFlags.new(Fcntl::O_RDWR)
expect_errno(Errno::EROFS::Errno) { table.mkdir(2, "no") }
expect_errno(Errno::EINVAL::Errno) { table.mkdir(1, "..") }
expect_errno(Errno::ENAMETOOLONG::Errno) { table.mkdir(1, "n" * 256) }

dir = table.mkdir(1, "sub", 0o700)
sub = table.number(dir)
raise unless dir.permissions == 0o700 && table.links(1) == 4
file, handle = table.create(sub, "item", 0o600, flags)
ino = table.number(file)
raise unless file.permissions == 0o600 && table.links(ino) == 1
expect_errno(Errno::EEXIST::Errno) { table.create(sub, "item", 0o600, flags) }
expect_errno(Errno::ENOTEMPTY::Errno) { table.rmdir(1, "sub") }
expect_errno(Errno::ENOTDIR::Errno) { table.rmdir(sub, "item") }
expect_errno(Errno::EISDIR::Errno) { table.unlink(1, "sub") }
expect_errno(Errno::EINVAL::Errno) { table.rename(1, "sub", sub, "bad") }

# A directory snapshot, an open file and two lookup references are independent.
id = table.synchronize { handles.add(handle, ino) }
listing = table.synchronize { handles.add(dir.opendir, sub) }
table.remember(ino)
table.remember(ino)
table.unlink(sub, "item")
raise unless table.links(ino) == 0 && dir["item"].nil?
table.forget(ino, 2)
raise unless table[ino].equal?(file)
raise unless handles.fetch(id).write("still open", 0) == 10
raise unless handles.fetch(id).read(10, 0) == "still open"
handles.release(id)
raise unless table[ino].equal?(file)
seen = []
handles.fetch(listing).readdir { |name, node| seen << [name, table.number(node)] }
raise unless seen == [["item", ino]]
handles.release(listing)
raise unless table[ino].nil?

# An overwritten target remains reachable by inode until its final FORGET.
old = table.mkdir(1, "old")
other = table.mkdir(1, "other")
target = table.mkdir(sub, "target")
removed = table.number(target)
table.remember(removed)
expect_errno(Errno::EEXIST::Errno) { table.rename(1, "old", sub, "target", 1) }
expect_errno(Errno::EINVAL::Errno) { table.rename(1, "old", sub, "target", 2) }
raise unless root["old"].equal?(old) && dir["target"].equal?(target)
table.rename(1, "old", sub, "target")
raise unless table.parent(table.number(old)) == sub && root["old"].nil?
raise unless table.links(1) == 5 && table.links(sub) == 3 && table.links(removed) == 0
table.forget(removed, 1)
raise unless table[removed].nil?
table.rmdir(sub, "target")
table.rmdir(1, "sub")
raise unless table[sub].nil? && table.links(1) == 4 && table.number(other) > ino
puts "Mutable directories and inode lifetimes passed"
