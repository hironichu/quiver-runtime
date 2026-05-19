#include "QuiverRuntimeCSyscall.h"

#if defined(__linux__)
#include <sys/syscall.h>
#include <unistd.h>

int32_t qvr_epoll_create1(int32_t flags) {
    return (int32_t)syscall(SYS_epoll_create1, flags);
}

int32_t qvr_epoll_ctl(int32_t epoll_fd, int32_t operation, int32_t file_descriptor, const void *event) {
    return (int32_t)syscall(SYS_epoll_ctl, epoll_fd, operation, file_descriptor, event);
}

int32_t qvr_epoll_pwait(int32_t epoll_fd, void *events, int32_t max_events, int32_t timeout_milliseconds) {
    return (int32_t)syscall(SYS_epoll_pwait, epoll_fd, events, max_events, timeout_milliseconds, 0, 0);
}

int32_t qvr_eventfd2(uint32_t initial_value, int32_t flags) {
    return (int32_t)syscall(SYS_eventfd2, initial_value, flags);
}
#else
#include <errno.h>

int32_t qvr_epoll_create1(int32_t flags) {
    (void)flags;
    errno = ENOSYS;
    return -1;
}

int32_t qvr_epoll_ctl(int32_t epoll_fd, int32_t operation, int32_t file_descriptor, const void *event) {
    (void)epoll_fd;
    (void)operation;
    (void)file_descriptor;
    (void)event;
    errno = ENOSYS;
    return -1;
}

int32_t qvr_epoll_pwait(int32_t epoll_fd, void *events, int32_t max_events, int32_t timeout_milliseconds) {
    (void)epoll_fd;
    (void)events;
    (void)max_events;
    (void)timeout_milliseconds;
    errno = ENOSYS;
    return -1;
}

int32_t qvr_eventfd2(uint32_t initial_value, int32_t flags) {
    (void)initial_value;
    (void)flags;
    errno = ENOSYS;
    return -1;
}
#endif
