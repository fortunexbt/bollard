#include "ProcessBridge.h"
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/sysctl.h>
#include <sys/proc_info.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <pthread.h>
#include <ServiceManagement/ServiceManagement.h>

// Darwin ABI from Apple's proc_info_private.h. Size checked; failure disables actions.
struct dp_unique { uint8_t uuid[16]; uint64_t unique, parent; int32_t version, original_parent_version; uint64_t reserved[2]; };
_Static_assert(sizeof(struct dp_unique) == 56, "Darwin process identity ABI");

// The kernel's own record of one process. It is the only source for another user's start time
// and terminal, and for a zombie, which the per-process calls refuse.
static int table_entry(int32_t pid, DPEntry *e, uint32_t *tdev, int32_t *tpgid) {
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
  struct kinfo_proc k;
  size_t size = sizeof(k);
  if (sysctl(mib, 4, &k, &size, NULL, 0) < 0 || size != sizeof(k)) return 0;
  e->pid = k.kp_proc.p_pid;
  e->ppid = k.kp_eproc.e_ppid;
  e->pgid = k.kp_eproc.e_pgid;
  e->uid = k.kp_eproc.e_ucred.cr_uid;
  e->status = k.kp_proc.p_stat;
  e->tty = k.kp_eproc.e_tdev != NODEV;
  e->foreground = e->tty && k.kp_eproc.e_tpgid == k.kp_eproc.e_pgid;
  e->start = (uint64_t)k.kp_proc.p_starttime.tv_sec * 1000000 + (uint64_t)k.kp_proc.p_starttime.tv_usec;
  strlcpy(e->comm, k.kp_proc.p_comm, sizeof(e->comm));
  *tdev = (uint32_t)k.kp_eproc.e_tdev;
  *tpgid = k.kp_eproc.e_tpgid;
  return 1;
}

// What the kernel's record said about another user's process, kept for as long as the process
// keeps its unique ID and exec generation. That record cost as much as reading every one of the
// user's own processes, so it's read once per process, and the fields that can change come from
// the short record on every read.
typedef struct {
  int32_t pid, version, tpgid;
  uint32_t tdev;
  uint64_t unique, start;
  char comm[17];
} DPKnown;
static DPKnown *known;
static int known_count;
static pthread_mutex_t known_lock = PTHREAD_MUTEX_INITIALIZER;
static int by_pid(const void *a, const void *b) {
  int32_t x = ((const DPKnown *)a)->pid, y = ((const DPKnown *)b)->pid;
  return (x > y) - (x < y);
}

