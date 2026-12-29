require "io/nonblock"
require "request"

# These queues are created once before mounting. Only the receiver produces
# jobs. Signal traps close only the stop flag, never a live producer's queue.
$jobs = SizedQueue.new(32)
$stop = Queue.new

def dispatch(op, req, ino, name, flags, size, offset)
  # Spinel copies both :str arguments in its callback trampoline. The request
  # handle is borrowed from libfuse until exactly one worker consumes it.
  $jobs.push(Request.new(op, req, ino, name, flags, size, offset))
end

def receive(session, io)
  buf = Fuse.sf_buf_new
  raise "cannot allocate fuse_buf" if buf == nil
  begin
    until $stop.closed? || Fuse.fuse_session_exited(session) != 0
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
    while (job = $jobs.pop)
      job.serve
    end
  end
end

def run_pool(session, io)
  begin
    first = start_worker
    second = start_worker
    receive(session, io)
  ensure
    $stop.close
    $jobs.close
    # A failed thread can re-raise here. Neither may outlive the session.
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
    io.close
  end
end

def run(path)
  session = Fuse.sf_session_new("ro", method(:dispatch))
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

abort "usage: spinelfs MOUNTPOINT" unless ARGV.size == 1
Signal.trap("INT") { $stop.close }
Signal.trap("TERM") { $stop.close }
run(ARGV[0])
