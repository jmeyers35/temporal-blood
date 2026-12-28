#include <stddef.h>

int temporal_unix_connect(const unsigned char *path, size_t len, int *pending) {
    (void)path;
    (void)len;
    *pending = 0;
    return -1;
}

int temporal_unix_connect_finish(int fd) {
    (void)fd;
    return -1;
}
