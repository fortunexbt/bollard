#include "ProcessBridge.h"
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

// Preserve each interface, since macOS may still return only the low 32 bits to this process.
int dp_network_samples(DPTraffic *samples, int capacity) {
  if (!samples || capacity <= 0) return 0;
  int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
  size_t size = 0;
  if (sysctl(mib, 6, NULL, &size, NULL, 0) != 0 || !size || size > 8388608) return 0;
  unsigned char *data = malloc(size);
  if (!data) return 0;
  if (sysctl(mib, 6, data, &size, NULL, 0) != 0) { free(data); return 0; }
  size_t offset = 0;
  int found = 0;
  while (offset + 4 <= size && found < capacity) {
    unsigned short length;
    memcpy(&length, data + offset, sizeof(length));
    if (length < 4 || length > size - offset) break;
    if (data[offset + 3] == RTM_IFINFO2 && length >= sizeof(struct if_msghdr2) + offsetof(struct sockaddr_dl, sdl_data) + 2) {
      struct if_msghdr2 header;
      memcpy(&header, data + offset, sizeof(header));
      const unsigned char *link = data + offset + sizeof(header);
      if ((header.ifm_addrs & RTA_IFP) && link[offsetof(struct sockaddr_dl, sdl_family)] == AF_LINK &&
          link[offsetof(struct sockaddr_dl, sdl_nlen)] >= 2 && !memcmp(link + offsetof(struct sockaddr_dl, sdl_data), "en", 2)) {
        samples[found++] = (DPTraffic){header.ifm_index, header.ifm_data.ifi_ibytes, header.ifm_data.ifi_obytes};
      }
    }
    offset += length;
  }
  free(data);
  return found;
}
