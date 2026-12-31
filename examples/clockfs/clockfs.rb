require "spinelfs/model"

module ClockFS
  # These UTC formats always have the same byte length. Capture the value
  # once per open so even a slow reader sees a consistent timestamp.
  class ClockFile < SpinelFS::File
    attr_reader :size

    def initialize(format)
      @format = format
      @size = Time.at(0).utc.strftime(format).bytesize
    end

    def open(flags)
      SpinelFS::StringHandle.new(Time.now.utc.strftime(@format))
    end
  end

  def self.root
    root = SpinelFS::Directory.new
    root["README"] = SpinelFS::StringFile.new("Open utc/timestamp for the current UTC time. Reopen to refresh.\n")
    utc = SpinelFS::Directory.new
    utc["date"] = ClockFile.new("%Y-%m-%d\n")
    utc["time"] = ClockFile.new("%H:%M:%S\n")
    utc["timestamp"] = ClockFile.new("%Y-%m-%dT%H:%M:%SZ\n")
    root["utc"] = utc
    root
  end
end
