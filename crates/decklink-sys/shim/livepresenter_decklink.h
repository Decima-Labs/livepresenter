/*
 * The narrow C ABI between the LivePresenter engine and a DeckLink shim.
 *
 * The engine loads a shim at run time, so it starts without Desktop Video installed. The real
 * shim wraps Blackmagic's DeckLinkAPI; fake.c implements the same ABI so verification loops can
 * prove every DeckLink feature with no card. Change LP_DL_ABI_VERSION with any change here: the
 * engine refuses a shim whose version differs.
 *
 * Every function may be called from any thread, but never from two threads at once.
 */
#ifndef LIVEPRESENTER_DECKLINK_H
#define LIVEPRESENTER_DECKLINK_H

#include <stdint.h>

#define LP_DL_ABI_VERSION 6u

#define LP_DL_NAME_BYTES 128

/* An error any function below may return. */
#define LP_DL_OK 0
#define LP_DL_ERR_NO_DRIVER (-1)
#define LP_DL_ERR_OUT_OF_RANGE (-2)
#define LP_DL_ERR_FAILED (-3)
#define LP_DL_ERR_UNSUPPORTED (-4) /* the endpoint can't output what was asked */

/* Bits of lp_dl_endpoint.output_connections, the same as BMDVideoConnection. */
#define LP_DL_CONNECTION_SDI (1u << 0)
#define LP_DL_CONNECTION_HDMI (1u << 1)
#define LP_DL_CONNECTION_OPTICAL_SDI (1u << 2)
#define LP_DL_CONNECTION_COMPONENT (1u << 3)
#define LP_DL_CONNECTION_COMPOSITE (1u << 4)
#define LP_DL_CONNECTION_SVIDEO (1u << 5)

/* Values of lp_dl_endpoint.duplex, from BMDDuplexMode. */
#define LP_DL_DUPLEX_INACTIVE 0u
#define LP_DL_DUPLEX_HALF 1u
#define LP_DL_DUPLEX_FULL 2u
#define LP_DL_DUPLEX_SIMPLEX 3u

/* Bits of lp_dl_endpoint.keying and the keying argument of lp_dl_output_start. */
#define LP_DL_KEYING_INTERNAL (1u << 0) /* BMDDeckLinkSupportsInternalKeying: mixed over the card's input */
#define LP_DL_KEYING_EXTERNAL (1u << 1) /* BMDDeckLinkSupportsExternalKeying: fill and key on two outputs */

/* One IDeckLink the iterator returns: a sub-device of a card. Names are NUL-terminated UTF-8. */
typedef struct lp_dl_endpoint {
    char model_name[LP_DL_NAME_BYTES];
    char display_name[LP_DL_NAME_BYTES];
    uint64_t persistent_id;      /* BMDDeckLinkPersistentID */
    uint64_t group_id;           /* BMDDeckLinkDeviceGroupID: the same for every sub-device of a card */
    uint32_t sub_device_index;   /* BMDDeckLinkSubDeviceIndex */
    uint32_t sub_device_count;   /* BMDDeckLinkNumberOfSubDevices: those the active profile turns off too */
    uint32_t output_connections; /* BMDDeckLinkVideoOutputConnections, as LP_DL_CONNECTION_* bits */
    uint32_t duplex;             /* BMDDeckLinkDuplex, as LP_DL_DUPLEX_* */
    uint32_t keying;             /* LP_DL_KEYING_* bits it supports */
} lp_dl_endpoint;

/* Bits of lp_dl_mode.pixel_formats, each one BMDPixelFormat. */
#define LP_DL_FORMAT_8BIT_YUV (1u << 0)  /* bmdFormat8BitYUV */
#define LP_DL_FORMAT_10BIT_YUV (1u << 1) /* bmdFormat10BitYUV */
#define LP_DL_FORMAT_8BIT_BGRA (1u << 2) /* bmdFormat8BitBGRA */
#define LP_DL_FORMAT_10BIT_RGB (1u << 3) /* bmdFormat10BitRGB */

/* Bits of lp_dl_mode.flags. */
#define LP_DL_MODE_INTERLACED (1u << 0)

/* One display mode an endpoint can output, from IDeckLinkOutput's display mode iterator. */
typedef struct lp_dl_mode {
    char name[LP_DL_NAME_BYTES];
    uint32_t display_mode;  /* BMDDisplayMode, a four-character code */
    uint32_t width;
    uint32_t height;
    uint32_t flags;         /* LP_DL_MODE_* */
    int64_t frame_duration; /* BMDTimeValue: a frame lasts frame_duration / time_scale seconds */
    int64_t time_scale;     /* BMDTimeScale */
    uint32_t connections;   /* LP_DL_CONNECTION_* bits it can go out on */
    uint32_t pixel_formats; /* LP_DL_FORMAT_* bits it can go out in */
} lp_dl_mode;

uint32_t lp_dl_abi_version(void);

/* Enumerates the endpoints now present and returns how many, or a negative LP_DL_ERR_*. */
int32_t lp_dl_endpoint_count(void);

/* Fills *out with endpoint `index` from the last lp_dl_endpoint_count. Returns LP_DL_OK or a
 * negative LP_DL_ERR_*. */
int32_t lp_dl_endpoint_get(uint32_t index, lp_dl_endpoint *out);

/* Enumerates the display modes endpoint `persistent_id` can output and returns how many, or a
 * negative LP_DL_ERR_*. */
