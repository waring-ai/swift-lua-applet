#import "LuaMetalInternal.h"

enum { MaxDispatchThreads = 262144 };

typedef struct {
    NSUInteger recordSize;
    BOOL writable;
} KernelBinding;

typedef struct {
    MetalHandle handle;
    KernelBinding slots[SlotCount];
} ComputePipeline;

static BOOL readKernelBindings(MTLComputePipelineReflection *reflection, ComputePipeline *pipeline) {
    for (id<MTLBinding> binding in reflection.bindings) {
        if (!binding.used) continue;
        if (binding.type != MTLBindingTypeBuffer || binding.index >= SlotCount) return NO;
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        MTLPointerType *pointer = buffer.bufferPointerType;
        if (!pointer || pointer.elementIsArgumentBuffer || !buffer.bufferDataSize ||
            buffer.bufferDataSize > (4 << 20)) return NO;
        pipeline->slots[binding.index] = (KernelBinding){
            buffer.bufferDataSize, binding.access != MTLBindingAccessReadOnly
        };
    }
    return YES;
}

int makeComputePipeline(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t length;
    const char *bytes = luaL_checklstring(L, 1, &length);
    const char *name = luaL_checkstring(L, 2);
    luaL_argcheck(L, length && length <= 65536, 1, "expected 1 to 65536 bytes of Metal source");
    checkPipelineBudget(L, context);
    ComputePipeline *pipeline = newHandle(L, COMPUTE_PIPELINE, sizeof(*pipeline));
    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        NSString *source = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        NSString *entry = [NSString stringWithUTF8String:name];
        NSError *error = nil;
        id<MTLLibrary> library = source ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        id<MTLFunction> function = entry ? [library newFunctionWithName:entry] : nil;
        MTLComputePipelineReflection *reflection = nil;
        id<MTLComputePipelineState> state = nil;
        if (function && function.functionType == MTLFunctionTypeKernel) {
            state = [device newComputePipelineStateWithFunction:function
                                                        options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo
                                                     reflection:&reflection error:&error];
        }
        if (!state) strlcpy(failure, error.localizedDescription.UTF8String ?: "Invalid Metal compute kernel", sizeof(failure));
        else if (!reflection || !readKernelBindings(reflection, pipeline))
            strlcpy(failure, "Compute kernels accept plain data buffers at slots 0 through 7", sizeof(failure));
        else {
            pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
            context->pipelines++;
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

static void checkOwner(lua_State *L, int handle, Context *context) {
    lua_getiuservalue(L, handle, 1);
    BOOL same = lua_touserdata(L, -1) == context;
    lua_pop(L, 1);
    if (!same) luaL_error(L, "compute resources must belong to this Metal context");
}

typedef struct {
    BufferStorage *storage;
    int stackIndex;
    const char *bytes;
    size_t length;
} DispatchInput;

// Anchor each packed string or exact buffer version on the stack until encoding ends.
static void readInputs(lua_State *L, Context *context, ComputePipeline *pipeline,
                       NSUInteger count, DispatchInput inputs[SlotCount]) {
    luaL_checkstack(L, SlotCount + 8, "compute bindings");
    lua_pushnil(L);
    while (lua_next(L, 3)) {
        lua_Integer slot = lua_tointeger(L, -2);
        if (!lua_isinteger(L, -2) || slot < 0 || slot >= SlotCount || !pipeline->slots[slot].recordSize)
            luaL_error(L, "unexpected Metal compute binding");
        lua_pop(L, 1);
    }
    for (int slot = 0; slot < SlotCount; slot++) {
        KernelBinding binding = pipeline->slots[slot];
        if (!binding.recordSize) continue;
        lua_rawgeti(L, 3, slot);
        if (lua_type(L, -1) == LUA_TSTRING) {
            inputs[slot].bytes = lua_tolstring(L, -1, &inputs[slot].length);
            if (binding.writable || inputs[slot].length < binding.recordSize || inputs[slot].length > MaxBytes)
                luaL_error(L, "invalid constant data for Metal compute slot %d", slot);
        } else {
            if (!luaL_testudata(L, -1, BUFFER)) luaL_error(L, "missing Metal compute buffer at slot %d", slot);
            BufferStorage *storage = bufferStorage(L, -1);
            checkOwner(L, -1, context);
            if (binding.writable && !storage->gpuWritable)
                luaL_error(L, "writable Metal compute slot %d requires a compute buffer", slot);
            __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
            if (count > buffer.length / binding.recordSize)
                luaL_error(L, "Metal compute buffer at slot %d needs one record per thread", slot);
            lua_remove(L, -2);
            inputs[slot].stackIndex = lua_gettop(L);
            inputs[slot].storage = storage;
        }
    }
}

int compute(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    ComputePipeline *pipeline = luaL_checkudata(L, 1, COMPUTE_PIPELINE);
    lua_Integer count = luaL_checkinteger(L, 2);
    luaL_argcheck(L, count > 0 && count <= MaxDispatchThreads, 2, "expected 1 through 262144 threads");
    luaL_checktype(L, 3, LUA_TTABLE);
    checkOwner(L, 1, context);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    BOOL live = context->frameCommand != nil;
    if (live) checkFramePass(L, context);

    DispatchInput inputs[SlotCount] = {0};
    readInputs(L, context, pipeline, count, inputs);
    if (live) {
        lua_createtable(L, 1, SlotCount);
        int resources = lua_gettop(L);
        lua_pushvalue(L, 1);
        lua_rawseti(L, resources, 1);
        checkFramePass(L, context);
        context->frameFailed = YES;
        context->framePasses++;
        pinFrameResources(L, context);
        for (int slot = 0; slot < SlotCount; slot++) {
            DispatchInput input = inputs[slot];
            if (input.storage) pinStorageInTable(L, resources, input.stackIndex, input.storage);
        }
    }

    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queueFor(context) commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
        if (!encoder) strlcpy(failure, "Unable to allocate Metal compute encoder", sizeof(failure));
        else {
            id<MTLComputePipelineState> state = (__bridge id<MTLComputePipelineState>)pipeline->handle.object;
            [encoder setComputePipelineState:state];
            for (int slot = 0; slot < SlotCount; slot++) {
                DispatchInput input = inputs[slot];
                if (input.storage)
                    [encoder setBuffer:(__bridge id<MTLBuffer>)input.storage->handle.object offset:0 atIndex:slot];
                else if (input.bytes)
                    [encoder setBytes:input.bytes length:input.length atIndex:slot];
            }
            NSUInteger group = MIN((NSUInteger)count, MIN(state.threadExecutionWidth, state.maxTotalThreadsPerThreadgroup));
            [encoder dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(group, 1, 1)];
            [encoder endEncoding];
            if (live) context->frameFailed = NO;
            else {
                [command commit];
                [command waitUntilCompleted];
                if (command.status != MTLCommandBufferStatusCompleted)
                    strlcpy(failure, command.error.localizedDescription.UTF8String ?: "Metal compute failed", sizeof(failure));
            }
        }
    }
    return failure[0] ? luaL_error(L, "%s", failure) : 0;
}
