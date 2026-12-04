#import "LuaMetalInternal.h"
#import <math.h>
#import <simd/simd.h>

enum { MaxInstances = 4096, TransformBytes = 12 * sizeof(float) };
static NSString *const budgetExceeded = @"Metal buffer limit reached";

static const char *checkTransforms(lua_State *L, NSUInteger count) {
    luaL_checktype(L, 2, LUA_TSTRING);
    size_t length;
    const char *bytes = lua_tolstring(L, 2, &length);
    luaL_argcheck(L, length == count * TransformBytes, 2, "expected one packed float4x3 transform per instance");
    for (NSUInteger i = 0; i < count; i++) {
        float m[12];
        memcpy(m, bytes + i * TransformBytes, sizeof(m));
        for (NSUInteger j = 0; j < 12; j++)
            luaL_argcheck(L, isfinite(m[j]), 2, "expected finite instance transforms");
        simd_float3x3 basis = { .columns = {
            {m[0], m[1], m[2]}, {m[3], m[4], m[5]}, {m[6], m[7], m[8]}
        } };
        float determinant = simd_determinant(basis);
        luaL_argcheck(L, isfinite(determinant) && determinant != 0, 2, "expected invertible instance transforms");
    }
    return bytes;
}

// Snapshot the Lua handles so changing the input table cannot release a mesh or its quota.
static void captureMeshes(lua_State *L, Context *context, InstanceScene *scene) {
    int sceneIndex = lua_gettop(L);
    lua_createtable(L, (int)scene->count, 0);
    int handles = lua_gettop(L);
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        lua_Integer index = lua_tointeger(L, -2);
        luaL_argcheck(L, lua_isinteger(L, -2) && index >= 1 && (NSUInteger)index <= scene->count,
                      1, "expected a dense array of triangle meshes");
        lua_pop(L, 1);
    }
    for (NSUInteger i = 0; i < scene->count; i++) {
        lua_rawgeti(L, 1, i + 1);
        luaL_checkudata(L, -1, TRIANGLE_STRUCTURE);
        checkResourceOwner(L, -1, context);
        lua_rawseti(L, handles, i + 1);
    }
    @autoreleasepool {
        NSMutableOrderedSet *meshes = [NSMutableOrderedSet orderedSet];
        for (NSUInteger i = 0; i < scene->count; i++) {
            lua_rawgeti(L, handles, i + 1);
            MetalHandle *mesh = lua_touserdata(L, -1);
            id object = (__bridge id)mesh->object;
            [meshes addObject:object];
            scene->meshIndices[i] = (uint32_t)[meshes indexOfObject:object];
            lua_pop(L, 1);
        }
        scene->meshes = CFBridgingRetain(meshes.array);
    }
    lua_setiuservalue(L, sceneIndex, 2);
}

