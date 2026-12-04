#import "LuaMetalInternal.h"
#import <math.h>

int supportsRaytracing(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_pushboolean(L, queueFor(context).device.supportsRaytracing);
    return 1;
}

// Mirror the context's 4 KiB buffer accounting, including Metal allocation padding.
size_t accelerationAllocationCost(NSUInteger length) {
    if (length > ResourceBudget) return ResourceBudget + 1;
    return (length + 4095) & ~(size_t)4095;
}

static NSString *const budgetExceeded = @"Metal buffer limit reached";

static NSString *buildScene(Context *context, MetalHandle *handle, const void *bytes, size_t length) {
    id<MTLCommandQueue> queue = queueFor(context);
    id<MTLDevice> device = queue.device;
    if (!device.supportsRaytracing) return @"Metal ray tracing is unavailable";
    size_t available = ResourceBudget - context->bufferBytes;
    if (accelerationAllocationCost(length) > available) return budgetExceeded;
    id<MTLBuffer> vertices = [device newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
    if (!vertices) return @"Unable to allocate Metal triangle vertices";
    size_t vertexCost = accelerationAllocationCost(MAX(length, vertices.allocatedSize));

    MTLAccelerationStructureTriangleGeometryDescriptor *geometry = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    geometry.vertexBuffer = vertices;
    geometry.vertexFormat = MTLAttributeFormatFloat3;
    geometry.vertexStride = 3 * sizeof(float);
    geometry.triangleCount = length / (3 * geometry.vertexStride);
    geometry.opaque = YES;
    MTLPrimitiveAccelerationStructureDescriptor *descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
    descriptor.geometryDescriptors = @[geometry];
    MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:descriptor];
    size_t structureCost = accelerationAllocationCost(sizes.accelerationStructureSize);
    size_t scratchCost = accelerationAllocationCost(sizes.buildScratchBufferSize);
    if (vertexCost + structureCost + scratchCost > available) return budgetExceeded;

    id<MTLAccelerationStructure> scene = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    if (!scene) return @"Unable to allocate Metal triangle acceleration structure";
    structureCost = accelerationAllocationCost(MAX(sizes.accelerationStructureSize, scene.allocatedSize));
    if (vertexCost + structureCost + scratchCost > available) return budgetExceeded;

    id<MTLBuffer> scratch = sizes.buildScratchBufferSize ?
        [device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate] : nil;
    if (sizes.buildScratchBufferSize && !scratch) return @"Unable to allocate Metal build scratch buffer";
    scratchCost = accelerationAllocationCost(MAX(sizes.buildScratchBufferSize, scratch.allocatedSize));
    if (vertexCost + structureCost + scratchCost > available) return budgetExceeded;

    id<MTLCommandBuffer> command = [queue commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> encoder = [command accelerationStructureCommandEncoder];
    if (!encoder) return @"Unable to allocate Metal acceleration structure encoder";
    [encoder buildAccelerationStructure:scene descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    [encoder endEncoding];
    [command commit];
    [command waitUntilCompleted];
    if (command.status != MTLCommandBufferStatusCompleted)
        return command.error.localizedDescription ?: @"Metal triangle acceleration structure build failed";
    *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)scene), structureCost, &context->bufferBytes };
    context->bufferBytes += structureCost;
    return nil;
}

int makeTriangleAccelerationStructure(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    if (context->frameCommand || context->rendering)
        return luaL_error(L, "build Metal triangle acceleration structures outside a frame or pass");
    luaL_checktype(L, 1, LUA_TSTRING);
    size_t length;
    const char *bytes = lua_tolstring(L, 1, &length);
    luaL_argcheck(L, length && length <= (4 << 20) && length % (9 * sizeof(float)) == 0,
                  1, "expected complete packed float3 triangles up to 4 MiB");
    for (size_t i = 0; i < length; i += sizeof(float)) {
        float coordinate;
        memcpy(&coordinate, bytes + i, sizeof(float));
        luaL_argcheck(L, isfinite(coordinate), 1, "expected finite triangle coordinates");
    }
    MetalHandle *handle = newHandle(L, TRIANGLE_STRUCTURE, sizeof(*handle));
    char failure[2048] = {0};
    for (int attempt = 0; attempt < 2; attempt++) {
        @autoreleasepool {
            NSString *error = buildScene(context, handle, bytes, length);
            if (!error) return 1;
            if (error != budgetExceeded || attempt == 1) {
                strlcpy(failure, error.UTF8String, sizeof(failure));
                break;
            }
        }
        lua_gc(L, LUA_GCCOLLECT);
    }
    return luaL_error(L, "%s", failure);
}
