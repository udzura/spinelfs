require "spinelfs"

root = SpinelFS::Directory.new
root["hello"] = SpinelFS::StringFile.new("hello\n")
root["link"] = SpinelFS::Symlink.new("hello")
root["dangling"] = SpinelFS::Symlink.new("missing")

SpinelFS.mount(root, at: ARGV.fetch(0))
