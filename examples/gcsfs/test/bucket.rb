require "gcsfs"
require "gcsfs/bucket"

read_flags = SpinelFS::OpenFlags.new(Fcntl::O_RDONLY)

class SampleBucket < GCSFS::Bucket
  attr_reader :requests

  def initialize(responses)
    super("demo")
    @responses = responses
    @requests = []
  end

  def get(path, range, expected)
    @requests << [path, range, expected]
    raise "unexpected request" if @responses.empty?
    @responses.shift
  end
end

bucket = SampleBucket.new([
  '{"nextPageToken":"A+/="}',
  '{"items":[
    {"name":"a b/","generation":"1","size":"0"},
    {"name":"a b/empty/","generation":"2","size":"0"},
    {"name":"a b/zero","generation":"3","size":"0"},
    {"name":"a b/sub/猫+#?","generation":"1234567891234567","size":"5"}
  ]}',
  "\0ab",
  "x"
])
root = GCSFS.root(bucket, "a b/")
listing = bucket.requests[0][0]
raise unless listing.start_with?("/storage/v1/b/demo/o?prefix=a%20b%2F&")
raise unless bucket.requests[1] == ["#{listing}&pageToken=A%2B%2F%3D", nil, nil]
raise unless root["empty"].is_a?(SpinelFS::Directory)
raise unless root["zero"].open(read_flags).read(1, 0) == ""
file = root["sub"].lookup("猫+#?")
raise unless file.size == 5
handle = file.open(read_flags)
raise unless handle.read(0, 1) == "" && handle.read(1, 5) == "" && handle.read(1, 6) == ""
raise unless bucket.requests.size == 2
raise unless handle.read(10, 2) == "\0ab"
path = "/storage/v1/b/demo/o/a%20b%2Fsub%2F%E7%8C%AB%2B%23%3F?alt=media&generation=1234567891234567"
raise unless bucket.requests[2] == [path, "bytes=2-4", "bytes 2-4/5"]
begin
  handle.read(2, 1)
  raise "accepted a short body"
rescue Errno::EIO
end
handle.release

bucket.check_response("200", nil, nil)
bucket.check_response("206", "bytes 2-4/5", "bytes 2-4/5")
begin
  bucket.check_response("200", nil, "bytes 2-4/5")
  raise "accepted an ignored Range"
rescue Errno::EIO
end
begin
  bucket.check_response("206", "bytes 3-5/6", "bytes 2-4/5")
  raise "accepted a mismatched Content-Range"
rescue Errno::EIO
end
begin
  bucket.check_response("403", nil, nil)
  raise "expected access denied"
rescue Errno::EACCES
end

def reject_listing(names)
  items = names.map { |name| { "name" => name, "generation" => "1", "size" => "0" } }
  bucket = SampleBucket.new([JSON.generate({ "items" => items })])
  begin
    GCSFS.root(bucket, "p/")
  rescue RuntimeError
    return
  end
  raise "accepted an invalid tree: #{names.inspect}"
end

reject_listing(["p/a", "p/a/b"])
reject_listing(["p/a/b", "p/a"])
reject_listing(["p/../a"])
reject_listing(["p//"])
reject_listing(["p/a//b"])
reject_listing(["another/prefix"])
puts "GCSFS listing and range reads passed"