// The list of PIDs, then one read per process. Asking the kernel for the whole table in one call
// (kern.proc.all, which ps uses) waits for every process that is part-way through exec, and on a
// loaded Mac that call has stayed blocked for minutes. These calls don't wait.
int dp_table(DPEntry *buffer, int capacity) {
  int room = proc_listallpids(NULL, 0);
  if (room <= 0) return -(errno ? errno : EIO);
  room += room / 4 + 64;
  pid_t *pids = malloc(room * sizeof(pid_t));
  if (!pids) return -ENOMEM;
  int total = proc_listallpids(pids, room * (int)sizeof(pid_t));
  if (total <= 0) { int e = errno ? errno : EIO; free(pids); return -e; }
  if (total > capacity) { free(pids); return -EOVERFLOW; }
  // Each entry's terminal and its foreground group, so a kept record's foreground flag follows the
  // terminal it shares with a process read fresh.
  uint32_t *tdevs = malloc(total * sizeof(uint32_t));
  int32_t *tpgids = malloc(total * sizeof(int32_t));
  uint8_t *kept = calloc(total, 1);
  DPKnown *next = malloc(total * sizeof(DPKnown));
  if (!tdevs || !tpgids || !kept || !next) {
    free(pids); free(tdevs); free(tpgids); free(kept); free(next);
    return -ENOMEM;
  }
  int next_count = 0;
  pthread_mutex_lock(&known_lock);
  int count = 0;
  for (int i = 0; i < total; i++) {
    DPEntry *e = &buffer[count];
    struct proc_bsdinfo b;
    if (pids[i] <= 0) continue;
    if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &b, sizeof(b)) == sizeof(b)) {
      e->pid = b.pbi_pid;
      e->ppid = b.pbi_ppid;
      e->pgid = b.pbi_pgid;
      e->uid = b.pbi_uid;
      e->status = b.pbi_status;
      e->tty = b.e_tdev != (uint32_t)NODEV;
      e->foreground = e->tty && b.e_tpgid == b.pbi_pgid;
      e->start = b.pbi_start_tvsec * 1000000 + b.pbi_start_tvusec;
      // pbi_comm stops a character short of the 16 that ps prints. The longer name starts with the
      // same characters unless the process renamed itself, so it supplies the last one.
      size_t length = strlcpy(e->comm, b.pbi_comm, sizeof(e->comm));
      if (length == sizeof(b.pbi_comm) - 1 && !strncmp(b.pbi_name, b.pbi_comm, length)) {
        e->comm[length] = b.pbi_name[length];
        e->comm[length + 1] = 0;
      }
      tdevs[count] = b.e_tdev;
      tpgids[count] = b.e_tpgid;
      count++;
      continue;
    }
    // Another user's process, or a zombie. A zombie has no identity record and is read in full.
    struct dp_unique u;
    struct proc_bsdshortinfo s;
    if (proc_pidinfo(pids[i], 17, 0, &u, sizeof(u)) == sizeof(u)
        && proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &s, sizeof(s)) == sizeof(s)
        && s.pbsi_pid == pids[i]) {
      DPKnown key = {.pid = pids[i]};
      DPKnown *k = known ? bsearch(&key, known, known_count, sizeof(DPKnown), by_pid) : NULL;
      // The short record's name stops at 15 characters, so the kept one must start with it.
      if (k && k->unique == u.unique && k->version == u.version
          && !strncmp(k->comm, s.pbsi_comm, strnlen(s.pbsi_comm, sizeof(s.pbsi_comm)))) {
        e->pid = s.pbsi_pid;
        e->ppid = s.pbsi_ppid;
        e->pgid = s.pbsi_pgid;
        e->uid = s.pbsi_uid;
        e->status = s.pbsi_status;
        e->tty = k->tdev != (uint32_t)NODEV;
        e->foreground = e->tty && k->tpgid == s.pbsi_pgid;
        e->start = k->start;
        strlcpy(e->comm, k->comm, sizeof(e->comm));
        tdevs[count] = k->tdev;
        tpgids[count] = k->tpgid;
        kept[count] = 1;
        next[next_count++] = *k;
        count++;
        continue;
      }
      if (table_entry(pids[i], e, &tdevs[count], &tpgids[count])) {
        DPKnown fresh = {.pid = e->pid, .version = u.version, .tpgid = tpgids[count],
                         .tdev = tdevs[count], .unique = u.unique, .start = e->start};
        strlcpy(fresh.comm, e->comm, sizeof(fresh.comm));
        next[next_count++] = fresh;
        count++;
      }
      continue;
    }
    count += table_entry(pids[i], e, &tdevs[count], &tpgids[count]);
  }
  qsort(next, next_count, sizeof(DPKnown), by_pid);
  free(known);
  known = next;
  known_count = next_count;
  pthread_mutex_unlock(&known_lock);
  for (int i = 0; i < count; i++) {
    if (!kept[i] || tdevs[i] == (uint32_t)NODEV) continue;
    for (int j = 0; j < count; j++) {
      if (kept[j] || tdevs[j] != tdevs[i]) continue;
      buffer[i].foreground = tpgids[j] == buffer[i].pgid;
      break;
    }
  }
  free(pids); free(tdevs); free(tpgids); free(kept);
  return count;
}

