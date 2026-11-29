/* Files by name. Persistent runtime files must not leak into a spawned child,
   and on Windows a name, which is UTF-8 here, goes to the system as UTF-16. */
#ifndef SJ_FILE_H
#define SJ_FILE_H
#include <stdio.h>
#include <string.h>
#include <errno.h>
#ifdef _WIN32
#include "win32.h"
#else
#include <sys/stat.h>
#endif

static inline FILE *sj_fopen(const char *path, const char *mode)
{
#ifdef __linux__
    /* glibc's e opens with O_CLOEXEC atomically, including while another thread spawns. */
    char flags[16];
    size_t n = strlen(mode);
    if (n + 2 > sizeof flags) {
        errno = EINVAL;
        return NULL;
    }
    memcpy(flags, mode, n);
    flags[n] = 'e';
    flags[n + 1] = 0;
    return fopen(path, flags);
#elif defined(_WIN32)
    /* The subprocess adapter whitelists inherited handles on Windows and macOS. */
    return win_fopen(path, mode);
#else
    return fopen(path, mode);
#endif
}

static inline int sj_remove(const char *path)
{
#ifdef _WIN32
    return win_remove(path);
#else
    return remove(path);
#endif
}

static inline int sj_chmod(const char *path, int mode)
{
#ifdef _WIN32
    return win_chmod(path, mode);
#else
    /* No cast: glibc names mode_t only with POSIX feature macros, which not every includer sets. */
    return chmod(path, mode);
#endif
}
#endif
