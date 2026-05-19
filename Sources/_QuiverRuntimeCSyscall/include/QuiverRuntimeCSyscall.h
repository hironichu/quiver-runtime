#ifndef QUIVER_RUNTIME_C_SYSCALL_H
#define QUIVER_RUNTIME_C_SYSCALL_H

#include <stdint.h>

int32_t qvr_epoll_create1(int32_t flags);
int32_t qvr_epoll_ctl(int32_t epoll_fd, int32_t operation, int32_t file_descriptor, const void *event);
int32_t qvr_epoll_pwait(int32_t epoll_fd, void *events, int32_t max_events, int32_t timeout_milliseconds);
int32_t qvr_eventfd2(uint32_t initial_value, int32_t flags);

#endif
