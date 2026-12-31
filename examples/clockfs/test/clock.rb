require "clockfs"

read_flags = SpinelFS::OpenFlags.new(Fcntl::O_RDONLY)

root = ClockFS.root
utc = root.lookup("utc")
raise unless root["README"].is_a?(SpinelFS::StringFile)
raise unless utc["date"].size == 11 && utc["time"].size == 9

file = utc.lookup("timestamp")
first = file.open(read_flags)
second = file.open(read_flags)
raise if first.equal?(second)
stamp = first.read(128, 0)
raise unless file.size == 21 && stamp.bytesize == file.size
raise unless stamp.end_with?("Z\n") && stamp[10] == "T"
raise unless first.read(11, 0) + first.read(10, 11) == stamp
raise unless first.read(1, file.size) == ""
first.release
second.release
puts "ClockFS snapshot reads passed"
