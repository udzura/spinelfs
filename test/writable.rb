require "spinelfs/model"

read = SpinelFS::OpenFlags.new(Fcntl::O_RDONLY)
raise unless read.readable? && !read.writable?
raise if read.append? || read.truncate? || read.nonblock?
raw = Fcntl::O_WRONLY | Fcntl::O_APPEND | Fcntl::O_TRUNC | Fcntl::O_NONBLOCK
write = SpinelFS::OpenFlags.new(raw)
raise unless write.to_i == raw && write.writable? && !write.readable?
raise unless write.append? && write.truncate? && write.nonblock?
rw = SpinelFS::OpenFlags.new(Fcntl::O_RDWR)
raise unless rw.readable? && rw.writable?

empty = SpinelFS::MemoryFile.new
raise unless empty.size == 0 && empty.permissions == 0o644
data = String.new("あ\0z")
file = SpinelFS::MemoryFile.new(data, permissions: 0o600, max_size: 10)
data.clear
raise unless file.stat.size == 5 && file.stat.permissions == 0o600
first = file.open(rw)
second = file.open(rw)
raise unless first.write("A\0", 1) == 2
raise unless second.read(10, 0) == "\xe3A\0\0z".b
raise unless second.write("", 9) == 0 && file.size == 5
raise unless second.write("あ", 7) == 3
raise unless first.read(10, 4) == "z\0\0あ".b && file.size == 10
raise unless first.read(2, 10) == "" && first.read(2, 11) == ""

begin
  first.append("!")
  raise "append past limit"
rescue Errno::EFBIG
end
begin
  second.write("x", 1 << 60)
  raise "oversized hole"
rescue Errno::EFBIG
end
begin
  first.truncate(11)
  raise "truncate past limit"
rescue Errno::EFBIG
end
begin
  second.write("x", -1)
  raise "negative offset"
rescue Errno::EINVAL
end
begin
  first.truncate(-1)
  raise "negative length"
rescue Errno::EINVAL
end
raise unless file.size == 10 && file.pread(3, 7) == "あ".b
raise unless first.truncate(3).nil? && second.read(10, 0) == "\xe3A\0".b
raise unless second.truncate(5).nil? && first.read(10, 3) == "\0\0"
raise unless first.append("\xff\0".b) == 2 && second.read(2, 5) == "\xff\0".b
first.release
second.release

# Each append must choose EOF and write as one operation on the shared file.
left = empty.open(rw)
right = empty.open(rw)
a = Thread.new { 100.times { left.append("aa") } }
b = Thread.new { 100.times { right.append("bb") } }
a.join
b.join
bytes = empty.pread(400, 0)
raise unless bytes.scan("aa").length == 100 && bytes.scan("bb").length == 100
left.release
right.release
puts "Open flags and memory files passed"
