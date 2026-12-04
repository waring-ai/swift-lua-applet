#import "LuaMetalInternal.h"

NSString *const accelerationBudgetExceeded = @"Metal buffer limit reached";

size_t accelerationAllocationCost(NSUInteger length) {
    if (length > ResourceBudget) return ResourceBudget + 1;
    return (length + 4095) & ~(size_t)4095;
}

// Staging is temporary GPU input. A mesh's retained compute buffer is already charged.
NSString *encodeAccelerationStructure(Context *context, MetalHandle *target,
                                      MTLAccelerationStructureDescriptor *descriptor,
                                      id<MTLBuffer> staging, MetalHandle *liveWork) {
    id<MTLCommandQueue> queue = queueFor(context);
    id<MTLDevice> device = queue.device;
    BOOL build = target->object == NULL;
    size_t available = ResourceBudget - context->bufferBytes;
    size_t stagingCost = accelerationAllocationCost(MAX(staging.length, staging.allocatedSize));
    MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:descriptor];
    size_t scratchLength = build ? sizes.buildScratchBufferSize : sizes.refitScratchBufferSize;
    size_t scratchCost = accelerationAllocationCost(scratchLength);
    size_t structureCost = build ? accelerationAllocationCost(sizes.accelerationStructureSize) : 0;
    if (stagingCost + structureCost + scratchCost > available) return accelerationBudgetExceeded;

    id<MTLAccelerationStructure> structure = (__bridge id)target->object;
    if (build) {
        structure = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
        if (!structure) return @"Unable to allocate Metal acceleration structure";
        structureCost = accelerationAllocationCost(MAX(sizes.accelerationStructureSize, structure.allocatedSize));
        if (stagingCost + structureCost + scratchCost > available) return accelerationBudgetExceeded;
    }
    id<MTLBuffer> scratch = scratchLength ? [device newBufferWithLength:scratchLength options:MTLResourceStorageModePrivate] : nil;
    if (scratchLength && !scratch) return @"Unable to allocate Metal acceleration structure scratch buffer";
    size_t workCost = stagingCost + accelerationAllocationCost(MAX(scratchLength, scratch.allocatedSize));
    if (workCost + structureCost > available) return accelerationBudgetExceeded;

    id<MTLCommandBuffer> command = liveWork ? context->frameCommand : [queue commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> encoder = [command accelerationStructureCommandEncoder];
    if (!encoder) return @"Unable to allocate Metal acceleration structure encoder";
    if (build)
        [encoder buildAccelerationStructure:structure descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
    else
        [encoder refitAccelerationStructure:structure descriptor:descriptor destination:nil scratchBuffer:scratch scratchBufferOffset:0];
    [encoder endEncoding];
    if (liveWork) {
        NSMutableArray *resources = [NSMutableArray arrayWithCapacity:2];
        if (staging) [resources addObject:staging];
        if (scratch) [resources addObject:scratch];
        *liveWork = (MetalHandle){CFBridgingRetain(resources), workCost, &context->bufferBytes};
        context->bufferBytes += workCost;
    } else {
        [command commit];
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted)
            return command.error.localizedDescription ?: @"Metal acceleration structure update failed";
    }
    if (build) {
        *target = (MetalHandle){CFBridgingRetain(structure), structureCost, &context->bufferBytes};
        context->bufferBytes += structureCost;
    }
    return nil;
}

// Live updates pin the mesh or scene at argument one, including its transitive inputs.
int runAccelerationUpdate(lua_State *L, Context *context, int resultCount, AccelerationUpdate encode) {
    MetalHandle *work = NULL;
    if (context->frameCommand) {
        lua_createtable(L, 2, 0);
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        work = newHandle(L, ACCELERATION_WORK, sizeof(*work));
        lua_rawseti(L, -2, 2);
        checkFramePass(L, context);
        context->frameFailed = YES;
        pinFrameResources(L, context);
        context->framePasses++;
    }
    char failure[2048] = {0};
    for (int attempt = 0; attempt < 2; attempt++) {
        @autoreleasepool {
            NSString *error = encode(work);
            if (!error) {
                if (work) context->frameFailed = NO;
                return resultCount;
            }
            if (error != accelerationBudgetExceeded || attempt == 1) {
                strlcpy(failure, error.UTF8String, sizeof(failure));
                break;
            }
        }
        lua_gc(L, LUA_GCCOLLECT);
    }
    return luaL_error(L, "%s", failure);
}
