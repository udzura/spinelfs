module Fuse
  ffi_lib "fuse3"
  ffi_callback :dispatch, [:str, :ptr, :long, :str, :int, :size_t, :long, :long, :ptr], :void
  ffi_func :sf_copy_bytes, [:ptr, :ptr, :size_t], :void
  ffi_func :fuse_reply_write, [:ptr, :size_t], :int
  ffi_func :sf_session_new, [:str, :dispatch], :ptr
  ffi_func :fuse_session_mount, [:ptr, :str], :int
  ffi_func :fuse_session_fd, [:ptr], :int
  ffi_func :fuse_session_exited, [:ptr], :int
  ffi_func :fuse_session_unmount, [:ptr], :void
  ffi_func :fuse_session_destroy, [:ptr], :void

  ffi_func :sf_buf_new, [], :ptr
  ffi_func :sf_buf_free, [:ptr], :void
  ffi_func :fuse_session_receive_buf, [:ptr, :ptr], :int
  ffi_func :fuse_session_process_buf, [:ptr, :ptr], :void

  ffi_func :sf_reply_stat, [:ptr, :int, :long, :int, :int, :long, :int, :int, :long, :int, :int], :int
  ffi_func :sf_reply_open, [:ptr, :int, :long], :int
  ffi_func :sf_add_direntry, [:ptr, :ptr, :size_t, :size_t, :str, :long, :int, :long], :size_t
  ffi_func :fuse_reply_buf, [:ptr, :str, :size_t], :int
  ffi_func :fuse_reply_readlink, [:ptr, :str], :int
  ffi_func :fuse_reply_err, [:ptr, :int], :int
  ffi_func :fuse_reply_none, [:ptr], :void
end