int32_t lp_dl_mode_count(uint64_t persistent_id);

/* Fills *out with mode `index` from the last lp_dl_mode_count. */
int32_t lp_dl_mode_get(uint32_t index, lp_dl_mode *out);

/* Starts output on an endpoint: one LP_DL_CONNECTION_* bit, a display mode it listed and one
 * LP_DL_FORMAT_* bit that mode listed. `keying` is 0, or one LP_DL_KEYING_* bit the endpoint
 * listed, which turns on IDeckLinkKeyer at full level so each frame's alpha is the key; keying
 * needs LP_DL_FORMAT_8BIT_BGRA. Starting again replaces what was running; until the first frame
 * the endpoint shows black, or with keying, nothing over its fill. */
int32_t lp_dl_output_start(uint64_t persistent_id, uint32_t connection, uint32_t display_mode,
                           uint32_t pixel_format, uint32_t keying);

/* Shows a frame until the next one: 8-bit BGRA, `width` by `height`, which must be the started
 * mode's, with rows `row_bytes` apart. The shim reads only height * row_bytes bytes, copies them
 * before returning and converts them to the started pixel format. */
int32_t lp_dl_output_frame(uint64_t persistent_id, const uint8_t *bgra, uint32_t width,
                           uint32_t height, uint32_t row_bytes);

/* Plays `frames` frames of 48 kHz stereo sound, interleaved 32-bit float, embedded in a running
 * endpoint's output after the sound it was given before. The shim copies them before returning.
 * LP_DL_ERR_UNSUPPORTED when the endpoint can't carry sound. */
int32_t lp_dl_output_sound(uint64_t persistent_id, const float *stereo, uint32_t frames);

/* Stops output on an endpoint; stopping one that isn't running is LP_DL_OK. */
int32_t lp_dl_output_stop(uint64_t persistent_id);

/* Values of lp_dl_profile.profile_id, each one BMDProfileID: how many sub-devices a card splits
 * into and whether each is full or half duplex. */
#define LP_DL_PROFILE_ONE_FULL 0x31646664u  /* bmdProfileOneSubDeviceFullDuplex, '1dfd' */
#define LP_DL_PROFILE_ONE_HALF 0x31646864u  /* bmdProfileOneSubDeviceHalfDuplex, '1dhd' */
#define LP_DL_PROFILE_TWO_FULL 0x32646664u  /* bmdProfileTwoSubDevicesFullDuplex, '2dfd' */
#define LP_DL_PROFILE_TWO_HALF 0x32646864u  /* bmdProfileTwoSubDevicesHalfDuplex, '2dhd' */
#define LP_DL_PROFILE_FOUR_HALF 0x34646864u /* bmdProfileFourSubDevicesHalfDuplex, '4dhd' */

/* One way a card can split into sub-devices, from IDeckLinkProfileManager. */
typedef struct lp_dl_profile {
    uint32_t profile_id; /* LP_DL_PROFILE_* */
    uint32_t active;     /* 1 for the card's active profile, else 0 */
} lp_dl_profile;

/* Enumerates the profiles of the card whose device group is `group_id` and returns how many, 0
 * when the card has no profiles to choose between, or a negative LP_DL_ERR_*. */
int32_t lp_dl_profile_count(uint64_t group_id);

/* Fills *out with profile `index` from the last lp_dl_profile_count. */
int32_t lp_dl_profile_get(uint32_t index, lp_dl_profile *out);

/* Makes `profile_id` the active profile of every sub-device of card `group_id` that offers it, on a
 * Duo 2 or Quad 2 one pair at a time, and returns once the card has changed.
 * Sub-devices the new profile keeps keep their persistent ids. LP_DL_ERR_UNSUPPORTED when the
 * card doesn't list that profile. */
int32_t lp_dl_profile_activate(uint64_t group_id, uint32_t profile_id);

/* Values of lp_dl_health.reference, from IDeckLinkStatus: whether the card's reference input
 * (genlock) has a signal and the output is locked to it. */
#define LP_DL_REFERENCE_UNSUPPORTED 0u /* the card has no reference input */
#define LP_DL_REFERENCE_NONE 1u        /* no signal on the reference input; the output free-runs */
#define LP_DL_REFERENCE_UNLOCKED 2u    /* a signal the output isn't locked to */
#define LP_DL_REFERENCE_LOCKED 3u      /* locked to the signal */

/* A late or dropped count the card can't give, so it never reads as a clean output. */
#define LP_DL_FRAMES_UNKNOWN UINT64_MAX

/* How a running output is doing since it started. */
typedef struct lp_dl_health {
    uint32_t reference;      /* LP_DL_REFERENCE_* */
    uint32_t reference_mode; /* the display mode code of the reference signal when locked, else 0 */
    uint64_t completed;      /* frames shown on time, bmdOutputFrameCompleted */
    uint64_t late;           /* frames shown late, bmdOutputFrameDisplayedLate, or LP_DL_FRAMES_UNKNOWN */
    uint64_t dropped;        /* frames never shown, bmdOutputFrameDropped, or LP_DL_FRAMES_UNKNOWN */
} lp_dl_health;

/* Fills *out for a running endpoint; LP_DL_ERR_FAILED when it isn't running, or its card no longer
 * takes frames, even if no new one was sent. */
int32_t lp_dl_output_health(uint64_t persistent_id, lp_dl_health *out);

#endif
