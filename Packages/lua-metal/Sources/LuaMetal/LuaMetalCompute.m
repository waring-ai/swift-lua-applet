#import "LuaMetalInternal.h"

enum { MaxDispatchThreads = 262144 };

typedef enum { SlotUnused, SlotReadBuffer, SlotWriteBuffer, SlotTriangleStructure, SlotInstanceStructure } KernelSlotType;

typedef struct {
    KernelSlotType type;
    NSUInteger recordSize;
} KernelBinding;

typedef enum { TextureUnused, TextureRead, TextureWrite } TextureAccess;

typedef struct {
    MetalHandle handle;
    KernelBinding slots[SlotCount];
    TextureAccess textures[SlotCount];
} ComputePipeline;

static BOOL readKernelBindings(MTLComputePipelineReflection *reflection, ComputePipeline *pipeline) {
    for (id<MTLBinding> binding in reflection.bindings) {
        if (!binding.used) continue;
        if (binding.index >= SlotCount) return NO;
        if (binding.type == MTLBindingTypeTexture) {
            id<MTLTextureBinding> texture = (id<MTLTextureBinding>)binding;
            if (texture.textureType != MTLTextureType2D || texture.isDepthTexture || texture.arrayLength != 1 ||
                (texture.textureDataType != MTLDataTypeFloat && texture.textureDataType != MTLDataTypeHalf)) return NO;
            if (binding.access == MTLBindingAccessReadOnly) pipeline->textures[binding.index] = TextureRead;
            else if (binding.access == MTLBindingAccessWriteOnly) pipeline->textures[binding.index] = TextureWrite;
            else return NO;
            continue;
        }
        if (binding.type == MTLBindingTypePrimitiveAccelerationStructure) {
            pipeline->slots[binding.index].type = SlotTriangleStructure;
            continue;
        }
        if (binding.type == MTLBindingTypeInstanceAccelerationStructure) {
            pipeline->slots[binding.index].type = SlotInstanceStructure;
            continue;
        }
        if (binding.type != MTLBindingTypeBuffer) return NO;
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        MTLPointerType *pointer = buffer.bufferPointerType;
        if (!pointer || pointer.elementIsArgumentBuffer || !buffer.bufferDataSize ||
            buffer.bufferDataSize > (4 << 20)) return NO;
        pipeline->slots[binding.index] = (KernelBinding){
            binding.access == MTLBindingAccessReadOnly ? SlotReadBuffer : SlotWriteBuffer, buffer.bufferDataSize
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
            strlcpy(failure, "Compute kernels accept plain data buffers, acceleration structures and separate read or write color textures at slots 0 through 7", sizeof(failure));
        else {
            pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
            context->pipelines++;
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

typedef struct {
    BufferStorage *storage;
    int stackIndex;
    CFTypeRef accelerationStructure;
    CFTypeRef instancedMeshes;
    CFTypeRef texture;
    int textureIndex;
    const char *bytes;
    size_t length;
} DispatchInput;

static void checkSlots(lua_State *L, int table, ComputePipeline *pipeline, BOOL textures) {
    lua_pushnil(L);
    while (lua_next(L, table)) {
        lua_Integer slot = lua_tointeger(L, -2);
        if (!lua_isinteger(L, -2) || slot < 0 || slot >= SlotCount ||
            !(textures ? pipeline->textures[slot] : pipeline->slots[slot].type))
            luaL_error(L, "unexpected Metal compute binding");
        lua_pop(L, 1);
    }
}

// Anchor each packed string or exact buffer version on the stack until encoding ends.
static void readInputs(lua_State *L, Context *context, ComputePipeline *pipeline,
                       int table, NSUInteger count, DispatchInput inputs[SlotCount]) {
    checkSlots(L, table, pipeline, NO);
    for (int slot = 0; slot < SlotCount; slot++) {
        KernelBinding binding = pipeline->slots[slot];
        if (binding.type == SlotUnused) continue;
        lua_rawgeti(L, table, slot);
        if (binding.type == SlotTriangleStructure || binding.type == SlotInstanceStructure) {
            BOOL instanced = binding.type == SlotInstanceStructure;
            MetalHandle *handle = luaL_checkudata(L, -1, instanced ? INSTANCE_STRUCTURE : TRIANGLE_STRUCTURE);
            if (instanced) inputs[slot].instancedMeshes = ((InstanceScene *)handle)->meshes;
            checkResourceOwner(L, -1, context);
            inputs[slot].accelerationStructure = handle->object;
            inputs[slot].stackIndex = lua_gettop(L);
            continue;
        }
        if (lua_type(L, -1) == LUA_TSTRING) {
            inputs[slot].bytes = lua_tolstring(L, -1, &inputs[slot].length);
            if (binding.type == SlotWriteBuffer || inputs[slot].length < binding.recordSize || inputs[slot].length > MaxBytes)
                luaL_error(L, "invalid constant data for Metal compute slot %d", slot);
        } else {
            if (!luaL_testudata(L, -1, BUFFER)) luaL_error(L, "missing Metal compute buffer at slot %d", slot);
            BufferStorage *storage = bufferStorage(L, -1);
            checkResourceOwner(L, -1, context);
            if (binding.type == SlotWriteBuffer && !storage->gpuWritable)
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

static void readTextures(lua_State *L, Context *context, ComputePipeline *pipeline,
                         int table, MTLSize grid, DispatchInput inputs[SlotCount]) {
    if (table) checkSlots(L, table, pipeline, YES);
    for (int slot = 0; slot < SlotCount; slot++) {
        TextureAccess access = pipeline->textures[slot];
        if (!access) continue;
        if (!table) luaL_error(L, "missing Metal compute texture at slot %d", slot);
        lua_rawgeti(L, table, slot);
        MetalHandle *handle = luaL_checkudata(L, -1, TEXTURE);
        checkResourceOwner(L, -1, context);
        __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
        if (access == TextureWrite) {
            if (!(texture.usage & MTLTextureUsageShaderWrite))
                luaL_error(L, "writable texture slot %d requires a compute texture", slot);
            if (grid.width > texture.width || grid.height > texture.height)
                luaL_error(L, "dispatch exceeds output texture at slot %d", slot);
        }
        for (int earlier = 0; earlier < slot; earlier++) {
            if (inputs[earlier].texture == handle->object &&
                (access == TextureWrite || pipeline->textures[earlier] == TextureWrite))
                luaL_error(L, "compute output textures must be distinct from all other bindings");
        }
        inputs[slot].texture = handle->object;
        inputs[slot].textureIndex = lua_gettop(L);
    }
}

static int dispatch(lua_State *L, BOOL twoDimensional) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    ComputePipeline *pipeline = luaL_checkudata(L, 1, COMPUTE_PIPELINE);
    lua_Integer width = luaL_checkinteger(L, 2);
    luaL_argcheck(L, width > 0 && width <= MaxDispatchThreads, 2, "expected 1 through 262144 threads");
    lua_Integer height = twoDimensional ? luaL_checkinteger(L, 3) : 1;
    luaL_argcheck(L, height > 0 && height <= MaxDispatchThreads / width, 3, "grid exceeds dispatch thread limit");
    MTLSize grid = MTLSizeMake(width, height, 1);
    int buffers = twoDimensional ? 4 : 3;
    int textures = lua_isnoneornil(L, buffers + 1) ? 0 : buffers + 1;
    luaL_checktype(L, buffers, LUA_TTABLE);
    if (textures) luaL_checktype(L, textures, LUA_TTABLE);
    checkResourceOwner(L, 1, context);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    BOOL live = context->frameCommand != nil;
    if (live) checkFramePass(L, context);

    DispatchInput inputs[SlotCount] = {0};
    luaL_checkstack(L, 2 * SlotCount + 8, "compute bindings");
    readInputs(L, context, pipeline, buffers, grid.width * grid.height, inputs);
    readTextures(L, context, pipeline, textures, grid, inputs);
    if (live) {
        lua_createtable(L, SlotCount + 1, SlotCount);
        int resources = lua_gettop(L);
        lua_pushvalue(L, 1);
        lua_rawseti(L, resources, 1);
        checkFramePass(L, context);
        context->frameFailed = YES;
        context->framePasses++;
        pinFrameResources(L, context);
        for (int slot = 0; slot < SlotCount; slot++) {
            DispatchInput input = inputs[slot];
            if (input.texture) {
                lua_pushvalue(L, input.textureIndex);
                lua_rawseti(L, resources, slot + 2);
            }
            if (input.accelerationStructure) {
                lua_pushvalue(L, input.stackIndex);
                lua_rawseti(L, resources, SlotCount + slot + 2);
            }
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
                if (input.texture) [encoder setTexture:(__bridge id<MTLTexture>)input.texture atIndex:slot];
                if (input.accelerationStructure) {
                    for (id<MTLAccelerationStructure> mesh in (__bridge NSArray *)input.instancedMeshes)
                        [encoder useResource:mesh usage:MTLResourceUsageRead];
                    [encoder setAccelerationStructure:(__bridge id<MTLAccelerationStructure>)input.accelerationStructure atBufferIndex:slot];
                } else if (input.storage)
                    [encoder setBuffer:(__bridge id<MTLBuffer>)input.storage->handle.object offset:0 atIndex:slot];
                else if (input.bytes)
                    [encoder setBytes:input.bytes length:input.length atIndex:slot];
            }
            NSUInteger groupWidth = MIN(grid.width, MIN(state.threadExecutionWidth, state.maxTotalThreadsPerThreadgroup));
            NSUInteger groupHeight = MIN(grid.height, MIN(8, state.maxTotalThreadsPerThreadgroup / groupWidth));
            [encoder dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(groupWidth, groupHeight, 1)];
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

int compute(lua_State *L) { return dispatch(L, NO); }
int compute2D(lua_State *L) { return dispatch(L, YES); }
