// A miniaudio node with room for its owner: ma_node_base must be embedded by
// value, and its size is only known here. zaudio has no binding for this.
#include "miniaudio.h"

typedef struct {
    ma_node_base base;
    void* owner;
} agon_bus_node;

ma_result agonBusNodeCreate(ma_node_graph* graph, const ma_node_config* config, void* owner, ma_node** out) {
    agon_bus_node* node = (agon_bus_node*)ma_malloc(sizeof(agon_bus_node), NULL);
    if (node == NULL) return MA_OUT_OF_MEMORY;
    node->owner = owner;
    ma_result result = ma_node_init(graph, config, NULL, node);
    if (result != MA_SUCCESS) {
        ma_free(node, NULL);
        return result;
    }
    *out = node;
    return MA_SUCCESS;
}

void agonBusNodeDestroy(ma_node* node) {
    ma_node_uninit(node, NULL);
    ma_free(node, NULL);
}

void* agonBusNodeOwner(ma_node* node) {
    return ((agon_bus_node*)node)->owner;
}