static NSString *encodeInstances(Context *context, InstanceScene *scene, const char *transforms,
                                 BOOL build, MetalHandle *liveWork) {
    id<MTLCommandQueue> queue = queueFor(context);
    id<MTLDevice> device = queue.device;
    if (!device.supportsRaytracing) return @"Metal ray tracing is unavailable";
    size_t available = ResourceBudget - context->bufferBytes;
    size_t length = scene->count * sizeof(MTLAccelerationStructureInstanceDescriptor);
    if (accelerationAllocationCost(length) > available) return budgetExceeded;
    id<MTLBuffer> records = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
    if (!records) return @"Unable to allocate Metal instance descriptors";
    size_t recordsCost = accelerationAllocationCost(MAX(records.allocatedSize, length));
    if (recordsCost > available) return budgetExceeded;
    MTLAccelerationStructureInstanceDescriptor *instances = records.contents;
    for (NSUInteger i = 0; i < scene->count; i++) {
        instances[i] = (MTLAccelerationStructureInstanceDescriptor){
            .options = MTLAccelerationStructureInstanceOptionOpaque, .mask = 0xff,
            .accelerationStructureIndex = scene->meshIndices[i]
        };
        memcpy(&instances[i].transformationMatrix, transforms + i * TransformBytes, TransformBytes);
    }
    MTLInstanceAccelerationStructureDescriptor *descriptor = [MTLInstanceAccelerationStructureDescriptor descriptor];
    descriptor.usage = MTLAccelerationStructureUsageRefit;
    descriptor.instanceCount = scene->count;
    descriptor.instanceDescriptorBuffer = records;
    descriptor.instancedAccelerationStructures = (__bridge NSArray *)scene->meshes;
    MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:descriptor];
    size_t scratchLength = build ? sizes.buildScratchBufferSize : sizes.refitScratchBufferSize;
    size_t structureCost = build ? accelerationAllocationCost(sizes.accelerationStructureSize) : 0;
    if (recordsCost + structureCost + accelerationAllocationCost(scratchLength) > available) return budgetExceeded;
    id<MTLAccelerationStructure> structure = (__bridge id)scene->handle.object;
    if (build) {
        structure = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
        if (!structure) return @"Unable to allocate Metal instance acceleration structure";
        structureCost = accelerationAllocationCost(MAX(sizes.accelerationStructureSize, structure.allocatedSize));
        if (recordsCost + structureCost + accelerationAllocationCost(scratchLength) > available) return budgetExceeded;
    }
    id<MTLBuffer> scratch = scratchLength ? [device newBufferWithLength:scratchLength options:MTLResourceStorageModePrivate] : nil;
    if (scratchLength && !scratch) return @"Unable to allocate Metal instance scratch buffer";
    size_t workCost = recordsCost + accelerationAllocationCost(MAX(scratchLength, scratch.allocatedSize));
    if (workCost + structureCost > available) return budgetExceeded;

    id<MTLCommandBuffer> command = liveWork ? context->frameCommand : [queue commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> encoder = [command accelerationStructureCommandEncoder];
    if (!encoder) return @"Unable to allocate Metal instance encoder";
    if (build)
        [encoder buildAccelerationStructure:structure descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    else
        [encoder refitAccelerationStructure:structure descriptor:descriptor destination:nil scratchBuffer:scratch scratchBufferOffset:0];
    [encoder endEncoding];
    if (liveWork) {
        NSArray *resources = scratch ? @[records, scratch] : @[records];
        *liveWork = (MetalHandle){CFBridgingRetain(resources), workCost, &context->bufferBytes};
        context->bufferBytes += workCost;
    } else {
        [command commit];
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted)
            return command.error.localizedDescription ?: @"Metal instance acceleration structure update failed";
    }
    if (build) {
        scene->handle = (MetalHandle){CFBridgingRetain(structure), structureCost, &context->bufferBytes};
        context->bufferBytes += structureCost;
    }
    return nil;
}

static int updateInstances(lua_State *L, BOOL build) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    BOOL live = context->frameCommand != nil;
    if (context->rendering || (live && build))
        return luaL_error(L, "build instance scenes outside frames and refit between passes");
    if (live) checkFramePass(L, context);

    InstanceScene *scene;
    if (build) {
        luaL_checktype(L, 1, LUA_TTABLE);
        size_t count = lua_rawlen(L, 1);
        luaL_argcheck(L, count && count <= MaxInstances, 1, "expected 1 through 4096 triangle mesh instances");
        scene = newHandleWithValues(L, INSTANCE_STRUCTURE, sizeof(*scene) + count * sizeof(uint32_t), 2);
        scene->count = count;
        captureMeshes(L, context, scene);
    } else {
        scene = luaL_checkudata(L, 1, INSTANCE_STRUCTURE);
        checkResourceOwner(L, 1, context);
    }
    const char *transforms = checkTransforms(L, scene->count);
    MetalHandle *work = NULL;
    if (live) {
        lua_createtable(L, 2, 0);
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        work = newHandle(L, INSTANCE_WORK, sizeof(*work));
        lua_rawseti(L, -2, 2);
        checkFramePass(L, context);
        context->frameFailed = YES;
        pinFrameResources(L, context);
        context->framePasses++;
    }
    char failure[2048] = {0};
    for (int attempt = 0; attempt < 2; attempt++) {
        @autoreleasepool {
            NSString *error = encodeInstances(context, scene, transforms, build, work);
            if (!error) {
                if (live) context->frameFailed = NO;
                return build ? 1 : 0;
            }
            if (error != budgetExceeded || attempt == 1) {
                strlcpy(failure, error.UTF8String, sizeof(failure));
                break;
            }
        }
        lua_gc(L, LUA_GCCOLLECT);
    }
    return luaL_error(L, "%s", failure);
}

int makeInstanceAccelerationStructure(lua_State *L) { return updateInstances(L, YES); }
int refitInstances(lua_State *L) { return updateInstances(L, NO); }
