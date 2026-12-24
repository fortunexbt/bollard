#include <stdint.h>
#include <stddef.h>

// One entry per process, without PID 0. Status uses Darwin p_stat (4 stopped, 5 zombie).
typedef struct {
  int32_t pid, ppid, pgid;
  uint32_t uid, status;
  uint8_t tty;  // has a controlling terminal
  uint8_t foreground;  // in that terminal's foreground process group
  uint64_t start;  // microseconds since the epoch
  char comm[17];
} DPEntry;
int dp_table(DPEntry *buffer, int capacity);

// Per-process detail, read once per process generation.
typedef struct {
  uint64_t unique, parent_unique;
  int32_t version;
  char path[1024];
} DPIdentity;
int dp_identity(int32_t pid, DPIdentity *out);
// The process generation alone: exec advances it. 0 when the process is gone.
int32_t dp_generation(int32_t pid);
// The process macOS holds responsible for this one: the terminal, editor or agent whose work it
// is, which survives the parent exiting. 0 when unknown. The lookup is a libsystem function with
// no public header, resolved at run time so its absence only loses the hint.
int32_t dp_responsible(int32_t pid);
// The user's launchd jobs that are running, asked of launchd in this process. Returns the count,
// or a negative errno when launchd gave no list; the caller frees *out.
typedef struct { int32_t pid; char label[1024]; } DPJob;
int dp_launchd_jobs(DPJob **out);
typedef struct {
  char codex[37], t3[257], simulator[37], server[37];
  uint8_t t3_terminal;
} DPThreadTags;
int dp_args(int32_t pid, char *buffer, int capacity, DPThreadTags *tags);
int dp_cwd(int32_t pid, char *buffer, int capacity);

typedef struct { uint64_t resident, footprint, cpu; } DPUsage; // Bytes and accumulated CPU nanoseconds.
int dp_usage(int32_t pid, DPUsage *out);
int dp_thread_count(int32_t pid, int *running);
typedef struct { uint32_t index; uint64_t received, sent; } DPTraffic;
int dp_network_samples(DPTraffic *samples, int capacity);

// A socket a process can be reached on.
enum { DP_TCP = 1, DP_UDP = 2, DP_UNIX = 3 };
typedef struct {
  int32_t pid;
  uint16_t port;
  uint8_t transport;
  uint8_t family;  // 4 or 6; 0 for Unix-domain
  uint8_t wildcard;  // bound to 0.0.0.0 or ::
  uint64_t socket;  // kernel handle, stable for the socket's lifetime
  uint8_t address[16];
  char path[104];  // Unix-domain only
} DPSocket;
// Listening TCP, bound UDP and listening Unix-domain sockets held by one process. Returns the
// count or a negative errno; the caller frees *out. One system call per socket descriptor.
int dp_sockets(int32_t pid, DPSocket **out);
int dp_no_listeners(int32_t pid);

// Kernel-checked PID generation. Never falls back to kill(pid).
int dp_signal(int32_t pid, uint64_t start, uint64_t unique, int32_t version, int sig);

// One flag per supplied local listener port. No peer addresses or unrelated ports leave the bridge.
int dp_browser_ports(int32_t pid, const uint16_t *ports, uint8_t *active, int count);

// Only UUIDs from the verified host's open Codex writer-lock files cross the bridge.
typedef struct { uint8_t bytes[16]; } DPCodexLock;
int dp_codex_locks(int32_t pid, uint64_t start, uint64_t unique, int32_t version,
                   const char *home, DPCodexLock *out, int capacity);
