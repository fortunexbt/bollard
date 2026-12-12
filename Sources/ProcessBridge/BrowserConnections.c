#include "ProcessBridge.h"
#include <libproc.h>
#include <netinet/in.h>
#include <sys/proc_info.h>
#include <stdlib.h>
#include <string.h>

int dp_list_fds(int32_t pid, struct proc_fdinfo **fds, int *capacity);

static int loopback_peer(const struct in_sockinfo *in) {
  const struct in6_addr *ip = &in->insi_faddr.ina_6;
  if ((in->insi_vflag & INI_IPV4) || IN6_IS_ADDR_V4MAPPED(ip)) {
    return IN_LOOPBACK(ntohl(in->insi_faddr.ina_46.i46a_addr4.s_addr));
  }
  return IN6_IS_ADDR_LOOPBACK(ip);
}

int dp_browser_ports(int32_t pid, const uint16_t *ports, uint8_t *active, int count) {
  if (count <= 0) return 0;
  memset(active, 0, count);
  struct proc_fdinfo *fds = NULL;
  int capacity = 0, found = 0;
  int total = dp_list_fds(pid, &fds, &capacity);
  for (int i = 0; i < total && found < count; i++) {
    if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
    struct socket_fdinfo info;
    if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info)) continue;
    const struct tcp_sockinfo *tcp = &info.psi.soi_proto.pri_tcp;
    if (info.psi.soi_kind != SOCKINFO_TCP || tcp->tcpsi_state != TSI_S_ESTABLISHED) continue;
    if (!loopback_peer(&tcp->tcpsi_ini)) continue;
    uint16_t port = ntohs((uint16_t)tcp->tcpsi_ini.insi_fport);
    for (int j = 0; j < count; j++) {
      if (ports[j] != port || active[j]) continue;
      active[j] = 1;
      found++;
    }
  }
  free(fds);
  return found;
}
