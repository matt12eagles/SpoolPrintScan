// iOS has no libproc. libslic3r only asks for the path of a process; an app can only name itself.
#pragma once
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#define PROC_PIDPATHINFO_MAXSIZE 4096
static inline int proc_pidpath(int pid, void *buf, unsigned size) {
    if (pid != getpid() || size == 0) return 0;
    strlcpy((char *) buf, getprogname(), size);
    return (int) strlen((char *) buf);
}
