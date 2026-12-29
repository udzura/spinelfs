require "io/nonblock"
require "request"

def dispatch(op, req, ino, name, flags, size, offset)
  Request.new(op, req, ino, name, flags, size, offset).serve
end

def receive(session, io)
  buf = Fuse.sf_buf_new
  raise "cannot allocate fuse_buf" if buf == nil
  begin
    while Fuse.fuse_session_exited(session) == 0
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

def run(path)
  session = Fuse.sf_session_new("ro", method(:dispatch))
  raise "cannot create FUSE session" if session == nil
  begin
    raise "cannot mount #{path}" unless Fuse.fuse_session_mount(session, path) == 0
    begin
      io = IO.for_fd(Fuse.fuse_session_fd(session), autoclose: false)
      begin
        io.nonblock = true
        receive(session, io)
      ensure
        io.close
      end
    ensure
      Fuse.fuse_session_unmount(session)
    end
  ensure
    Fuse.fuse_session_destroy(session)
  end
end

abort "usage: spinelfs MOUNTPOINT" unless ARGV.size == 1
run(ARGV[0])
