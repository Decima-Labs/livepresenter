// Loaded into a debug build by propresenter-icloud.sh with DYLD_INSERT_LIBRARIES, it makes each
// file whose path holds LP_DATALESS_MARK look as iCloud Drive leaves a file it hasn't downloaded:
// stat says SF_DATALESS and reading its bytes fails. No real file is changed, and no iCloud
// account is touched.
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>

#define INTERPOSE(ours, theirs) \
  __attribute__((used)) static struct { const void *a, *b; } interpose_##theirs \
  __attribute__((section("__DATA,__interpose"))) = { (const void *)ours, (const void *)theirs };

static int marked(const char *path) {
  const char *mark = getenv("LP_DATALESS_MARK");
  return path && mark && *mark && strstr(path, mark);
}

static int fd_marked(int fd) {
  char path[MAXPATHLEN];
  return fcntl(fd, F_GETPATH, path) == 0 && marked(path);
}

static int lp_stat(const char *path, struct stat *buf) {
  int done = stat(path, buf);
  if (done == 0 && marked(path)) buf->st_flags |= SF_DATALESS;
  return done;
}

static int lp_lstat(const char *path, struct stat *buf) {
  int done = lstat(path, buf);
  if (done == 0 && marked(path)) buf->st_flags |= SF_DATALESS;
  return done;
}

static int lp_fstat(int fd, struct stat *buf) {
  int done = fstat(fd, buf);
  if (done == 0 && fd_marked(fd)) buf->st_flags |= SF_DATALESS;
  return done;
}

static int lp_fstatat(int dir, const char *path, struct stat *buf, int flags) {
  int done = fstatat(dir, path, buf, flags);
  if (done == 0 && marked(path)) buf->st_flags |= SF_DATALESS;
  return done;
}

// A process that may not download a dataless file gets EDEADLK reading it.
static ssize_t lp_read(int fd, void *buf, size_t n) {
  if (fd_marked(fd)) {
    errno = EDEADLK;
    return -1;
  }
  return read(fd, buf, n);
}

INTERPOSE(lp_stat, stat)
INTERPOSE(lp_lstat, lstat)
INTERPOSE(lp_fstat, fstat)
INTERPOSE(lp_fstatat, fstatat)
INTERPOSE(lp_read, read)
