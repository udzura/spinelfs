require "spinelfs"

root = SpinelFS::Directory.new
root["hello"] = SpinelFS::StringFile.new("hello\n")
root["link"] = SpinelFS::Symlink.new("hello")
root["dangling"] = SpinelFS::Symlink.new("missing")
root["data"] = SpinelFS::MemoryFile.new("initial data", permissions: 0o644)

SpinelFS.mount(root, at: ARGV.fetch(0), read_only: false)
