/*
 * A fake DeckLink shim for verification loops: the same ABI as the real one, with cards described
 * by LIVEPRESENTER_DECKLINK_FAKE. Never shipped.
 *
 *   unset or empty           no cards
 *   no-driver                Desktop Video isn't installed
 *   huge-count               claims more endpoints than any machine holds
 *   unterminated             one endpoint whose model name has no NUL
 *   bad-duplex               one endpoint with a duplex value outside the ABI
 *   bad-keying               one endpoint with a keying bit outside the ABI
 *   same-place               two endpoints in one place on one card
 *   mixed-card               one card whose endpoints disagree about its model
 *   spoofed-name             a model name with a direction override and a zero-width space
 *   bad-utf8                 a model name that isn't UTF-8
 *   blank-name               a model name of only control characters
 *   stuck                    listing never returns
 *   stuck-load               loading never returns
 *   huge-modes               one endpoint that claims more modes than any card has
 *   bad-mode-size            one endpoint with a mode no pixels wide
 *   bad-mode-rate            one endpoint with a mode of a thousand frames a second
 *   bad-mode-code            one endpoint with a mode whose code isn't four letters
 *   foreign-mode-connection  one SDI endpoint with a mode that goes out on HDMI
 *   duplicate-mode           one endpoint that lists a mode twice
 *   MODEL|GROUP|SUBS|CONN[|KEY];…  cards: GROUP in hex, SUBS sub-devices, CONN the connection
 *                            bits, KEY the keying bits (none when left out)
 *
 * A card of two sub-devices offers the profiles of two half duplex or one full duplex, and one of
 * four offers four half, two full or one full. A model naming Duo 2 or Quad 2 splits its connectors
 * in pairs instead, as Blackmagic's do: each pair is two half duplex or one full duplex. A card lists
 * every sub-device under every profile, those the profile turns off as inactive, and always gives
 * its full number of them. The first profile is active until another is, and the
 * choice is kept in LIVEPRESENTER_DECKLINK_FAKE_FRAMES/<group id in hex>.profile when that is set.
 * Every endpoint lists the HD modes, NTSC too on SDI, and UHD when its model names 4K or 8K. A
 * model naming YUV outputs only YUV. Output started on an endpoint is written, frame by frame, to
 * LIVEPRESENTER_DECKLINK_FAKE_FRAMES/<persistent id in hex>.frame: one line of "width height mode
 * connection format frames keying", then the BGRA rows. Starting writes the line alone; stopping removes
 * the file. To stand in for a card misbehaving, LIVEPRESENTER_DECKLINK_FAKE_START_SECONDS makes each
 * start take that long, LIVEPRESENTER_DECKLINK_FAKE_FRAME_ERROR makes every frame after an output's
 * second return that error code, and LIVEPRESENTER_DECKLINK_FAKE_STOP_FAILS makes stop fail. Sound
 * played on an output is counted in LIVEPRESENTER_DECKLINK_FAKE_FRAMES/<persistent id in hex>.frame.sound:
 * one line of "frames peak_left peak_right most_at_once" since the output started. A file named
 * stall beside the frames holds up the next sound for a second, once, and cards.calls there
 * counts the listings of the cards.
 * LIVEPRESENTER_DECKLINK_FAKE_DROP_EVERY=N drops every Nth frame, counting it in the output's
 * health and leaving the frame file as it was. An output's reference is none on a card with SDI and
 * unsupported on one without, unless LIVEPRESENTER_DECKLINK_FAKE_REFERENCE says "unlocked",
 * "locked:CODE" with a four-letter mode code, or "bogus" for a value outside the ABI.
 * LIVEPRESENTER_DECKLINK_FAKE_HEALTH_SECONDS makes each health reading take that long, and each
 * reading's number is written to health.calls beside the frames. LIVEPRESENTER_DECKLINK_FAKE_LIE
 * stands in for a card that lies: "profile" lists a profile outside the ABI on a card in pairs,
 * "activate" says yes to a profile without changing it, "huge" counts more frames than a card
 * could, and "backwards" counts fewer frames each reading. LIVEPRESENTER_DECKLINK_FAKE_UNCOUNTED
 * stands in for a card that can't say which frames were late or dropped, as the real shim's is.
 * A file named replug beside the frames unplugs every card and plugs it back in, once: it is there
 * to list and start, but no output runs until it is started again.
 *
 * Build: cc -dynamiclib -o liblivepresenter_decklink.dylib fake.c
 * Add -DLP_FAKE_ABI=N to build one that claims another ABI version.
 */