int dp_identity(int32_t pid, DPIdentity *out) {
  struct dp_unique u = {0};
  if (proc_pidinfo(pid, 17, 0, &u, sizeof(u)) != sizeof(u)) return 0;
  memset(out, 0, sizeof(*out));
  out->unique = u.unique;
  out->parent_unique = u.parent;
  out->version = u.version;
  proc_pidpath(pid, out->path, sizeof(out->path));
  return 1;
}

int32_t dp_generation(int32_t pid) {
  struct dp_unique u = {0};
  return proc_pidinfo(pid, 17, 0, &u, sizeof(u)) == sizeof(u) ? u.version : 0;
}

static int32_t (*responsible_lookup)(int32_t);
static void resolve_responsible(void) {
  responsible_lookup = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
}

// A first scan calls this from several threads at once.
int32_t dp_responsible(int32_t pid) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, resolve_responsible);
  int32_t owner = responsible_lookup ? responsible_lookup(pid) : 0;
  return owner > 0 ? owner : 0;
}

// The call is deprecated without a replacement that lists another program's jobs. It returns what
// `launchctl list` prints, without starting a process to print it.
int dp_launchd_jobs(DPJob **out) {
  *out = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  CFArrayRef jobs = SMCopyAllJobDictionaries(kSMDomainUserLaunchd);
#pragma clang diagnostic pop
  if (!jobs) return -EIO;
  CFIndex total = CFArrayGetCount(jobs);
  DPJob *result = calloc(total ? total : 1, sizeof(DPJob));
  if (!result) { CFRelease(jobs); return -ENOMEM; }
  int count = 0;
  for (CFIndex i = 0; i < total; i++) {
    CFDictionaryRef job = CFArrayGetValueAtIndex(jobs, i);
    if (CFGetTypeID(job) != CFDictionaryGetTypeID()) continue;
    CFTypeRef pid = CFDictionaryGetValue(job, CFSTR("PID")), label = CFDictionaryGetValue(job, CFSTR("Label"));
    if (!pid || CFGetTypeID(pid) != CFNumberGetTypeID() || !label || CFGetTypeID(label) != CFStringGetTypeID()) continue;
    DPJob *j = &result[count];
    if (CFNumberGetValue(pid, kCFNumberSInt32Type, &j->pid) && j->pid > 0
        && CFStringGetCString(label, j->label, sizeof(j->label), kCFStringEncodingUTF8)) count++;
  }
  CFRelease(jobs);
  *out = result;
  return count;
}

