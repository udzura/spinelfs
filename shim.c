// Low-level libfuse ABI bridge for one session. Never retain an argument
// belonging to the receive buffer or a pointer to a fuse_file_info.
#define FUSE_USE_VERSION 35
#include <fuse3/fuse_lowlevel.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>
#include <sys/sysmacros.h>

_Static_assert(sizeof(long) == sizeof(fuse_ino_t) && sizeof(long) == sizeof(off_t),
               "spinelfs requires 64-bit Linux");

typedef void (*dispatch_fn)(const char *, const void *, long, const char *,
                            int, size_t, long, long, const void *);
static dispatch_fn dispatch;

static void lookup(fuse_req_t req, fuse_ino_t parent, const char *name)
{
    dispatch("lookup", req, parent, name, 0, 0, 0, 0, NULL);
}

static void getattr(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("getattr", req, ino, "", 0, 0, 0, fi ? (long)fi->fh : 0, NULL);
}

static void readlink_cb(fuse_req_t req, fuse_ino_t ino)
{
    dispatch("readlink", req, ino, "", 0, 0, 0, 0, NULL);
}

static void opendir_cb(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("opendir", req, ino, "", fi->flags, 0, 0, 0, NULL);
}

static void readdir_cb(fuse_req_t req, fuse_ino_t ino, size_t size, off_t off,
                       struct fuse_file_info *fi)
{
    dispatch("readdir", req, ino, "", 0, size, off, (long)fi->fh, NULL);
}

static void releasedir_cb(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("releasedir", req, ino, "", 0, 0, 0, (long)fi->fh, NULL);
}

static void open_cb(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("open", req, ino, "", fi->flags, 0, 0, 0, NULL);
}

static void read_cb(fuse_req_t req, fuse_ino_t ino, size_t size, off_t off,
                    struct fuse_file_info *fi)
{
    dispatch("read", req, ino, "", 0, size, off, (long)fi->fh, NULL);
}

static void write_cb(fuse_req_t req, fuse_ino_t ino, const char *data,
                     size_t size, off_t off, struct fuse_file_info *fi)
{
    dispatch("write", req, ino, "", fi->flags, size, off, (long)fi->fh, data);
}

void sf_copy_bytes(void *dest, const void *source, size_t size)
{
    memcpy(dest, source, size);
}

static void setattr_cb(fuse_req_t req, fuse_ino_t ino, struct stat *attr,
                       int mask, struct fuse_file_info *fi)
{
    if (!(mask & FUSE_SET_ATTR_SIZE) ||
        (mask & (FUSE_SET_ATTR_MODE | FUSE_SET_ATTR_UID | FUSE_SET_ATTR_GID))) {
        fuse_reply_err(req, EOPNOTSUPP);
        return;
    }
    dispatch("setattr", req, ino, "", 0, 0, attr->st_size,
             fi ? (long)fi->fh : 0, NULL);
}

static void flush_cb(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("flush", req, ino, "", 0, 0, 0, (long)fi->fh, NULL);
}

static void fsync_cb(fuse_req_t req, fuse_ino_t ino, int datasync, struct fuse_file_info *fi)
{
    dispatch("fsync", req, ino, "", datasync, 0, 0, (long)fi->fh, NULL);
}

static void release(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
    dispatch("release", req, ino, "", 0, 0, 0, (long)fi->fh, NULL);
}

static void create_cb(fuse_req_t req, fuse_ino_t parent, const char *name,
                      mode_t mode, struct fuse_file_info *fi)
{
    dispatch("create", req, parent, name, fi->flags, mode & 0777, 0, 0, NULL);
}

static void mknod_cb(fuse_req_t req, fuse_ino_t parent, const char *name,
                     mode_t mode, dev_t device)
{
    dispatch("mknod", req, parent, name, mode & S_IFMT, mode & 0777,
             major(device), minor(device), NULL);
}

