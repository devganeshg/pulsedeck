#include "PulseDeckSensors.h"
#include <libproc.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>

int32_t fm_claude_process_count(void) {
    int capacity = proc_listallpids(NULL, 0);
    if (capacity <= 0) return -1;
    if (capacity > 65535) capacity = 65535;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    if (!pids) return -1;
    int bytes = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    int count = bytes / (int)sizeof(pid_t);
    if (count <= 0) {
        free(pids);
        return -1;
    }
    int32_t matches = 0;
    for (int index = 0; index < count && index < capacity; index++) {
        if (pids[index] <= 0) continue;
        struct proc_bsdinfo info;
        int length = proc_pidinfo(pids[index], PROC_PIDTBSDINFO, 0, &info, sizeof(info));
        if (length != (int)sizeof(info)) continue;
        if ((strncmp(info.pbi_name, "claude", sizeof(info.pbi_name)) == 0) ||
            (strncmp(info.pbi_comm, "claude", sizeof(info.pbi_comm)) == 0)) {
            matches++;
        }
    }
    free(pids);
    return matches;
}
