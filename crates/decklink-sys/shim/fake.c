/*
 * A fake DeckLink shim for verification loops: the same ABI as the real one, with cards described
 * by LIVEPRESENTER_DECKLINK_FAKE. Never shipped.
 *
 *   unset or empty           no cards
 *   no-driver                Desktop Video isn't installed
 *   huge-count               claims more endpoints than any machine holds
 *   unterminated             one endpoint whose model name has no NUL
 *   bad-duplex               one endpoint with a duplex value outside the ABI
 *   MODEL|GROUP|SUBS|CONN;…  cards: GROUP in hex, SUBS sub-devices, CONN the connection bits
 *
 * Build: cc -dynamiclib -o liblivepresenter_decklink.dylib fake.c
 * Add -DLP_FAKE_ABI=N to build one that claims another ABI version.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "livepresenter_decklink.h"

#ifndef LP_FAKE_ABI
#define LP_FAKE_ABI LP_DL_ABI_VERSION
#endif

#define FAKE_MAX 32

static lp_dl_endpoint endpoints[FAKE_MAX];
static int32_t endpoint_total;

uint32_t lp_dl_abi_version(void) { return LP_FAKE_ABI; }

static void add_card(const char *model, uint64_t group, uint32_t subs, uint32_t connections) {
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
        e->duplex = subs > 1 ? LP_DL_DUPLEX_HALF : LP_DL_DUPLEX_FULL;
    }
}

int32_t lp_dl_endpoint_count(void) {
    const char *spec = getenv("LIVEPRESENTER_DECKLINK_FAKE");
    endpoint_total = 0;
    if (spec == NULL || *spec == '\0') return 0;
    if (strcmp(spec, "no-driver") == 0) return LP_DL_ERR_NO_DRIVER;
    if (strcmp(spec, "huge-count") == 0) return 1000000;
    if (strcmp(spec, "unterminated") == 0) {
        add_card("Unterminated", 0x10, 1, LP_DL_CONNECTION_SDI);
        memset(endpoints[0].model_name, 'A', sizeof endpoints[0].model_name);
        return endpoint_total;
    }
    if (strcmp(spec, "bad-duplex") == 0) {
        add_card("Odd Duplex", 0x20, 1, LP_DL_CONNECTION_SDI);
        endpoints[0].duplex = 77;
        return endpoint_total;
    }
    char *copy = strdup(spec);
    if (copy == NULL) return LP_DL_ERR_FAILED;
    char *outer = NULL;
    for (char *card = strtok_r(copy, ";", &outer); card != NULL; card = strtok_r(NULL, ";", &outer)) {
        char *inner = NULL;
        char *model = strtok_r(card, "|", &inner);
        char *group = strtok_r(NULL, "|", &inner);
        char *subs = strtok_r(NULL, "|", &inner);
        char *connections = strtok_r(NULL, "|", &inner);
        if (model == NULL || group == NULL || subs == NULL || connections == NULL) {
            free(copy);
            return LP_DL_ERR_FAILED;
        }
        add_card(model, strtoull(group, NULL, 16), (uint32_t)strtoul(subs, NULL, 10),
                 (uint32_t)strtoul(connections, NULL, 10));
    }
    free(copy);
    return endpoint_total;
}

int32_t lp_dl_endpoint_get(uint32_t index, lp_dl_endpoint *out) {
    if (out == NULL || index >= (uint32_t)endpoint_total) return LP_DL_ERR_OUT_OF_RANGE;
    *out = endpoints[index];
    return LP_DL_OK;
}
