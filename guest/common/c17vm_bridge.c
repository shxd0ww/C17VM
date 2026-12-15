#define _GNU_SOURCE
#include "c17vm_events.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define FINGER_DIR "/data/c17vm/finger"
#define CAMERA_DIR "/data/c17vm/camera"

static void ensure_dir(const char *path)
{
    mkdir(path, 0770);
}

static void write_atomic(const char *path, const char *data)
{
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0660);
    if (fd < 0)
        return;
    size_t len = strlen(data);
    if (write(fd, data, len) != (ssize_t)len) {
        close(fd);
        unlink(tmp);
        return;
    }
    close(fd);
    rename(tmp, path);
}

static void handle_event(const char *line)
{
    char event[128] = {0};
    if (!c17vm_json_string(line, "event", event, sizeof(event))) {
        fprintf(stderr, "c17vm-bridge: malformed event: %s\n", line);
        return;
    }

    if (strncmp(event, "finger.", 7) == 0) {
        char path[256];
        snprintf(path, sizeof(path), "%s/event", FINGER_DIR);
        write_atomic(path, event + 7); /* "touch", "wrong", "cancel" */
        snprintf(path, sizeof(path), "%s/events.log", FINGER_DIR);
        int fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0660);
        if (fd >= 0) {
            write(fd, line, strlen(line));
            write(fd, "\n", 1);
            close(fd);
        }
        fprintf(stderr, "c17vm-bridge: fingerprint %s\n", event + 7);
        return;
    }

    if (strcmp(event, "camera.mode") == 0) {
        char path[256];
        snprintf(path, sizeof(path), "%s/current.json", CAMERA_DIR);
        write_atomic(path, line);
        fprintf(stderr, "c17vm-bridge: camera %s\n", line);
        return;
    }

    fprintf(stderr, "c17vm-bridge: unhandled event %s\n", event);
}

int main(void)
{
    ensure_dir("/data/c17vm");
    ensure_dir(FINGER_DIR);
    ensure_dir(CAMERA_DIR);

    int fd = -1;
    for (int attempt = 0; attempt < 120 && fd < 0; attempt++) {
        fd = c17vm_open_event_port();
        if (fd < 0)
            sleep(1);
    }
    if (fd < 0) {
        fprintf(stderr, "c17vm-bridge: virtio-serial port c17vm.events not found\n");
        return 1;
    }
    fprintf(stderr, "c17vm-bridge: connected to c17vm.events\n");

    char line[1024];
    for (;;) {
        int n = c17vm_read_event(fd, line, sizeof(line));
        if (n < 0) {
            if (errno == EINTR)
                continue;
            break;
        }
        if (n == 0)
            continue;
        handle_event(line);
    }

    close(fd);
    return 0;
}
