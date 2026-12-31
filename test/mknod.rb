require "spinelfs/tables"

root = SpinelFS::MemoryDirectory.new
table = SpinelFS::InodeTable.new(root)
[:file, :fifo, :socket, :character_device, :block_device].each do |kind|
  device = (kind == :character_device || kind == :block_device) ? [8, 1] : nil
  name = kind.to_s
  node = table.mknod(1, name, kind, 0o640, device)
  raise unless node.type == kind && node.permissions == 0o640
  raise unless root.lookup(name).equal?(node)
  ino = table.number(node)
  raise unless table.links(ino) == 1
  table.unlink(1, name)
  raise unless table[ino].nil?
end
begin
  table.mknod(1, "invalid", :directory, 0o700)
  raise "invalid mknod accepted"
rescue Errno::EINVAL
end
raise unless root["invalid"].nil?
puts "Special node creation passed"

dev = SpinelFS::CharacterDevice.new(major: 4095, minor: 1048575)
raise unless dev.stat.rdev_major == dev.major && dev.stat.rdev_minor == dev.minor
raise unless dev.stat.size == 0 && dev.permissions == 0o600
[[-1, 0], [4096, 1], [1, -1], [0, 1048576]].each do |major, minor|
  begin
    SpinelFS::BlockDevice.new(major: major, minor: minor)
    raise "invalid device number accepted"
  rescue ArgumentError
  end
end
puts "Device numbers passed"
