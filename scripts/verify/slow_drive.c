// Loaded into a debug engine by record-folder.sh with DYLD_INSERT_LIBRARIES, it stands in for a drive that is slow to
// answer, as one spinning up or a network share dropping off is: while the file LP_SLOW_DRIVE names is there, each
// question about a movie takes 5 s. How many were waiting at once goes in that file, a line for each.
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static char *slow;
static atomic_int waiting;

__attribute__((constructor)) static void start(void) {
  const char *path = getenv("LP_SLOW_DRIVE");
  if (path) slow = strdup(path);
  unsetenv("LP_SLOW_DRIVE");
  unsetenv("DYLD_INSERT_LIBRARIES");
}

static int lp_stat(const char *path, struct stat *buf) {
  size_t length = path ? strlen(path) : 0;
  int asked = slow && length > 4 && !strcmp(path + length - 4, ".mov") ? open(slow, O_WRONLY | O_APPEND) : -1;
  if (asked >= 0) {
    dprintf(asked, "%d\n", atomic_fetch_add(&waiting, 1) + 1);
    close(asked);
    sleep(5);
    atomic_fetch_sub(&waiting, 1);
  }
  return stat(path, buf);
}

__attribute__((used)) static struct { const void *a, *b; } interpose_stat
    __attribute__((section("__DATA,__interpose"))) = {(const void *)lp_stat, (const void *)stat};