int dp_args(int32_t pid, char *buffer, int capacity, DPThreadTags *tags) {
  memset(tags, 0, sizeof(*tags));
  int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
  size_t size = capacity;
  if (sysctl(mib, 3, buffer, &size, NULL, 0) < 0 || size < sizeof(int)) return 0;
  int argc = 0;
  memcpy(&argc, buffer, sizeof(int));
  if (argc < 1 || argc > 8192) return 0;
  char *p = buffer + sizeof(int), *end = buffer + size;
  while (p < end && *p) p++;
  while (p < end && !*p) p++;
  char *first = p;
  for (int i = 0; i < argc; i++) {
    while (p < end && *p) p++;
    if (p == end) return 0;
    p++;
  }
  const int length = (int)(p - first);
  // Only bounded thread markers, two UUIDs and one terminal bit can cross the bridge.
  static const char codex[] = "CODEX_THREAD_ID=";
  static const char t3[] = "T3CODE_THREAD_ID=";
  static const char terminal[] = "TERM_PROGRAM=t3code";
  static const char simulator[] = "SIMULATOR_UDID=";
  static const char server[] = "BOLLARD_SERVER=";
  int seen_codex = 0, seen_t3 = 0;
  while (p < end && *p) {
    size_t n = strnlen(p, end - p);
    if (n == (size_t)(end - p)) break;
    if (*p == 'C' && n >= sizeof(codex)-1 && !memcmp(p, codex, sizeof(codex)-1)) {
      const char *id = p + sizeof(codex)-1;
      if (!seen_codex && n == sizeof(codex)-1 + 36 && strspn(id,"0123456789abcdefABCDEF-") == 36)
        memcpy(tags->codex, id, 36);
      else tags->codex[0] = 0;
      seen_codex = 1;
    } else if (*p == 'T' && n >= sizeof(t3)-1 && !memcmp(p, t3, sizeof(t3)-1)) {
      const char *id = p + sizeof(t3)-1;
      const size_t len = n - (sizeof(t3)-1);
      if (!seen_t3 && len > 0 && len < sizeof(tags->t3)
          && strspn(id,"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-._:%") == len)
        memcpy(tags->t3, id, len);
      else tags->t3[0] = 0;
      seen_t3 = 1;
    } else if (*p == 'T' && n == sizeof(terminal)-1 && !memcmp(p, terminal, n)) {
      tags->t3_terminal = 1;
    } else if (*p == 'S' && n == sizeof(simulator)-1 + 36 && !memcmp(p, simulator, sizeof(simulator)-1)) {
      const char *id = p + sizeof(simulator)-1;
      if (strspn(id, "0123456789abcdefABCDEF-") == 36) memcpy(tags->simulator, id, 36);
    } else if (*p == 'B' && n == sizeof(server)-1 + 36 && !memcmp(p, server, sizeof(server)-1)) {
      const char *id = p + sizeof(server)-1;
      if (strspn(id, "0123456789abcdefABCDEF-") == 36) memcpy(tags->server, id, 36);
    }
    p += n + 1;
  }
  memmove(buffer, first, length);
  return length;
}

int dp_cwd(int32_t pid, char *buffer, int capacity) {
  struct proc_vnodepathinfo v = {0};
  if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof(v)) != sizeof(v)) return 0;
  strlcpy(buffer, v.pvi_cdir.vip_path, capacity);
  return 1;
}

int dp_thread_count(int32_t pid, int *running) {
  struct proc_taskinfo task = {0};
  if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) != sizeof(task)) return -1;
  *running = task.pti_numrunning;
  return task.pti_threadnum;
}

int dp_usage(int32_t pid, DPUsage *out) {
  struct rusage_info_v2 r = {0};
  if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&r) != 0) return 0;
  out->resident = r.ri_resident_size;
  out->footprint = r.ri_phys_footprint;
  // proc_pid_rusage returns Mach absolute ticks, not nanoseconds on Apple silicon.
  mach_timebase_info_data_t scale;
  if (mach_timebase_info(&scale) != KERN_SUCCESS || scale.denom == 0) return 0;
  uint64_t ticks = r.ri_user_time + r.ri_system_time;
  out->cpu = (uint64_t)((__uint128_t)ticks * scale.numer / scale.denom);
  return 1;
}

// The descriptors of one process, read into a buffer that grows to fit. Returns the count. One
// system call unless the buffer turns out too small: a full buffer may be a truncated answer.
int dp_list_fds(int32_t pid, struct proc_fdinfo **fds, int *capacity) {
  for (;;) {
    if (!*fds) {
      if (!*capacity) *capacity = 512 * (int)sizeof(**fds);
      *fds = malloc(*capacity);
      if (!*fds) { *capacity = 0; return 0; }
    }
    int got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, *fds, *capacity);
    if (got <= 0) return 0;
    if (got < *capacity) return got / (int)sizeof(**fds);
    free(*fds);
    *fds = NULL;
    // Ask for the size once rather than double up to it: a virtual machine can hold 20,000
    // descriptors, and doubling read them seven times a scan.
    int need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    *capacity *= 2;
    if (need > 0 && need + need / 8 > *capacity) *capacity = need + need / 8;
  }
}

