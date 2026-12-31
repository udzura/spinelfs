require "spinelfs/tables"

root = SpinelFS::MemoryDirectory.new
node = SpinelFS::MemoryFile.new("contents")
root["a"] = node
root["b"] = node
raise unless node.stat.nlink == 2
sub = root.mkdir("sub")
table = SpinelFS::InodeTable.new(root)
ino = table.number(node)
parent = table.number(sub)
raise unless table.links(ino) == 2 && table.links(1) == 3
raise unless table.link(parent, "other", ino).equal?(node)
raise unless table.links(ino) == 3 && sub["other"].equal?(node)
raise unless node.stat.nlink == 3
begin
  table.link(1, "alias", parent)
  raise "directory hard link accepted"
rescue Errno::EPERM
end
begin
  table.link(1, "a", ino)
  raise "existing name replaced"
rescue Errno::EEXIST
end
# Renaming one hard link over another is a no-op.
table.rename(1, "a", parent, "other")
raise unless root["a"].equal?(node) && sub["other"].equal?(node)
raise unless table.links(ino) == 3

sym = table.symlink(parent, "../a", "shortcut")
raise unless sym.readlink == "../a" && sym.size == 4
sym_ino = table.number(sym)
table.rename(1, "a", parent, "shortcut")
raise unless table[sym_ino].nil? && table.links(ino) == 3
table.remember(ino)
table.unlink(1, "b")
table.unlink(parent, "other")
raise unless table.links(ino) == 1 && sub["shortcut"].equal?(node)
table.unlink(parent, "shortcut")
raise unless table.links(ino) == 0
raise unless node.stat.nlink == 0
table.forget(ino, 1)
raise unless table[ino].nil?
puts "Hard links and symbolic links passed"
