#pragma once
#import "LuaMetal.h"
#import "lauxlib.h"

// The host links one Lua VM. All handles and quotas belong to that VM.
#define PIPELINE "lua-metal.pipeline"
#define COMPUTE_PIPELINE "lua-metal.compute-pipeline"
#define BUFFER "lua-metal.buffer"
#define TRIANGLE_STRUCTURE "lua-metal.triangle-structure"
#define BOX_STRUCTURE "lua-metal.box-structure"
#define INTERSECTION_TABLE "lua-metal.intersection-table"
#define INSTANCE_STRUCTURE "lua-metal.instance-structure"
#define ACCELERATION_WORK "lua-metal.acceleration-work"
#define INDIRECT_DRAW "lua-metal.indirect-draw"
#define BUFFER_STORAGE "lua-metal.buffer-storage"
#define TEXTURE "lua-metal.texture"
#define SAMPLER "lua-metal.sampler"
#define DEPTH "lua-metal.depth"
#define ENCODER "lua-metal.encoder"
#define CONTEXT "lua-metal.context"
// Opaque triangles keep the default geometry offset of zero.
enum { ProceduralFunctionIndex = 1 };
enum { SlotCount = 8, MaxBytes = 4096, PassVertexLimit = 262144 };
// Live textures have their own budget: a full-window drawable's depth and multisample attachments count towards it.
// Buffers, heaps, acceleration structures and readback staging use ResourceBudget.
enum { ResourceBudget = 32 << 20, TextureBudget = 256 << 20 };
enum { MaxPendingCommands = 16 };
enum { FramePassLimit = 16 };

typedef struct {
    CFTypeRef object;
    size_t cost;
    size_t *usage;
} MetalHandle;

typedef struct {
    MetalHandle handle;
    CFTypeRef meshes;
    NSUInteger count;
    BOOL containsBoxes;
    uint32_t meshIndices[];
} InstanceScene;

typedef struct {
    MetalHandle handle;
    NSUInteger pinnedPasses;
    BOOL gpuWritable;
} BufferStorage;

typedef struct {
    CFTypeRef queue, indirectCountPipeline;
    size_t textureBytes, bufferBytes, pipelines, samplers;
    BOOL rendering;
    __unsafe_unretained id<MTLCommandBuffer> frameCommand;
    __unsafe_unretained id<MTLTexture> drawableTexture;
    NSUInteger framePasses;
    NSUInteger frameComputeThreads;
    BOOL frameFailed, presented;
    uint64_t frameGeneration, nextCommandGeneration;
    void *recordingOwnedCommand;
    size_t commandQueues, commandBuffers, synchronizationObjects;
    CFTypeRef pendingCommands[MaxPendingCommands];
} Context;

typedef struct {
    NSUInteger start, count, maximumInstances;
} IndirectDraw;

#pragma GCC visibility push(hidden)
int releaseHandle(lua_State *L);
BufferStorage *newBufferStorage(lua_State *L, int contextIndex, size_t count);
void retainBuffer(BufferStorage *storage, id<MTLBuffer> buffer);
int makeIndirectDraw(lua_State *L);
int updateIndirectDraw(lua_State *L);
typedef enum { IndirectDrawCount, IndirectGroupCount, IndirectGroupCount2D } IndirectCountKind;
NSString *encodeIndirectCount(Context *context, id<MTLCommandBuffer> command, IndirectCountKind kind,
                              id<MTLBuffer> counts, uint32_t countIndex, MTLSize maximum, id<MTLBuffer> arguments);
void *newHandleWithValues(lua_State *L, const char *type, size_t size, int values);
void *newHandle(lua_State *L, const char *type, size_t size);
id<MTLCommandQueue> queueFor(Context *context);
BufferStorage *bufferStorage(lua_State *L, int argument);
void checkFramePass(lua_State *L, Context *context);
void pinStorageInTable(lua_State *L, int table, int version, BufferStorage *storage);
void pinFrameResources(lua_State *L, Context *context);
void checkResourceOwner(lua_State *L, int handle, Context *context);
void checkPipelineBudget(lua_State *L, Context *context);
void registerMetalCommands(lua_State *L);
void drainMetalCommands(lua_State *L, Context *context);
void releaseMetalCommands(Context *context);
id<MTLFence> commandFence(lua_State *L, Context *context, int argument, BOOL update);
NSUInteger dimension(lua_State *L, int index);
const char *texelLengthError(MTLPixelFormat format);
size_t bytesPerPixel(MTLPixelFormat format);
BOOL supportedTextureType(MTLTextureType type);
BOOL texturesAlias(id<MTLTexture> first, id<MTLTexture> second);
int makeTextureDescriptor(lua_State *L);
int makeTextureView(lua_State *L);
int generateMipmaps(lua_State *L);
int readPixels(lua_State *L);
int writeRegion(lua_State *L);
int supportsRaytracing(lua_State *L);
extern NSString *const accelerationBudgetExceeded;
typedef NSString *(^AccelerationUpdate)(MetalHandle *liveWork);
int runAccelerationUpdate(lua_State *L, Context *context, int resultCount, AccelerationUpdate encode);
NSString *encodeAccelerationStructure(Context *context, MetalHandle *target,
                                      MTLAccelerationStructureDescriptor *descriptor,
                                      id<MTLBuffer> staging, MetalHandle *liveWork);
int refitTriangles(lua_State *L);
size_t accelerationAllocationCost(NSUInteger length);
int makeInstanceAccelerationStructure(lua_State *L);
int refitInstances(lua_State *L);
int makeBoundingBoxAccelerationStructure(lua_State *L);
int makeTriangleAccelerationStructure(lua_State *L);
int makeComputePipeline(lua_State *L);
int compute(lua_State *L);
int compute2D(lua_State *L);
int compute3D(lua_State *L);
int computeIndirect(lua_State *L);
int computeIndirect2D(lua_State *L);
id<MTLHeap> checkMetalHeap(lua_State *L, int index, Context *context);
#pragma GCC visibility pop
