require "io/nonblock"
require "fuse"
require "request"

# Spinel's FFI trampoline calls a statically resolved method. Only one
# receiver runs per process, and callbacks are synchronous with process_buf.
def spinelfs_dispatch(op, req, ino, name, flags, size, offset, fh, bytes)
  # Variable-length payloads borrow the receive buffer only until return.
  payload = ""
  if (op == "write" || op == "rename" || op == "symlink") && size > 0
    buffer = IO::Buffer.new(size)
    Fuse.sf_copy_bytes(buffer, bytes, size)
    payload = buffer.get_string(0, size)
  end
  $spinelfs_jobs.push(SpinelFS::Request.new(op, req, ino, name, flags, size, offset, fh, payload))
end

module SpinelFS
  class Session
    MOUNT_LOCK = Mutex.new

    def self.stopping?
      $spinelfs_stop.closed?
    end

    def initialize(root, read_only)
      @read_only = read_only
      @inodes = InodeTable.new(root)
      @handles = HandleTable.new(@inodes)
    end

    def receive(session, io)
      buf = Fuse.sf_buf_new
      raise "cannot allocate fuse_buf" if buf == nil
      begin
        until Session.stopping? || Fuse.fuse_session_exited(session) != 0
          next unless io.wait_readable(0.1)
          n = Fuse.fuse_session_receive_buf(session, buf)
          next if n == -Errno::EINTR::Errno || n == -Errno::EAGAIN::Errno
          break if n == 0 || n == -Errno::ENODEV::Errno
          raise "receive failed: #{n}" if n < 0
          Fuse.fuse_session_process_buf(session, buf)
        end
      ensure
        Fuse.sf_buf_free(buf)
      end
    end

    def start_worker
      Thread.new do
        while (job = $spinelfs_jobs.pop)
          job.serve(@inodes, @handles, @read_only)
        end
      end
    end

    def run_pool(session, io)
      begin
        first = start_worker
        second = start_worker
        receive(session, io)
      ensure
        $spinelfs_stop.close
        $spinelfs_jobs.close
        # Neither worker may outlive the session, even if join raises.
        begin
          first.join if first
        ensure
          second.join if second
        end
      end
    end

    def serve(session)
      io = IO.for_fd(Fuse.fuse_session_fd(session), autoclose: false)
      begin
        io.nonblock = true
        run_pool(session, io)
      ensure
        @handles.close_all
        io.close
      end
    end

    def run(path)
      raise "only one mount is supported" unless MOUNT_LOCK.try_lock
      begin
        $spinelfs_jobs = SizedQueue.new(32)
        $spinelfs_stop = Queue.new
        prev_int = Signal.trap("INT") { $spinelfs_stop.close }
        prev_term = Signal.trap("TERM") { $spinelfs_stop.close }
        begin
          mount(path)
        ensure
          Signal.trap("TERM", prev_term)
          Signal.trap("INT", prev_int)
        end
      ensure
        MOUNT_LOCK.unlock
      end
    end

    def mount(path)
      options = @read_only ? "ro,nodev,nosuid" : "rw,default_permissions,nodev,nosuid"
      session = Fuse.sf_session_new(options, method(:spinelfs_dispatch))
      raise "cannot create FUSE session" if session == nil
      begin
        raise "cannot mount #{path}" unless Fuse.fuse_session_mount(session, path) == 0
        begin
          serve(session)
        ensure
          Fuse.fuse_session_unmount(session)
        end
      ensure
        Fuse.fuse_session_destroy(session)
      end
    end
  end
end
