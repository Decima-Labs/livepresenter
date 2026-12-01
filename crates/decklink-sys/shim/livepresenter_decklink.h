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

#define LP_DL_ABI_VERSION 1u

#define LP_DL_NAME_BYTES 128

/* An error from lp_dl_endpoint_count or lp_dl_endpoint_get. */
#define LP_DL_OK 0
#define LP_DL_ERR_NO_DRIVER (-1)
#define LP_DL_ERR_OUT_OF_RANGE (-2)
#define LP_DL_ERR_FAILED (-3)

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

/* One IDeckLink the iterator returns: a sub-device of a card. Names are NUL-terminated UTF-8. */
typedef struct lp_dl_endpoint {
    char model_name[LP_DL_NAME_BYTES];
    char display_name[LP_DL_NAME_BYTES];
    uint64_t persistent_id;      /* BMDDeckLinkPersistentID */
    uint64_t group_id;           /* BMDDeckLinkDeviceGroupID: the same for every sub-device of a card */
    uint32_t sub_device_index;   /* BMDDeckLinkSubDeviceIndex */
    uint32_t sub_device_count;   /* BMDDeckLinkNumberOfSubDevices */
    uint32_t output_connections; /* BMDDeckLinkVideoOutputConnections, as LP_DL_CONNECTION_* bits */
    uint32_t duplex;             /* BMDDeckLinkDuplex, as LP_DL_DUPLEX_* */
} lp_dl_endpoint;

uint32_t lp_dl_abi_version(void);

/* Enumerates the endpoints now present and returns how many, or a negative LP_DL_ERR_*. */
int32_t lp_dl_endpoint_count(void);

/* Fills *out with endpoint `index` from the last lp_dl_endpoint_count. Returns LP_DL_OK or a
 * negative LP_DL_ERR_*. */
int32_t lp_dl_endpoint_get(uint32_t index, lp_dl_endpoint *out);

#endif
