#import "LuaMetalResources.h"

static BOOL available(id<MTLDevice> device) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) return [device supportsFamily:MTLGPUFamilyMetal4];
#endif
    return NO;
}

int supportsMetal4(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_pushboolean(L, available(queueFor(context).device));
    return 1;
}

int makeMetal4Queue(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    MetalHandle *handle = newHandle(L, METAL4_QUEUE, sizeof(*handle));
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        if (context->commandQueues >= 4) lua_gc(L, LUA_GCCOLLECT);
        if (context->commandQueues >= 4) return luaL_error(L, "Metal command queue limit reached");
        @autoreleasepool {
            id<MTLDevice> device = queueFor(context).device;
            id<MTL4CommandQueue> queue = available(device) ? [device newMTL4CommandQueue] : nil;
            if (queue) {
                *handle = (MetalHandle){CFBridgingRetain(queue), 1, &context->commandQueues};
                context->commandQueues++;
            }
        }
    }
#endif
    return handle->object ? 1 : luaL_error(L, "Metal 4 command submission unavailable");
}

#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
API_AVAILABLE(macos(26.0))
static void addResident(id<MTLResidencySet> set, id<MTLResource> resource) {
    if (!resource) return;
    if ([resource conformsToProtocol:@protocol(MTLTexture)]) {
        id<MTLTexture> tex = (id<MTLTexture>)resource;
        while (tex.parentTexture) tex = tex.parentTexture;
        resource = tex;
    }
    [set addAllocation:resource.heap ?: (id<MTLAllocation>)resource];
}

API_AVAILABLE(macos(26.0))
static NSString *encodeMetal4Pass(id<MTL4CommandBuffer> command, id<MTLResidencySet> resident,
                                  const Metal4Dispatch *pass, NSMutableArray *keep, BOOL hasPredecessor) {
    id<MTLDevice> device = command.device;
    MTL4ArgumentTableDescriptor *desc = [MTL4ArgumentTableDescriptor new];
    desc.maxBufferBindCount = SlotCount;
    desc.maxTextureBindCount = SlotCount;
    desc.initializeBindings = YES;
    NSError *error = nil;
    id<MTL4ArgumentTable> table = [device newArgumentTableWithDescriptor:desc error:&error];
    if (!table) return error.localizedDescription ?: @"Unable to allocate Metal 4 argument table";
    [keep addObject:table];
    for (int i = 0; i < SlotCount; i++) {
        DispatchInput input = pass->inputs[i];
        id<MTLBuffer> buffer = nil;
        if (input.storage) buffer = (__bridge id<MTLBuffer>)input.storage->handle.object;
        else if (input.arguments) {
            buffer = (__bridge id<MTLBuffer>)input.arguments->handle.object;
            for (int j = 0; j < SlotCount; j++) {
                id resource = (__bridge id)input.arguments->resources[j];
                if ([resource conformsToProtocol:@protocol(MTLResource)]) addResident(resident, resource);
            }
        } else if (input.bytes) {
            buffer = [device newBufferWithBytes:input.bytes length:input.length options:MTLResourceStorageModeShared];
            if (!buffer) return @"Unable to allocate Metal 4 inline constant storage";
            [keep addObject:buffer];
        }
        if (buffer) {
            [table setAddress:buffer.gpuAddress atIndex:i];
            addResident(resident, buffer);
        }
        if (input.texture) {
            id<MTLTexture> tex = (__bridge id<MTLTexture>)input.texture;
            [table setTexture:tex.gpuResourceID atIndex:i];
            addResident(resident, tex);
        }
        if (input.accelerationStructure) {
            id<MTLAccelerationStructure> scene = (__bridge id<MTLAccelerationStructure>)input.accelerationStructure;
            [table setResource:scene.gpuResourceID atBufferIndex:i];
            addResident(resident, scene);
            for (id<MTLAccelerationStructure> mesh in (__bridge NSArray *)input.instancedMeshes)
                addResident(resident, mesh);
        }
        if (pass->intersectionTables[i]) {
            id<MTLIntersectionFunctionTable> hits = (__bridge id<MTLIntersectionFunctionTable>)pass->intersectionTables[i];
            [table setResource:hits.gpuResourceID atBufferIndex:i];
            addResident(resident, hits);
        }
    }
    id<MTL4ComputeCommandEncoder> encoder = [command computeCommandEncoder];
    if (!encoder) return @"Unable to create Metal 4 compute encoder";
    if (hasPredecessor)
        [encoder barrierAfterQueueStages:MTLStageDispatch beforeStages:MTLStageDispatch
                       visibilityOptions:MTL4VisibilityOptionDevice];
    [encoder setComputePipelineState:(__bridge id<MTLComputePipelineState>)pass->pipeline];
    [encoder setArgumentTable:table];
    for (int i = 0; i < SlotCount; i++)
        if (pass->lengths[i]) [encoder setThreadgroupMemoryLength:pass->lengths[i] atIndex:i];
    [encoder dispatchThreads:pass->grid threadsPerThreadgroup:pass->group];
    [encoder endEncoding];
    return nil;
}
#endif

NSString *runMetal4(Context *context, MetalHandle *handle, const Metal4Dispatch *passes, NSUInteger count) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) {
        id<MTL4CommandQueue> queue = (__bridge id<MTL4CommandQueue>)handle->object;
        id<MTLDevice> device = queue.device;
        NSError *error = nil;
        id<MTL4CommandAllocator> allocator = [device newCommandAllocator];
        id<MTL4CommandBuffer> command = [device newCommandBuffer];
        id<MTLResidencySet> resident = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
        if (!allocator || !command || !resident) return error.localizedDescription ?: @"Metal 4 allocation failed";

        // The command buffer uses unretained references. Lua pins the callers' resources;
        // keep transient native objects and inline constants alive through commit feedback.
        __attribute__((objc_precise_lifetime)) NSMutableArray *keep =
            [NSMutableArray arrayWithObjects:allocator, command, resident, nil];
        [command beginCommandBufferWithAllocator:allocator];
        NSString *failure = nil;
        for (NSUInteger i = 0; i < count && !failure; i++)
            failure = encodeMetal4Pass(command, resident, &passes[i], keep, i > 0);
        [resident commit];
        [command useResidencySet:resident];
        [command endCommandBuffer];
        if (failure) return failure;

        // Earlier live frames use the host's queue. Finish those writes before crossing queues.
        id<MTLCommandBuffer> barrier = [queueFor(context) commandBuffer];
        if (!barrier) return @"Unable to synchronize host queue before Metal 4 submission";
        [barrier commit];
        [barrier waitUntilCompleted];
        if (barrier.status != MTLCommandBufferStatusCompleted)
            return barrier.error.localizedDescription ?: @"Host queue synchronization failed";
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSError *executionError = nil;
        MTL4CommitOptions *options = [MTL4CommitOptions new];
        [options addFeedbackHandler:^(id<MTL4CommitFeedback> feedback) {
            executionError = feedback.error;
            dispatch_semaphore_signal(done);
        }];
        [queue commit:&command count:1 options:options];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        return executionError.localizedDescription;
    }
#endif
    return @"Metal 4 command submission unavailable";
}
