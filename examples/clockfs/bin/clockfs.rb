require "spinelfs"
require "clockfs"

abort "usage: clockfs MOUNTPOINT" unless ARGV.size == 1
SpinelFS.mount(ClockFS.root, at: ARGV.fetch(0))
