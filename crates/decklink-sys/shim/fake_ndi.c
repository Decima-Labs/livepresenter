// A stand-in for the NDI runtime, for scripts/verify/ndi.sh. It exports the functions the engine
// loads, with NDI's struct layouts, and writes a line per sender and frame to $LP_FAKE_NDI_LOG so
// the loop can check what a receiver would get. Never shipped: scripts/check/repo_rules.py keeps
// every build and release script from naming it.
//
// LP_FAKE_NDI_INIT_FAIL=1   NDIlib_initialize says this CPU can't run NDI
// LP_FAKE_NDI_SLOW_MS=n     each frame takes n ms to send
// LP_FAKE_NDI_CONNECTIONS=n each sender reports n receivers
// LP_FAKE_NDI_VERSION=text  the version NDIlib_version gives
// -DLP_FAKE_NDI_NO_SEND     builds a runtime missing NDIlib_send_send_video_v2

#include <fcntl.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
    const char *p_ndi_name;
    const char *p_groups;
    bool clock_video;
    bool clock_audio;
} NDIlib_send_create_t;

typedef struct {
    int xres;
    int yres;
    uint32_t FourCC;
    int frame_rate_N;
    int frame_rate_D;
    float picture_aspect_ratio;
    int frame_format_type;
    int64_t timecode;
    const uint8_t *p_data;
    int line_stride_in_bytes;
    const char *p_metadata;
    int64_t timestamp;
} NDIlib_video_frame_v2_t;

typedef struct {
    char name[256];
    unsigned long frames;
} fake_sender;

static int started;

static void say(const char *format, ...) __attribute__((format(printf, 1, 2)));

static void say(const char *format, ...) {
    const char *path = getenv("LP_FAKE_NDI_LOG");
    if (!path || path[0] != '/') return;
    int fd = open(path, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return;
    FILE *log = fdopen(fd, "a");
    if (!log) {
        close(fd);
        return;
    }
    va_list args;
    va_start(args, format);
    vfprintf(log, format, args);
    va_end(args);
    fputc('\n', log);
    fclose(log);
}

static long number(const char *name) {
    const char *text = getenv(name);
    return text ? strtol(text, NULL, 10) : 0;
}

bool NDIlib_initialize(void) {
    if (number("LP_FAKE_NDI_INIT_FAIL")) return false;
    started++;
    say("initialize");
    return true;
}

void NDIlib_destroy(void) {
    started--;
    say("destroy");
}

const char *NDIlib_version(void) {
    const char *version = getenv("LP_FAKE_NDI_VERSION");
    return version ? version : "NDI SDK FAKE 6.0.0";
}

void *NDIlib_send_create(const NDIlib_send_create_t *create) {
    if (started <= 0 || !create || !create->p_ndi_name) return NULL;
    fake_sender *sender = calloc(1, sizeof *sender);
    if (!sender) return NULL;
    strncpy(sender->name, create->p_ndi_name, sizeof sender->name - 1);
    say("create %s", sender->name);
    return sender;
}

void NDIlib_send_destroy(void *instance) {
    fake_sender *sender = instance;
    if (!sender) return;
    say("gone %s after %lu frames", sender->name, sender->frames);
    free(sender);
}

#ifndef LP_FAKE_NDI_NO_SEND
void NDIlib_send_send_video_v2(void *instance, const NDIlib_video_frame_v2_t *frame) {
    fake_sender *sender = instance;
    if (!sender || !frame || !frame->p_data) return;
    long slow = number("LP_FAKE_NDI_SLOW_MS");
    if (slow > 0) usleep((useconds_t)slow * 1000);
    unsigned long opaque = 0, clear = 0, partial = 0, premultiplied = 0;
    for (int y = 0; y < frame->yres; y++) {
        const uint8_t *row = frame->p_data + (size_t)y * (size_t)frame->line_stride_in_bytes;
        for (int x = 0; x < frame->xres; x++) {
            uint8_t alpha = row[x * 4 + 3];
            if (alpha == 255) opaque++;
            else if (alpha == 0) clear++;
            else {
                partial++;
                if (row[x * 4] <= alpha && row[x * 4 + 1] <= alpha && row[x * 4 + 2] <= alpha) premultiplied++;
            }
        }
    }
    const uint8_t *centre = frame->p_data + (size_t)(frame->yres / 2) * (size_t)frame->line_stride_in_bytes
        + (size_t)(frame->xres / 2) * 4;
    char fourcc[5] = {0};
    memcpy(fourcc, &frame->FourCC, 4);
    sender->frames++;
    say("frame %s %dx%d %s stride=%d opaque=%lu clear=%lu partial=%lu premultiplied=%lu centre=%02x%02x%02x%02x",
        sender->name, frame->xres, frame->yres, fourcc, frame->line_stride_in_bytes, opaque, clear,
        partial, premultiplied, centre[2], centre[1], centre[0], centre[3]);
}
#endif

int NDIlib_send_get_no_connections(void *instance, uint32_t timeout_in_ms) {
    (void)timeout_in_ms;
    return instance ? (int)number("LP_FAKE_NDI_CONNECTIONS") : 0;
}
