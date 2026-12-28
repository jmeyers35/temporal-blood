#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static int connect_error(int error) {
    return error == EAGAIN || error == EWOULDBLOCK || error == EINTR ? -2 : -1;
}

int temporal_unix_connect(const unsigned char *path, size_t len, int *pending) {
    *pending = 0;
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    if (!len || len >= sizeof(addr.sun_path) || memchr(path, 0, len)) return -1;
    memcpy(addr.sun_path, path, len);
#ifdef __APPLE__
    addr.sun_len = sizeof(addr);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int on = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on)) < 0) {
        close(fd);
        return -1;
    }
#else
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return -1;
#endif
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) return fd;
    if (errno == EINPROGRESS) {
        *pending = 1;
        return fd;
    }
    int result = connect_error(errno);
    close(fd);
    return result;
}

int temporal_unix_connect_finish(int fd) {
    int error;
    socklen_t len = sizeof(error);
    if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len) < 0) return connect_error(errno);
    return error == 0 ? 0 : connect_error(error);
}
