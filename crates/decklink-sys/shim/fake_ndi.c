// A stand-in for the NDI runtime, for scripts/verify/ndi.sh and live-input.sh. It exports the
// functions the engine loads, with NDI's struct layouts, and writes a line per sender, frame and
// receiver to $LP_FAKE_NDI_LOG so the loops can check what crossed it. Never shipped: scripts/check/repo_rules.py keeps
// every build and release script from naming it.
//
// LP_FAKE_NDI_INIT_FAIL=1   NDIlib_initialize says this CPU can't run NDI
// LP_FAKE_NDI_START_SLOW_MS=n NDIlib_initialize takes n ms
// LP_FAKE_NDI_FIND_SLOW_MS=n  listing the sources, and closing the finder, each take n ms
// LP_FAKE_NDI_SLOW_MS=n     each frame takes n ms to send
// LP_FAKE_NDI_CONNECTIONS=n each sender reports n receivers
// LP_FAKE_NDI_VERSION=text  the version NDIlib_version gives
// -DLP_FAKE_NDI_NO_SEND     builds a runtime missing NDIlib_send_send_video_v2
// LP_FAKE_NDI_SOURCES=list  the sources a finder sees, `name=RRGGBB` or `name=none` (never sends),
//                           split by `;`; a receiver sends 640x360 frames of the colour
// LP_FAKE_NDI_LOST=path     once the file exists, every receiver reports its source gone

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
    int sample_rate;
    int no_channels;
    int no_samples;
    int64_t timecode;
    const float *p_data;
    int channel_stride_in_bytes;
    const char *p_metadata;
    int64_t timestamp;
} NDIlib_audio_frame_v2_t;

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

static void dawdle(const char *name) {
    long slow = number(name);
    if (slow > 0) usleep((useconds_t)slow * 1000);
}

