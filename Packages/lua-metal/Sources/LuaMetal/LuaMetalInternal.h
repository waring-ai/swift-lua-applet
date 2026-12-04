#pragma once
#import "LuaMetal.h"
#import "lauxlib.h"

// The host links one Lua VM. All handles and quotas belong to that VM.
#define PIPELINE "lua-metal.pipeline"
#define COMPUTE_PIPELINE "lua-metal.compute-pipeline"
#define BUFFER "lua-metal.buffer"
#define BUFFER_STORAGE "lua-metal.buffer-storage"
#define TEXTURE "lua-metal.texture"
#define SAMPLER "lua-metal.sampler"
#define DEPTH "lua-metal.depth"
#define ENCODER "lua-metal.encoder"
#define CONTEXT "lua-metal.context"
enum { SlotCount = 8, MaxBytes = 4096, PassVertexLimit = 262144, ResourceBudget = 32 << 20 };

typedef struct {
    CFTypeRef object;
    size_t cost;
    size_t *usage;
} MetalHandle;

typedef struct {
    MetalHandle handle;
    NSUInteger pinnedPasses;
    BOOL gpuWritable;
} BufferStorage;

typedef struct {
    CFTypeRef queue;
    size_t textureBytes, bufferBytes, pipelines, samplers;
    BOOL rendering;
    __unsafe_unretained id<MTLCommandBuffer> frameCommand;
    __unsafe_unretained id<MTLTexture> drawableTexture;
    NSUInteger framePasses;
    BOOL frameFailed, presented;
} Context;

#pragma GCC visibility push(hidden)
void *newHandle(lua_State *L, const char *type, size_t size);
id<MTLCommandQueue> queueFor(Context *context);
BufferStorage *bufferStorage(lua_State *L, int argument);
void checkFramePass(lua_State *L, Context *context);
void pinStorageInTable(lua_State *L, int table, int version, BufferStorage *storage);
void pinFrameResources(lua_State *L, Context *context);
void checkResourceOwner(lua_State *L, int handle, Context *context);
void checkPipelineBudget(lua_State *L, Context *context);
int makeComputePipeline(lua_State *L);
int compute(lua_State *L);
int compute2D(lua_State *L);
#pragma GCC visibility pop
