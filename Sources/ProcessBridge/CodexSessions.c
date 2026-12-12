#include "ProcessBridge.h"
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <unistd.h>
#include <uuid/uuid.h>

int dp_list_fds(int32_t pid, struct proc_fdinfo **fds, int *capacity);

static int same_host(int32_t pid, uint64_t start, uint64_t unique, int32_t version) {
  struct proc_bsdinfo info = {0};
  DPIdentity current;
  if (pid <= 1 || !unique || !version ||
      proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return 0;
  return info.pbi_uid == getuid() && info.pbi_ruid == getuid() &&
    info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec == start &&
    dp_identity(pid, &current) && current.unique == unique && current.version == version;
}

int dp_codex_locks(int32_t pid, uint64_t start, uint64_t unique, int32_t version,
                   const char *home, DPCodexLock *out, int capacity) {
  if (!home || home[0] != '/' || !out || capacity <= 0 || !same_host(pid, start, unique, version)) return 0;
  char directory[MAXPATHLEN];
  int prefix = snprintf(directory, sizeof(directory), "%s/.codex/thread-writer-locks/", home);
  if (prefix <= 0 || (size_t)prefix + 41 >= sizeof(directory)) return 0;

  struct proc_fdinfo *fds = NULL;
  int bytes = 0, found = 0, budget = 4096;
  int total = dp_list_fds(pid, &fds, &bytes);
  for (int i = 0; i < total && found < capacity && budget > 0; i++) {
    if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
    budget--;
    struct vnode_fdinfowithpath info;
    if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &info, sizeof(info)) != sizeof(info)) continue;
    const struct vinfo_stat *file = &info.pvip.vip_vi.vi_stat;
    const char *path = info.pvip.vip_path;
    if (!S_ISREG(file->vst_mode) || file->vst_uid != getuid() || !file->vst_nlink ||
        strnlen(path, sizeof(info.pvip.vip_path)) != (size_t)prefix + 41 ||
        memcmp(path, directory, prefix) || memcmp(path + prefix + 36, ".lock", 5)) continue;
    char id[37];
    memcpy(id, path + prefix, 36);
    id[36] = 0;
    if (uuid_parse(id, out[found].bytes) == 0) found++;
  }
  free(fds);
  return same_host(pid, start, unique, version) ? found : 0;
}