bool NDIlib_initialize(void) {
    dawdle("LP_FAKE_NDI_START_SLOW_MS");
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

void NDIlib_send_send_audio_v2(void *instance, const NDIlib_audio_frame_v2_t *frame) {
    fake_sender *sender = instance;
    if (!sender || !frame || !frame->p_data || frame->no_channels < 1 || frame->no_samples < 1) return;
    float peak[2] = {0, 0};
    for (int c = 0; c < frame->no_channels && c < 2; c++) {
        const float *channel = (const float *)((const uint8_t *)frame->p_data + (size_t)c * (size_t)frame->channel_stride_in_bytes);
        for (int i = 0; i < frame->no_samples; i++) {
            float v = channel[i] < 0 ? -channel[i] : channel[i];
            if (v > peak[c]) peak[c] = v;
        }
    }
    say("sound %s rate=%d channels=%d samples=%d peak=%.3f,%.3f", sender->name, frame->sample_rate,
        frame->no_channels, frame->no_samples, peak[0], peak[1]);
}

#ifndef LP_FAKE_NDI_NO_SEND
void NDIlib_send_send_video_v2(void *instance, const NDIlib_video_frame_v2_t *frame) {
    fake_sender *sender = instance;
    if (!sender || !frame || !frame->p_data) return;
    dawdle("LP_FAKE_NDI_SLOW_MS");
    unsigned long opaque = 0, clear = 0, partial = 0, premultiplied = 0;
    for (int y = 0; y < frame->yres; y++) {
        const uint8_t *row = frame->p_data + (size_t)y * (size_t)frame->line_stride_in_bytes;
        for (int x = 0; x < frame->xres; x++) {
            uint8_t alpha = row[x * 4 + 3];
            if (alpha == 255) opaque++;
            else if (alpha == 0) clear++;
            else {
                partial++;
                if (row[x * 4] < 240 && row[x * 4 + 1] < 240 && row[x * 4 + 2] < 240) premultiplied++; // The words are white.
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

typedef struct {
    bool show_local_sources;
    const char *p_groups;
    const char *p_extra_ips;
} NDIlib_find_create_t;

typedef struct {
    const char *p_ndi_name;
    const char *p_url_address;
} NDIlib_source_t;

typedef struct {
    NDIlib_source_t source_to_connect_to;
    int color_format;
    int bandwidth;
    bool allow_video_fields;
    const char *p_ndi_recv_name;
} NDIlib_recv_create_v3_t;

enum { MAX_FAKE_SOURCES = 32, FAKE_WIDTH = 640, FAKE_HEIGHT = 360 };

typedef struct {
    char *list;
    NDIlib_source_t sources[MAX_FAKE_SOURCES];
    uint32_t count;
} fake_finder;

typedef struct {
    char name[256];
    long colour;
    uint8_t *frame;
} fake_receiver;

void *NDIlib_find_create_v2(const NDIlib_find_create_t *create) {
    (void)create;
    if (started <= 0) return NULL;
    fake_finder *finder = calloc(1, sizeof *finder);
    if (!finder) return NULL;
    const char *list = getenv("LP_FAKE_NDI_SOURCES");
    finder->list = strdup(list ? list : "");
    for (char *entry = strtok(finder->list, ";"); entry && finder->count < MAX_FAKE_SOURCES; entry = strtok(NULL, ";")) {
        char *colour = strrchr(entry, '=');
        if (colour) *colour = '\0';
        finder->sources[finder->count++].p_ndi_name = entry;
    }
    say("find %u", finder->count);
    return finder;
}

void NDIlib_find_destroy(void *instance) {
    fake_finder *finder = instance;
    if (!finder) return;
    dawdle("LP_FAKE_NDI_FIND_SLOW_MS");
    free(finder->list);
    free(finder);
}

const NDIlib_source_t *NDIlib_find_get_current_sources(void *instance, uint32_t *count) {
    fake_finder *finder = instance;
    dawdle("LP_FAKE_NDI_FIND_SLOW_MS");
    *count = finder ? finder->count : 0;
    return finder ? finder->sources : NULL;
}

// The colour LP_FAKE_NDI_SOURCES gives `name`, or -1 for one that never sends.
static long colour_of(const char *name) {
    const char *list = getenv("LP_FAKE_NDI_SOURCES");
    if (!list) return -1;
    size_t length = strlen(name);
    for (const char *entry = list; *entry;) {
        const char *end = strchr(entry, ';');
        if (!end) end = entry + strlen(entry);
        if ((size_t)(end - entry) > length && strncmp(entry, name, length) == 0 && entry[length] == '=') {
            const char *colour = entry + length + 1;
            return strncmp(colour, "none", 4) == 0 ? -1 : strtol(colour, NULL, 16);
        }
        entry = *end ? end + 1 : end;
    }
    return -1;
}

void *NDIlib_recv_create_v3(const NDIlib_recv_create_v3_t *create) {
    if (started <= 0 || !create || !create->source_to_connect_to.p_ndi_name) return NULL;
    fake_receiver *receiver = calloc(1, sizeof *receiver);
    if (!receiver) return NULL;
    strncpy(receiver->name, create->source_to_connect_to.p_ndi_name, sizeof receiver->name - 1);
    receiver->colour = colour_of(receiver->name);
    receiver->frame = malloc((size_t)FAKE_WIDTH * FAKE_HEIGHT * 4);
    if (!receiver->frame) {
        free(receiver);
        return NULL;
    }
    for (size_t pixel = 0; pixel < (size_t)FAKE_WIDTH * FAKE_HEIGHT; pixel++) {
        receiver->frame[pixel * 4] = (uint8_t)(receiver->colour & 0xff);
        receiver->frame[pixel * 4 + 1] = (uint8_t)((receiver->colour >> 8) & 0xff);
        receiver->frame[pixel * 4 + 2] = (uint8_t)((receiver->colour >> 16) & 0xff);
        receiver->frame[pixel * 4 + 3] = 255;
    }
    say("receive %s", receiver->name);
    return receiver;
}

void NDIlib_recv_destroy(void *instance) {
    fake_receiver *receiver = instance;
    if (!receiver) return;
    say("unreceive %s", receiver->name);
    free(receiver->frame);
    free(receiver);
}

int NDIlib_recv_capture_v2(void *instance, NDIlib_video_frame_v2_t *video, void *audio, void *metadata, uint32_t timeout_in_ms) {
    (void)audio;
    (void)metadata;
    fake_receiver *receiver = instance;
    const char *lost = getenv("LP_FAKE_NDI_LOST");
    if (lost && access(lost, F_OK) == 0) return 4;
    if (!receiver || !video || receiver->colour < 0) {
        usleep((useconds_t)timeout_in_ms * 1000);
        return 0;
    }
    usleep((useconds_t)(timeout_in_ms < 33 ? timeout_in_ms : 33) * 1000);
    memset(video, 0, sizeof *video);
    video->xres = FAKE_WIDTH;
    video->yres = FAKE_HEIGHT;
    memcpy(&video->FourCC, "BGRA", 4);
    video->frame_rate_N = 30000;
    video->frame_rate_D = 1001;
    video->frame_format_type = 1;
    video->p_data = receiver->frame;
    video->line_stride_in_bytes = FAKE_WIDTH * 4;
    return 1;
}

void NDIlib_recv_free_video_v2(void *instance, const NDIlib_video_frame_v2_t *video) {
    (void)instance;
    (void)video;
}