// Every socket a workload can be reached on: listening TCP, bound and unconnected UDP, and
// listening Unix-domain sockets, read from the process's descriptors. macOS 27 withholds the
// kernel socket table (net.inet.tcp.pcblist_n) from apps, so descriptors are the one source that
// works everywhere and they name the real holder, not the last toucher. A socket inherited across
// fork is reported by each holder; the caller picks the owner.
static int walk_sockets(int32_t pid, DPSocket **out, int strict) {
  *out = NULL;
  struct proc_fdinfo *fds = NULL;
  DPSocket *result = NULL;
  int fdcap = 0, count = 0, capacity = 0;
  int total = dp_list_fds(pid, &fds, &fdcap);
  if (strict && !total) { free(fds); return -EIO; }
  for (int k = 0; k < total; k++) {
    if (fds[k].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
    struct socket_fdinfo info;
    if (proc_pidfdinfo(pid, fds[k].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info)) {
      if (strict) { free(fds); free(result); return -EIO; }
      continue;
    }
    const struct socket_info *si = &info.psi;
    DPSocket s = {0};
    const struct in_sockinfo *in = NULL;
    if (si->soi_kind == SOCKINFO_TCP) {
      if (si->soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) continue;
      in = &si->soi_proto.pri_tcp.tcpsi_ini;
      s.transport = DP_TCP;
    } else if (si->soi_kind == SOCKINFO_IN && si->soi_protocol == IPPROTO_UDP) {
      in = &si->soi_proto.pri_in;
      if (in->insi_lport == 0 || in->insi_fport != 0) continue;
      s.transport = DP_UDP;
    } else if (si->soi_kind == SOCKINFO_UN) {
      const char *path = si->soi_proto.pri_un.unsi_addr.ua_sun.sun_path;
      // Skip the per-run scratch sockets runtimes drop in the temporary directory.
      if (!(si->soi_options & SO_ACCEPTCONN) || (!strict && (!path[0] || strstr(path, "/var/folders/")))) continue;
      s.transport = DP_UNIX;
      strlcpy(s.path, path, sizeof(s.path));
    } else continue;
    if (in) {
      s.port = ntohs((uint16_t)in->insi_lport);
      int length = (in->insi_vflag & INI_IPV4) ? 4 : 16;
      s.family = length == 4 ? 4 : 6;
      memcpy(s.address, (const uint8_t *)&in->insi_laddr + (length == 4 ? 12 : 0), length);
      uint8_t any = 0;
      for (int b = 0; b < length; b++) any |= s.address[b];
      s.wildcard = any == 0;
    }
    s.pid = pid;
    s.socket = si->soi_so;
    if (count == capacity) {
      capacity = capacity ? capacity * 2 : 8;
      DPSocket *grown = realloc(result, capacity * sizeof(DPSocket));
      if (!grown) { free(fds); free(result); return -ENOMEM; }
      result = grown;
    }
    result[count++] = s;
  }
  free(fds);
  *out = result;
  return count;
}

int dp_sockets(int32_t pid, DPSocket **out) { return walk_sockets(pid, out, 0); }

int dp_no_listeners(int32_t pid) {
  DPSocket *out = NULL;
  int count = walk_sockets(pid, &out, 1);
  free(out);
  return count == 0;
}

int dp_signal(int32_t pid, uint64_t start, uint64_t unique, int32_t version, int sig) {
  struct proc_bsdinfo b = {0};
  struct dp_unique u = {0};
  if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, sizeof(b)) != sizeof(b)) return ESRCH;
  if (proc_pidinfo(pid, 17, 0, &u, sizeof(u)) != sizeof(u)) return ESRCH;
  uint64_t now = b.pbi_start_tvsec * 1000000 + b.pbi_start_tvusec;
  if (now != start || u.unique != unique || u.version != version) return ESRCH;
  if (b.pbi_uid != getuid()) return EPERM;
  if (pid <= 1 || pid == getpid()) return EPERM;
  audit_token_t token = {{0}};
  token.val[5] = pid;
  token.val[7] = u.version;
  // The kernel validates PID and generation atomically.
  return proc_signal_with_audittoken(&token, sig);
}
