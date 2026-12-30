require "spinelfs"
require "gcsfs"
require "gcsfs/bucket"
require "gcsfs/agent_bucket"

usage = "usage: gcsfsrb [--agent] gs://BUCKET[/PREFIX/] MOUNTPOINT"
agent = ARGV.first == "--agent"
ARGV.shift if agent
abort usage unless ARGV.size == 2 && ARGV[0].start_with?("gs://")
name, prefix = ARGV[0].delete_prefix("gs://").split("/", 2)
abort usage if name.nil? || name.empty?
prefix = prefix.to_s
prefix += "/" unless prefix.empty? || prefix.end_with?("/")

if agent
  GCSFS::AgentBucket.open(name) do |bucket|
    SpinelFS.mount(GCSFS.root(bucket, prefix), at: ARGV[1])
  end
else
  SpinelFS.mount(GCSFS.root(GCSFS::Bucket.new(name), prefix), at: ARGV[1])
end
