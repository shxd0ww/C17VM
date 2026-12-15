#ifndef C17VM_EVENTS_H
#define C17VM_EVENTS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Locate the virtio-serial port named "c17vm.events" and open it read/write.
 * Returns a file descriptor, or -1 if the port is not present.
 */
int c17vm_open_event_port(void);

/*
 * Read one newline-terminated event into buf (NUL terminated). Returns the
 * number of bytes read (excluding NUL), 0 on EOF, or -1 on error.
 */
int c17vm_read_event(int fd, char *buf, size_t len);

/*
 * Write a JSON event (newline appended if missing). Returns 0 or -1.
 */
int c17vm_write_event(int fd, const char *json);

/*
 * Extract a top-level string value from a flat JSON object. Returns 1 when the
 * key was found, 0 otherwise. This is intentionally tiny: the event protocol
 * is flat and controlled by C17VM.
 */
int c17vm_json_string(const char *json, const char *key, char *out, size_t out_len);

#ifdef __cplusplus
}
#endif

#endif