static void mkdir_cb(fuse_req_t req, fuse_ino_t parent, const char *name, mode_t mode)
{
    dispatch("mkdir", req, parent, name, 0, mode & 01777, 0, 0, NULL);
}

static void unlink_cb(fuse_req_t req, fuse_ino_t parent, const char *name)
{
    dispatch("unlink", req, parent, name, 0, 0, 0, 0, NULL);
}

static void rmdir_cb(fuse_req_t req, fuse_ino_t parent, const char *name)
{
    dispatch("rmdir", req, parent, name, 0, 0, 0, 0, NULL);
}

static void rename_cb(fuse_req_t req, fuse_ino_t parent, const char *name,
                      fuse_ino_t newparent, const char *newname, unsigned int flags)
{
    dispatch("rename", req, parent, name, flags, strlen(newname), newparent, 0, newname);
}

static void link_cb(fuse_req_t req, fuse_ino_t ino, fuse_ino_t parent, const char *name)
{
    dispatch("link", req, parent, name, 0, 0, ino, 0, NULL);
}

static void symlink_cb(fuse_req_t req, const char *target, fuse_ino_t parent,
                       const char *name)
{
    dispatch("symlink", req, parent, name, 0, strlen(target), 0, 0, target);
}

static void forget(fuse_req_t req, fuse_ino_t ino, uint64_t nlookup)
{
    dispatch("forget", req, ino, "", 0, nlookup, 0, 0, NULL);
}

void *sf_session_new(const char *options, dispatch_fn callback)
{
    static const struct fuse_lowlevel_ops ops = {
        .lookup = lookup, .getattr = getattr, .forget = forget, .readlink = readlink_cb,
        .opendir = opendir_cb, .readdir = readdir_cb, .releasedir = releasedir_cb,
        .open = open_cb, .read = read_cb, .write = write_cb, .setattr = setattr_cb,
        .flush = flush_cb, .fsync = fsync_cb, .release = release,
        .create = create_cb, .mkdir = mkdir_cb, .mknod = mknod_cb, .unlink = unlink_cb,
        .rmdir = rmdir_cb, .rename = rename_cb,
        .link = link_cb, .symlink = symlink_cb,
    };
    char *argv[] = { "spinelfs", "-o", (char *)options, NULL };
    struct fuse_args args = FUSE_ARGS_INIT(3, argv);
    dispatch = callback;
    struct fuse_session *se = fuse_session_new(&args, &ops, sizeof(ops), NULL);
    fuse_opt_free_args(&args);
    return se;
}

void *sf_buf_new(void)
{
    return calloc(1, sizeof(struct fuse_buf));
}

void sf_buf_free(struct fuse_buf *buf)
{
    free(buf->mem);
    free(buf);
}

int sf_reply_stat(fuse_req_t req, int entry, long ino, int mode, int links,
                  long size, int uid, int gid, long created_fh, int dev_major, int dev_minor)
{
    struct fuse_entry_param e = {
        .ino = ino,
        .attr = { .st_ino = ino, .st_mode = mode, .st_nlink = links,
                  .st_size = size, .st_uid = uid, .st_gid = gid,
                  .st_rdev = makedev(dev_major, dev_minor) },
    };
    if (created_fh) {
        struct fuse_file_info fi = { .direct_io = 1, .fh = (uint64_t)created_fh };
        return fuse_reply_create(req, &e, &fi);
    }
    return entry ? fuse_reply_entry(req, &e) : fuse_reply_attr(req, &e.attr, 0);
}

int sf_reply_open(fuse_req_t req, int direct_io, long fh)
{
    struct fuse_file_info fi = { .direct_io = direct_io, .fh = (uint64_t)fh };
    return fuse_reply_open(req, &fi);
}

size_t sf_add_direntry(fuse_req_t req, char *buf, size_t capacity, size_t used,
                       const char *name, long ino, int mode, long next)
{
    struct stat st = { .st_ino = ino, .st_mode = mode };
    return fuse_add_direntry(req, buf + used, capacity - used, name, &st, next);
}