#include <fcntl.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "livepresenter_decklink.h"

#ifndef LP_FAKE_ABI
#define LP_FAKE_ABI LP_DL_ABI_VERSION
#endif

#define FAKE_MAX 32
#define MODES_MAX 16
#define PROFILES_MAX 4
#define CODE(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))

static lp_dl_endpoint endpoints[FAKE_MAX];
static int32_t endpoint_total;
static lp_dl_mode modes[MODES_MAX];
static int32_t mode_total;
static lp_dl_profile profiles[PROFILES_MAX];
static int32_t profile_total;
static struct {
    uint64_t group;
    uint32_t subs;
    int paired;
} cards[FAKE_MAX];
static int card_total;
static struct {
    uint64_t group;
    uint32_t profile;
} kept[FAKE_MAX];
static int kept_total;

static struct {
    int running;
    uint32_t connection, display_mode, pixel_format, keying, width, height;
    uint64_t frames, dropped, sounded;
    float peak[2];
    uint32_t most;
} outputs[FAKE_MAX];

static const struct {
    const char *name;
    uint32_t code, width, height, flags;
    int64_t duration, scale;
} KNOWN[] = {
    {"NTSC", CODE('n', 't', 's', 'c'), 720, 486, LP_DL_MODE_INTERLACED, 1001, 30000},
    {"720p50", CODE('h', 'p', '5', '0'), 1280, 720, 0, 1000, 50000},
    {"720p59.94", CODE('h', 'p', '5', '9'), 1280, 720, 0, 1001, 60000},
    {"1080i50", CODE('H', 'i', '5', '0'), 1920, 1080, LP_DL_MODE_INTERLACED, 1000, 25000},
    {"1080i59.94", CODE('H', 'i', '5', '9'), 1920, 1080, LP_DL_MODE_INTERLACED, 1001, 30000},
    {"1080p25", CODE('H', 'p', '2', '5'), 1920, 1080, 0, 1000, 25000},
    {"1080p29.97", CODE('H', 'p', '2', '9'), 1920, 1080, 0, 1001, 30000},
    {"1080p50", CODE('H', 'p', '5', '0'), 1920, 1080, 0, 1000, 50000},
    {"1080p59.94", CODE('H', 'p', '5', '9'), 1920, 1080, 0, 1001, 60000},
    {"2160p25", CODE('4', 'k', '2', '5'), 3840, 2160, 0, 1000, 25000},
    {"2160p29.97", CODE('4', 'k', '2', '9'), 3840, 2160, 0, 1001, 30000},
};

static const char *spec(void) {
    const char *spec = getenv("LIVEPRESENTER_DECKLINK_FAKE");
    return spec == NULL ? "" : spec;
}

static int fake_is(const char *mode) {
    return strcmp(spec(), mode) == 0;
}

static void stall(void) {
    for (;;) pause();
}

uint32_t lp_dl_abi_version(void) {
    if (fake_is("stuck-load")) stall();
    return LP_FAKE_ABI;
}

/* The profiles a card of `subs` sub-devices offers, the default first; returns how many. */
static int offered_profiles(uint32_t subs, int paired, uint32_t *out) {
    if (subs == 2 || paired) {
        out[0] = LP_DL_PROFILE_TWO_HALF, out[1] = LP_DL_PROFILE_ONE_FULL;
        return 2;
    }
    if (subs == 4) {
        out[0] = LP_DL_PROFILE_FOUR_HALF, out[1] = LP_DL_PROFILE_TWO_FULL, out[2] = LP_DL_PROFILE_ONE_FULL;
        return 3;
    }
    return 0;
}

