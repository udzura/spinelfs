require "socket"
require "io/wait"
require "gcsfs/bucket"

module GCSFS
  # unspin forwards a host loopback port to the guest, so the agent dials in.
  class AgentBucket < Bucket
    PORT = 8787

    def self.open(name)
      server = TCPServer.new("0.0.0.0", PORT)
      begin
        raise "timed out waiting for the GCS agent" unless server.wait_readable(60)
        socket = server.accept
      ensure
        server.close
      end
      begin
        yield new(name, socket)
      ensure
        socket.close
      end
    end

    def initialize(name, socket)
      super(name)
      @socket = socket
      @lock = Mutex.new
    end

    def list_page(prefix, token)
      request(["list", @name, prefix, token])
    end

    def read(name, generation, size, offset, count)
      data = request(["read", @name, name, generation, size, offset, count])
      raise Errno::EIO unless data.bytesize == count
      data
    end

    # One JSON line per request. The reply is a byte count and raw data,
    # or an errno name (errno numbers differ between macOS and Linux).
    def request(args)
      @lock.synchronize do
        @socket.write(JSON.generate(args) + "\n")
        header = @socket.gets
        raise Errno::EIO, "GCS agent disconnected" unless header
        case header.chomp
        when "EACCES" then raise Errno::EACCES
        when "ENOENT" then raise Errno::ENOENT
        when "EAGAIN" then raise Errno::EAGAIN
        when "ETIMEDOUT" then raise Errno::ETIMEDOUT
        when "EIO" then raise Errno::EIO
        end
        size = Integer(header)
        raise Errno::EIO unless size.between?(0, 8 * 1024 * 1024)
        data = @socket.read(size)
        raise Errno::EIO unless data && data.bytesize == size
        data
      end
    end
  end
end
