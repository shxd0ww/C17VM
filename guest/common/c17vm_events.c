#define _GNU_SOURCE
#include "c17vm_events.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define PORT_NAME "c17vm.events"

static int read_name(const char *path, char *out, size_t len)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0)
        return -1;
    ssize_t n = read(fd, out, len - 1);
    close(fd);
    if (n <= 0)
        return -1;
    out[n] = '\0';
    while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == '\r'))
        out[--n] = '\0';
    return 0;
}

int c17vm_open_event_port(void)
{
    DIR *dir = opendir("/sys/class/virtio-ports");
    if (!dir)
        return -1;

    int fd = -1;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.')
            continue;
        char name_path[256];
        char name[128];
        snprintf(name_path, sizeof(name_path), "/sys/class/virtio-ports/%s/name",
                 entry->d_name);
        if (read_name(name_path, name, sizeof(name)) != 0)
            continue;
        if (strcmp(name, PORT_NAME) != 0)
            continue;
        char dev_path[256];
        snprintf(dev_path, sizeof(dev_path), "/dev/%s", entry->d_name);
        fd = open(dev_path, O_RDWR | O_CLOEXEC);
        break;
    }
    closedir(dir);
    return fd;
}

int c17vm_read_event(int fd, char *buf, size_t len)
{
    size_t used = 0;
    while (used + 1 < len) {
        char c;
        ssize_t n = read(fd, &c, 1);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        if (n == 0)
            return (int)used;
        if (c == '\n')
            break;
        buf[used++] = c;
    }
    buf[used] = '\0';
    return (int)used;
}

int c17vm_write_event(int fd, const char *json)
{
    size_t len = strlen(json);
    int needs_newline = len == 0 || json[len - 1] != '\n';
    if (write(fd, json, len) != (ssize_t)len)
        return -1;
    if (needs_newline && write(fd, "\n", 1) != 1)
        return -1;
    return 0;
}

int c17vm_json_string(const char *json, const char *key, char *out, size_t out_len)
{
    char pattern[96];
    snprintf(pattern, sizeof(pattern), "\"%s\"", key);
    const char *p = strstr(json, pattern);
    if (!p)
        return 0;
    p += strlen(pattern);
    while (*p == ' ' || *p == '\t')
        p++;
    if (*p != ':')
        return 0;
    p++;
    while (*p == ' ' || *p == '\t')
        p++;
    if (*p != '"')
        return 0;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < out_len) {
        if (*p == '\\' && p[1])
            p++;
        out[i++] = *p++;
    }
    out[i] = '\0';
    return 1;
}