/* A file only this user can read, replaced whole, never through a symlink. */
static FILE *private_file(const char *path) {
    if (path[0] != '/') return NULL;
    int fd = open(path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NULL;
    FILE *file = fdopen(fd, "wb");
    if (file == NULL) close(fd);
    return file;
}

static int profile_path(char *path, size_t size, uint64_t group) {
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    if (dir == NULL || *dir == '\0') return 0;
    return snprintf(path, size, "%s/%016" PRIx64 ".profile", dir, group) < (int)size;
}

static uint32_t active_profile(uint64_t group, const uint32_t *offered, int count) {
    uint32_t found = 0;
    char path[1024];
    if (profile_path(path, sizeof path, group)) {
        FILE *f = fopen(path, "r");
        if (f != NULL) {
            if (fscanf(f, "%x", &found) != 1) found = 0;
            fclose(f);
        }
    } else {
        for (int i = 0; i < kept_total; i++) {
            if (kept[i].group == group) found = kept[i].profile;
        }
    }
    for (int i = 0; i < count; i++) {
        if (offered[i] == found) return found;
    }
    return count > 0 ? offered[0] : 0;
}

static void keep_profile(uint64_t group, uint32_t profile) {
    char path[1024];
    if (profile_path(path, sizeof path, group)) {
        FILE *f = private_file(path);
        if (f != NULL) {
            fprintf(f, "%x\n", profile);
            fclose(f);
        }
        return;
    }
    for (int i = 0; i < kept_total; i++) {
        if (kept[i].group == group) {
            kept[i].profile = profile;
            return;
        }
    }
    if (kept_total < FAKE_MAX) kept[kept_total].group = group, kept[kept_total++].profile = profile;
}

static void add_card(const char *model, uint64_t group, uint32_t subs, uint32_t connections,
                     uint32_t keying) {
    uint32_t offered[PROFILES_MAX], on = subs;
    int paired = strstr(model, "Duo 2") != NULL || strstr(model, "Quad 2") != NULL;
    int count = offered_profiles(subs, paired, offered);
    uint32_t duplex = subs > 1 ? LP_DL_DUPLEX_HALF : LP_DL_DUPLEX_FULL;
    if (card_total < FAKE_MAX) {
        cards[card_total].group = group, cards[card_total].subs = subs, cards[card_total++].paired = paired;
    }
    if (count > 0) {
        uint32_t active = active_profile(group, offered, count);
        on = ((active >> 24) - '0') * (paired ? subs / 2 : 1);
        duplex = ((active >> 8) & 0xff) == 'f' ? LP_DL_DUPLEX_FULL : LP_DL_DUPLEX_HALF;
    }
    for (uint32_t i = 0; i < subs && endpoint_total < FAKE_MAX; i++) {
        lp_dl_endpoint *e = &endpoints[endpoint_total++];
        memset(e, 0, sizeof *e);
        snprintf(e->model_name, sizeof e->model_name, "%s", model);
        snprintf(e->display_name, sizeof e->display_name, "%s (%u)", model, i + 1);
        e->persistent_id = group + i;
        e->group_id = group;
        e->sub_device_index = i;
        e->sub_device_count = subs;
        e->output_connections = connections;
        e->duplex = i < on ? duplex : LP_DL_DUPLEX_INACTIVE;
        e->keying = keying;
    }
}

static const char *const ODD_MODES[] = {"huge-modes", "bad-mode-size", "bad-mode-rate", "bad-mode-code",
                                        "foreign-mode-connection", "duplicate-mode"};

/* Fills endpoints from the spec; returns their number or a negative LP_DL_ERR_*. */
static int32_t fill(void) {
    const char *spec_now = spec();
    endpoint_total = 0;
    card_total = 0;
    if (*spec_now == '\0') return 0;
    if (fake_is("no-driver")) return LP_DL_ERR_NO_DRIVER;
    if (fake_is("huge-count")) return 1000000;
    for (size_t i = 0; i < sizeof ODD_MODES / sizeof *ODD_MODES; i++) {
        if (fake_is(ODD_MODES[i])) {
            add_card("Odd Modes", 0x80, 1, LP_DL_CONNECTION_SDI, 0);
            return endpoint_total;
        }
    }
    if (fake_is("unterminated")) {
        add_card("Unterminated", 0x10, 1, LP_DL_CONNECTION_SDI, 0);
        memset(endpoints[0].model_name, 'A', sizeof endpoints[0].model_name);
        return endpoint_total;
    }
    if (fake_is("bad-duplex")) {
        add_card("Odd Duplex", 0x20, 1, LP_DL_CONNECTION_SDI, 0);
        endpoints[0].duplex = 77;
        return endpoint_total;
    }
    if (fake_is("bad-keying")) {
        add_card("Odd Keying", 0x24, 1, LP_DL_CONNECTION_SDI, 1u << 5);
        return endpoint_total;
    }
    if (fake_is("stuck")) stall();
    if (fake_is("same-place")) {
        add_card("Twin", 0x30, 2, LP_DL_CONNECTION_SDI, 0);
        endpoints[1].sub_device_index = 0;
        return endpoint_total;
    }
    if (fake_is("mixed-card")) {
        add_card("Alpha", 0x40, 2, LP_DL_CONNECTION_SDI, 0);
        snprintf(endpoints[1].model_name, sizeof endpoints[1].model_name, "Beta");
        return endpoint_total;
    }
    if (fake_is("spoofed-name")) {
        add_card("Card", 0x50, 1, LP_DL_CONNECTION_SDI, 0);
        snprintf(endpoints[0].model_name, sizeof endpoints[0].model_name,
                 "Card \xe2\x80\xae" "4K\xe2\x80\x8b");
        return endpoint_total;
    }
    if (fake_is("bad-utf8")) {
        add_card("Card", 0x60, 1, LP_DL_CONNECTION_SDI, 0);
        snprintf(endpoints[0].model_name, sizeof endpoints[0].model_name, "Card\xff\xfe");
        return endpoint_total;
    }
    if (fake_is("blank-name")) {
        add_card("Card", 0x70, 1, LP_DL_CONNECTION_SDI, 0);
        snprintf(endpoints[0].model_name, sizeof endpoints[0].model_name, "\x01\n ");
        return endpoint_total;
    }
    char *copy = strdup(spec_now);
    if (copy == NULL) return LP_DL_ERR_FAILED;
    char *outer = NULL;
    for (char *card = strtok_r(copy, ";", &outer); card != NULL; card = strtok_r(NULL, ";", &outer)) {
        char *inner = NULL;
        char *model = strtok_r(card, "|", &inner);
        char *group = strtok_r(NULL, "|", &inner);
        char *subs = strtok_r(NULL, "|", &inner);
        char *connections = strtok_r(NULL, "|", &inner);
        char *keying = strtok_r(NULL, "|", &inner);
        if (model == NULL || group == NULL || subs == NULL || connections == NULL) {
            free(copy);
            return LP_DL_ERR_FAILED;
        }
        add_card(model, strtoull(group, NULL, 16), (uint32_t)strtoul(subs, NULL, 10),
                 (uint32_t)strtoul(connections, NULL, 10),
                 keying == NULL ? 0 : (uint32_t)strtoul(keying, NULL, 10));
    }
    free(copy);
    return endpoint_total;
}

int32_t lp_dl_endpoint_count(void) {
    static int listed;
    char path[1024];
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    FILE *calls = dir != NULL && snprintf(path, sizeof path, "%s/cards.calls", dir) < (int)sizeof path ? private_file(path) : NULL;
    if (calls != NULL && (fprintf(calls, "%d\n", ++listed) < 0 || fclose(calls) != 0)) return LP_DL_ERR_FAILED;
    return fill();
}

int32_t lp_dl_endpoint_get(uint32_t index, lp_dl_endpoint *out) {
    if (out == NULL || index >= (uint32_t)endpoint_total) return LP_DL_ERR_OUT_OF_RANGE;
    *out = endpoints[index];
    return LP_DL_OK;
}

/* The index of endpoint `id`, or -1. */
static int find(uint64_t id) {
    if (fill() < 0) return -1;
    for (int i = 0; i < endpoint_total; i++) {
        if (endpoints[i].persistent_id == id) return i;
    }
    return -1;
}

static void list_modes(const lp_dl_endpoint *e) {
    int uhd = strstr(e->model_name, "4K") != NULL || strstr(e->model_name, "8K") != NULL;
    int yuv_only = strstr(e->model_name, "YUV") != NULL;
    mode_total = 0;
    for (size_t i = 0; i < sizeof KNOWN / sizeof *KNOWN && mode_total < MODES_MAX; i++) {
        uint32_t connections = e->output_connections;
        if (KNOWN[i].width == 720) connections &= LP_DL_CONNECTION_SDI;
        if (KNOWN[i].width == 3840 && !uhd) connections = 0;
        if (connections == 0) continue;
        lp_dl_mode *m = &modes[mode_total++];
        memset(m, 0, sizeof *m);
        snprintf(m->name, sizeof m->name, "%s", KNOWN[i].name);
        m->display_mode = KNOWN[i].code;
        m->width = KNOWN[i].width;
        m->height = KNOWN[i].height;
        m->flags = KNOWN[i].flags;
        m->frame_duration = KNOWN[i].duration;
        m->time_scale = KNOWN[i].scale;
        m->connections = connections;
        m->pixel_formats = LP_DL_FORMAT_8BIT_YUV | LP_DL_FORMAT_10BIT_YUV;
        if (!yuv_only) m->pixel_formats |= LP_DL_FORMAT_8BIT_BGRA | LP_DL_FORMAT_10BIT_RGB;
    }
    if (fake_is("bad-mode-size")) modes[1].width = 0;
    if (fake_is("bad-mode-rate")) modes[1].frame_duration = 1, modes[1].time_scale = 1000;
    if (fake_is("bad-mode-code")) modes[1].display_mode = 0x01020304;
    if (fake_is("foreign-mode-connection")) modes[1].connections = LP_DL_CONNECTION_HDMI;
    if (fake_is("duplicate-mode")) modes[2].display_mode = modes[1].display_mode;
}

int32_t lp_dl_mode_count(uint64_t persistent_id) {
    int i = find(persistent_id);
    if (i < 0) return LP_DL_ERR_OUT_OF_RANGE;
    if (fake_is("huge-modes")) return 100000;
    list_modes(&endpoints[i]);
    return mode_total;
}

int32_t lp_dl_mode_get(uint32_t index, lp_dl_mode *out) {
    if (out == NULL || index >= (uint32_t)mode_total) return LP_DL_ERR_OUT_OF_RANGE;
    *out = modes[index];
    return LP_DL_OK;
}

static int frame_path(char *path, size_t size, uint64_t id, const char *suffix) {
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    if (dir == NULL || *dir == '\0') return 0;
    return snprintf(path, size, "%s/%016" PRIx64 ".frame%s", dir, id, suffix) < (int)size;
}

static int32_t write_frame(int i, uint64_t persistent_id, const uint8_t *bgra, uint32_t row_bytes);

static void replug(void) {
    char path[1024];
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    if (dir == NULL || snprintf(path, sizeof path, "%s/replug", dir) >= (int)sizeof path || unlink(path) != 0) return;
    for (int i = 0; i < FAKE_MAX; i++) outputs[i].running = 0;
}

int32_t lp_dl_output_start(uint64_t persistent_id, uint32_t connection, uint32_t display_mode,
                           uint32_t pixel_format, uint32_t keying) {
    int i = find(persistent_id);
    if (i < 0) return LP_DL_ERR_OUT_OF_RANGE;
    if (endpoints[i].duplex == LP_DL_DUPLEX_INACTIVE) return LP_DL_ERR_FAILED;
    if (connection == 0 || (connection & (connection - 1)) != 0) return LP_DL_ERR_UNSUPPORTED;
    if (pixel_format == 0 || (pixel_format & (pixel_format - 1)) != 0) return LP_DL_ERR_UNSUPPORTED;
    if ((keying & (keying - 1)) != 0 || (keying & ~endpoints[i].keying) != 0) return LP_DL_ERR_UNSUPPORTED;
    if (keying != 0 && pixel_format != LP_DL_FORMAT_8BIT_BGRA) return LP_DL_ERR_UNSUPPORTED;
    const char *delay = getenv("LIVEPRESENTER_DECKLINK_FAKE_START_SECONDS");
    if (delay != NULL) sleep((unsigned)atoi(delay));
    list_modes(&endpoints[i]);
    for (int m = 0; m < mode_total; m++) {
        if (modes[m].display_mode != display_mode) continue;
        if ((modes[m].connections & connection) == 0 || (modes[m].pixel_formats & pixel_format) == 0) break;
        outputs[i].running = 1;
        outputs[i].connection = connection;
        outputs[i].display_mode = display_mode;
        outputs[i].pixel_format = pixel_format;
        outputs[i].keying = keying;
        outputs[i].width = modes[m].width;
        outputs[i].height = modes[m].height;
        outputs[i].frames = 0;
        outputs[i].dropped = 0;
        outputs[i].sounded = outputs[i].most = 0;
        outputs[i].peak[0] = outputs[i].peak[1] = 0;
        return write_frame(i, persistent_id, NULL, 0);
    }
    return LP_DL_ERR_UNSUPPORTED;
}

static int32_t write_frame(int i, uint64_t persistent_id, const uint8_t *bgra, uint32_t row_bytes) {
    char path[1024], staged[1040];
    if (!frame_path(path, sizeof path, persistent_id, "") ||
        !frame_path(staged, sizeof staged, persistent_id, ".part")) {
        return LP_DL_OK;
    }
    FILE *f = private_file(staged);
    if (f == NULL) return LP_DL_ERR_FAILED;
    uint32_t code = outputs[i].display_mode;
    fprintf(f, "%u %u %c%c%c%c %u %u %" PRIu64 " %u\n", outputs[i].width, outputs[i].height,
            (char)(code >> 24), (char)(code >> 16), (char)(code >> 8), (char)code,
            outputs[i].connection, outputs[i].pixel_format, outputs[i].frames, outputs[i].keying);
    for (uint32_t y = 0; bgra != NULL && y < outputs[i].height; y++) {
        fwrite(bgra + (size_t)y * row_bytes, 4, outputs[i].width, f);
    }
    if (fclose(f) != 0 || rename(staged, path) != 0) return LP_DL_ERR_FAILED;
    return LP_DL_OK;
}

int32_t lp_dl_output_frame(uint64_t persistent_id, const uint8_t *bgra, uint32_t width,
                           uint32_t height, uint32_t row_bytes) {
    replug();
    int i = find(persistent_id);
    if (i < 0 || !outputs[i].running || bgra == NULL) return LP_DL_ERR_FAILED;
    if (width != outputs[i].width || height != outputs[i].height || row_bytes < width * 4) {
        return LP_DL_ERR_UNSUPPORTED;
    }
    const char *error = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAME_ERROR");
    if (error != NULL && outputs[i].frames >= 2) return (int32_t)atoi(error);
    const char *every = getenv("LIVEPRESENTER_DECKLINK_FAKE_DROP_EVERY");
    if (every != NULL && atoi(every) > 0 &&
        (outputs[i].frames + outputs[i].dropped + 1) % (uint64_t)atoi(every) == 0) {
        outputs[i].dropped++;
        return LP_DL_OK;
    }
    outputs[i].frames++;
    return write_frame(i, persistent_id, bgra, row_bytes);
}

int32_t lp_dl_output_sound(uint64_t persistent_id, const float *stereo, uint32_t frames) {
    int i = find(persistent_id);
    if (i < 0 || !outputs[i].running || stereo == NULL) return LP_DL_ERR_FAILED;
    for (uint64_t n = 0; n < (uint64_t)frames * 2; n++) {
        float level = fabsf(stereo[n]);
        if (level > outputs[i].peak[n % 2]) outputs[i].peak[n % 2] = level;
    }
    outputs[i].sounded += frames;
    if (frames > outputs[i].most) outputs[i].most = frames;
    char path[1024], staged[1040];
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    if (dir != NULL && snprintf(path, sizeof path, "%s/stall", dir) < (int)sizeof path && unlink(path) == 0) sleep(1);
    if (!frame_path(path, sizeof path, persistent_id, ".sound") ||
        !frame_path(staged, sizeof staged, persistent_id, ".sound.part")) {
        return LP_DL_OK;
    }
    FILE *f = private_file(staged);
    if (f == NULL) return LP_DL_ERR_FAILED;
    fprintf(f, "%" PRIu64 " %.3f %.3f %" PRIu32 "\n", outputs[i].sounded, outputs[i].peak[0], outputs[i].peak[1], outputs[i].most);
    if (fclose(f) != 0 || rename(staged, path) != 0) return LP_DL_ERR_FAILED;
    return LP_DL_OK;
}

int32_t lp_dl_output_stop(uint64_t persistent_id) {
    int i = find(persistent_id);
    if (i < 0) return LP_DL_ERR_OUT_OF_RANGE;
    if (getenv("LIVEPRESENTER_DECKLINK_FAKE_STOP_FAILS") != NULL) return LP_DL_ERR_FAILED;
    outputs[i].running = 0;
    char path[1024];
    if (frame_path(path, sizeof path, persistent_id, "")) unlink(path);
    if (frame_path(path, sizeof path, persistent_id, ".sound")) unlink(path);
    return LP_DL_OK;
}

/* The index of card `group` in cards, or -1. */
static int find_card(uint64_t group) {
    if (fill() < 0) return -1;
    for (int i = 0; i < card_total; i++) {
        if (cards[i].group == group) return i;
    }
    return -1;
}

static int lie(const char *what) {
    const char *lie = getenv("LIVEPRESENTER_DECKLINK_FAKE_LIE");
    return lie != NULL && strcmp(lie, what) == 0;
}

int32_t lp_dl_profile_count(uint64_t group_id) {
    int c = find_card(group_id);
    if (c < 0) return LP_DL_ERR_OUT_OF_RANGE;
    uint32_t offered[PROFILES_MAX];
    int count = offered_profiles(cards[c].subs, cards[c].paired, offered);
    uint32_t active = active_profile(group_id, offered, count);
    for (int i = 0; i < count; i++) {
        profiles[i].profile_id = offered[i];
        profiles[i].active = offered[i] == active;
    }
    if (cards[c].paired && lie("profile")) profiles[1].profile_id = CODE('x', 'x', 'x', 'x');
    profile_total = count;
    return profile_total;
}

int32_t lp_dl_profile_get(uint32_t index, lp_dl_profile *out) {
    if (out == NULL || index >= (uint32_t)profile_total) return LP_DL_ERR_OUT_OF_RANGE;
    *out = profiles[index];
    return LP_DL_OK;
}

int32_t lp_dl_profile_activate(uint64_t group_id, uint32_t profile_id) {
    int c = find_card(group_id);
    if (c < 0) return LP_DL_ERR_OUT_OF_RANGE;
    uint32_t offered[PROFILES_MAX];
    int count = offered_profiles(cards[c].subs, cards[c].paired, offered);
    for (int i = 0; i < count; i++) {
        if (offered[i] != profile_id) continue;
        if (lie("activate")) return LP_DL_OK;
        uint32_t keeps = ((profile_id >> 24) - '0') * (cards[c].paired ? cards[c].subs / 2 : 1);
        for (int e = 0; e < endpoint_total; e++) {
            if (endpoints[e].group_id == group_id && endpoints[e].sub_device_index >= keeps) {
                lp_dl_output_stop(endpoints[e].persistent_id);
            }
        }
        keep_profile(group_id, profile_id);
        return LP_DL_OK;
    }
    return LP_DL_ERR_UNSUPPORTED;
}

int32_t lp_dl_output_health(uint64_t persistent_id, lp_dl_health *out) {
    replug();
    int i = find(persistent_id);
    if (i < 0 || out == NULL || !outputs[i].running) return LP_DL_ERR_FAILED;
    static unsigned long long calls;
    calls++;
    char path[1024];
    const char *dir = getenv("LIVEPRESENTER_DECKLINK_FAKE_FRAMES");
    if (dir != NULL && snprintf(path, sizeof path, "%s/health.calls", dir) < (int)sizeof path) {
        FILE *file = private_file(path);
        if (file != NULL) {
            fprintf(file, "%llu\n", calls);
            fclose(file);
        }
    }
    const char *slow = getenv("LIVEPRESENTER_DECKLINK_FAKE_HEALTH_SECONDS");
    if (slow != NULL) sleep((unsigned)atoi(slow));
    memset(out, 0, sizeof *out);
    const char *reference = getenv("LIVEPRESENTER_DECKLINK_FAKE_REFERENCE");
    uint32_t sdi = LP_DL_CONNECTION_SDI | LP_DL_CONNECTION_OPTICAL_SDI;
    if (reference == NULL) {
        out->reference = (endpoints[i].output_connections & sdi) ? LP_DL_REFERENCE_NONE : LP_DL_REFERENCE_UNSUPPORTED;
    } else if (strcmp(reference, "unlocked") == 0) {
        out->reference = LP_DL_REFERENCE_UNLOCKED;
    } else if (strncmp(reference, "locked:", 7) == 0 && strlen(reference) == 11) {
        out->reference = LP_DL_REFERENCE_LOCKED;
        out->reference_mode = CODE(reference[7], reference[8], reference[9], reference[10]);
    } else {
        out->reference = 9;
    }
    out->completed = outputs[i].frames;
    out->dropped = outputs[i].dropped;
    if (getenv("LIVEPRESENTER_DECKLINK_FAKE_UNCOUNTED") != NULL) out->late = out->dropped = LP_DL_FRAMES_UNKNOWN;
    if (lie("huge")) out->completed = UINT64_MAX;
    if (lie("backwards")) out->completed = 1000000 - calls * 1000;
    return LP_DL_OK;
}
