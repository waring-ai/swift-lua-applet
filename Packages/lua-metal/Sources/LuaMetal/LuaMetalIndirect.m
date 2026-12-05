#import "LuaMetalInternal.h"
#include <stddef.h>

int makeIndirectDraw(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_Integer start = luaL_checkinteger(L, 1), count = luaL_checkinteger(L, 2);
    lua_Integer maximum = luaL_checkinteger(L, 3);
    luaL_argcheck(L, start >= 0 && start <= 65535, 1, "invalid vertex start");
    luaL_argcheck(L, count > 0 && count <= 65535, 2, "invalid vertex count");
    luaL_argcheck(L, maximum > 0 && maximum <= PassVertexLimit / count, 3, "invalid maximum instance count");

    IndirectDraw *draw = lua_newuserdatauv(L, sizeof(*draw), 1);
    *draw = (IndirectDraw){start, count, maximum};
    luaL_setmetatable(L, INDIRECT_DRAW);
    MTLDrawPrimitivesIndirectArguments initial = {.vertexCount = (uint32_t)count, .vertexStart = (uint32_t)start};
    BufferStorage *storage = newBufferStorage(L, lua_upvalueindex(1), sizeof(initial));
    @autoreleasepool {
        retainBuffer(storage, [queueFor(context).device newBufferWithBytes:&initial length:sizeof(initial)
                                                                  options:MTLResourceStorageModeShared]);
    }
    if (!storage->handle.object) return luaL_error(L, "Unable to allocate Metal indirect arguments");
    lua_setiuservalue(L, -2, 1);
    return 1;
}

// Only this native kernel writes the bounded count into Metal argument storage.
static id<MTLComputePipelineState> countPipeline(Context *context, NSError **error) {
    if (!context->indirectCountPipeline) {
        NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
            "kernel void boundCount(device const uint* counts [[buffer(0)]], device uint* args [[buffer(1)]],"
            "constant uint4& limits [[buffer(2)]]) {"
            "uint count = min(counts[limits.x], limits.y);"
            "if (limits.w) { args[0] = count; args[1] = limits.w == 2 ? min(counts[limits.x+1], limits.z) : 1; args[2] = 1; }"
            "else { args[1] = count; } }";
        _Static_assert(offsetof(MTLDrawPrimitivesIndirectArguments, instanceCount) == sizeof(uint32_t), "instanceCount offset");
        id<MTLDevice> device = queueFor(context).device;
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:error];
        if (!library) return nil;
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:
            [library newFunctionWithName:@"boundCount"] error:error];
        if (pipeline) context->indirectCountPipeline = CFRetain((__bridge CFTypeRef)pipeline);
    }
    return (__bridge id<MTLComputePipelineState>)context->indirectCountPipeline;
}

NSString *encodeIndirectCount(Context *context, id<MTLCommandBuffer> command, IndirectCountKind kind,
                              id<MTLBuffer> counts, uint32_t countIndex, MTLSize maximum, id<MTLBuffer> arguments) {
    _Static_assert(offsetof(MTLDispatchThreadgroupsIndirectArguments, threadgroupsPerGrid) == 0 &&
                   sizeof(MTLDispatchThreadgroupsIndirectArguments) == 3 * sizeof(uint32_t),
                   "indirect dispatch argument layout");
    NSError *error = nil;
    id<MTLComputePipelineState> state = countPipeline(context, &error);
    if (!state) return error.localizedDescription ?: @"Unable to compile indirect count kernel";
    // The following draw or dispatch consumes the tracked argument buffer after this encoder ends.
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    if (!encoder) return @"Unable to encode indirect count";
    uint32_t limits[] = {countIndex, (uint32_t)maximum.width, (uint32_t)maximum.height, (uint32_t)kind};
    [encoder setComputePipelineState:state];
    [encoder setBuffer:counts offset:0 atIndex:0];
    [encoder setBuffer:arguments offset:0 atIndex:1];
    [encoder setBytes:limits length:sizeof(limits) atIndex:2];
    [encoder dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [encoder endEncoding];
    return nil;
}

int updateIndirectDraw(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    IndirectDraw *draw = luaL_checkudata(L, 1, INDIRECT_DRAW);
    lua_Integer offset = luaL_optinteger(L, 3, 0);
    lua_getiuservalue(L, 1, 1);
    BufferStorage *arguments = luaL_checkudata(L, -1, BUFFER_STORAGE);
    checkResourceOwner(L, -1, context);
    BufferStorage *input = bufferStorage(L, 2);
    checkResourceOwner(L, -1, context);
    luaL_argcheck(L, input->gpuWritable, 2, "expected a compute count buffer");
    __unsafe_unretained id<MTLBuffer> counts = (__bridge id<MTLBuffer>)input->handle.object;
    luaL_argcheck(L, offset >= 0 && offset % 4 == 0 && (NSUInteger)offset / 4 < counts.length / 4,
                  3, "invalid count offset or alignment");
    if (context->rendering) return luaL_error(L, "updateIndirectDraw requires a separate Metal pass");
    BOOL live = context->frameCommand != nil;
    if (live) {
        lua_createtable(L, 2, 0);
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        lua_pushvalue(L, 2);
        lua_rawseti(L, -2, 2);
        checkFramePass(L, context);
        context->framePasses++;
        context->frameFailed = YES;
        pinFrameResources(L, context);
    }

    char failure[1024] = {0};
    @autoreleasepool {
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queueFor(context) commandBuffer];
        NSString *error = encodeIndirectCount(context, command, IndirectDrawCount, counts, (uint32_t)(offset / 4),
            MTLSizeMake(draw->maximumInstances, 1, 1), (__bridge id<MTLBuffer>)arguments->handle.object);
        if (error) strlcpy(failure, error.UTF8String, sizeof(failure));
        else if (live) context->frameFailed = NO;
        else {
            [command commit];
            [command waitUntilCompleted];
            if (command.status != MTLCommandBufferStatusCompleted)
                strlcpy(failure, command.error.localizedDescription.UTF8String ?: "Metal indirect count failed", sizeof(failure));
        }
    }
    return failure[0] ? luaL_error(L, "%s", failure) : 0;
}
