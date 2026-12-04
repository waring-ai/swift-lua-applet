#pragma once
#import "LuaMetalInternal.h"

#define METAL_HEAP "lua-metal.heap"
#define ARGUMENT_BUFFER "lua-metal.argument-buffer"
#define METAL4_QUEUE "lua-metal.metal4-queue"

typedef struct {
    MetalHandle handle;
    CFTypeRef layout;
    // The second uservalue retains the pipeline and all resource handles, including buffer versions.
    CFTypeRef resources[SlotCount];
    BufferStorage *versions[SlotCount];
    NSUInteger maxThreads;
} ArgumentBuffer;

#pragma GCC visibility push(hidden)
CFTypeRef newArgumentLayout(id<MTLFunction> function, id<MTLBufferBinding> binding);
CFTypeRef computeArgumentLayout(lua_State *L, NSUInteger slot);
CFTypeRef renderArgumentLayout(lua_State *L, NSUInteger slot, const char *stage);
int makeArgumentBuffer(lua_State *L);
int releaseArgumentBuffer(lua_State *L);
int makeMetalHeap(lua_State *L);
int makeHeapBuffer(lua_State *L);
int supportsMetal4(lua_State *L);
int makeMetal4Queue(lua_State *L);
int submitMetal4(lua_State *L);
int releaseComputePipeline(lua_State *L);

typedef struct {
    ArgumentBuffer *arguments;
    BufferStorage *storage;
    int stackIndex;
    CFTypeRef accelerationStructure;
    CFTypeRef instancedMeshes;
    CFTypeRef texture;
    int textureIndex;
    const char *bytes;
    size_t length;
} DispatchInput;

typedef struct {
    CFTypeRef pipeline;
    MTLSize grid, group;
    DispatchInput inputs[SlotCount];
    NSUInteger lengths[SlotCount];
    CFTypeRef intersectionTables[SlotCount];
} Metal4Dispatch;

NSString *runMetal4(Context *context, MetalHandle *queue, const Metal4Dispatch *passes, NSUInteger count);
#pragma GCC visibility pop
