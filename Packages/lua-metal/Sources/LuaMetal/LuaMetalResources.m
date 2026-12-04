#import "LuaMetalResources.h"

id<MTLHeap> checkMetalHeap(lua_State *L, int index, Context *context) {
    MetalHandle *handle = luaL_checkudata(L, index, METAL_HEAP);
    checkResourceOwner(L, index, context);
    return (__bridge id<MTLHeap>)handle->object;
}

int makeMetalHeap(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_Integer bytes = luaL_checkinteger(L, 1);
    luaL_argcheck(L, bytes > 0 && bytes <= ResourceBudget, 1, "heap size must be 1 byte through 32 MiB");
    NSUInteger size = (bytes + 4095) & ~(NSUInteger)4095;
    MetalHandle *handle = newHandle(L, METAL_HEAP, sizeof(*handle));
    if (size > ResourceBudget - context->bufferBytes) lua_gc(L, LUA_GCCOLLECT);
    if (size > ResourceBudget - context->bufferBytes) return luaL_error(L, "Metal heap exceeds buffer budget");
    @autoreleasepool {
        MTLHeapDescriptor *desc = [MTLHeapDescriptor new];
        desc.storageMode = MTLStorageModePrivate;
        desc.hazardTrackingMode = MTLHazardTrackingModeTracked;
        desc.size = size;
        id<MTLHeap> heap = [queueFor(context).device newHeapWithDescriptor:desc];
        if (heap && heap.size <= ResourceBudget - context->bufferBytes) {
            *handle = (MetalHandle){CFBridgingRetain(heap), heap.size, &context->bufferBytes};
            context->bufferBytes += heap.size;
        }
    }
    return handle->object ? 1 : luaL_error(L, "Unable to allocate Metal heap within budget");
}

int makeHeapBuffer(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    __unsafe_unretained id<MTLHeap> heap = checkMetalHeap(L, 1, context);
    lua_Integer length = luaL_checkinteger(L, 2);
    luaL_argcheck(L, length > 0 && length <= (4 << 20), 2, "expected 1 byte through 4 MiB");
    lua_newuserdatauv(L, 0, 1);
    luaL_setmetatable(L, BUFFER);
    BufferStorage *storage = newHandleWithValues(L, BUFFER_STORAGE, sizeof(*storage), 2);
    lua_pushvalue(L, 1);
    lua_setiuservalue(L, -2, 2);
    storage->gpuWritable = YES;
    storage->handle.usage = &context->bufferBytes; // The whole heap was charged at creation.
    @autoreleasepool {
        MTLResourceOptions options = MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked;
        MTLSizeAndAlign required = [heap.device heapBufferSizeAndAlignWithLength:length options:options];
        if (required.size <= [heap maxAvailableSizeWithAlignment:required.align])
            retainBuffer(storage, [heap newBufferWithLength:length options:options]);
    }
    if (!storage->handle.object) return luaL_error(L, "Metal heap has insufficient space for buffer");
    lua_setiuservalue(L, -2, 1);
    return 1;
}

// Use the shader's own encoder so padding and resource IDs match the compiled argument layout.
CFTypeRef newArgumentLayout(id<MTLFunction> function, id<MTLBufferBinding> binding) {
    MTLStructType *type = binding.bufferStructType ?: binding.bufferPointerType.elementStructType;
    if (!type.members.count || type.members.count > SlotCount || binding.access != MTLBindingAccessReadOnly) return NULL;
    for (MTLStructMember *member in type.members) {
        if (member.argumentIndex >= SlotCount) return NULL;
        switch (member.dataType) {
            case MTLDataTypePointer:
                if (!member.pointerType.dataSize || member.pointerType.elementIsArgumentBuffer ||
                    member.pointerType.access != MTLBindingAccessReadOnly) return NULL;
                break;
            case MTLDataTypeTexture:
                if (member.textureReferenceType.access != MTLBindingAccessReadOnly ||
                    (member.textureReferenceType.textureDataType != MTLDataTypeFloat &&
                     member.textureReferenceType.textureDataType != MTLDataTypeHalf)) return NULL;
                break;
            case MTLDataTypeSampler: break;
            default: return NULL;
        }
    }
    id<MTLArgumentEncoder> encoder = [function newArgumentEncoderWithBufferIndex:binding.index];
    return encoder && encoder.encodedLength && encoder.encodedLength <= MaxBytes ? CFBridgingRetain(@[encoder, type]) : NULL;
}

int releaseArgumentBuffer(lua_State *L) {
    ArgumentBuffer *args = lua_touserdata(L, 1);
    for (NSUInteger i = 0; i < SlotCount; i++) {
        if (args->versions[i]) args->versions[i]->pinnedPasses--;
        args->versions[i] = NULL;
    }
    return releaseHandle(L);
}

int makeArgumentBuffer(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_Integer slot = luaL_checkinteger(L, 2);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_checktype(L, 3, LUA_TTABLE);
    checkResourceOwner(L, 1, context);
    BOOL computePipeline = luaL_testudata(L, 1, COMPUTE_PIPELINE) != NULL;
    const char *stage = luaL_optstring(L, 4, computePipeline ? "compute" : "fragment");
    CFTypeRef layout;
    if (computePipeline) {
        luaL_argcheck(L, !strcmp(stage, "compute"), 4, "expected compute stage");
        layout = computeArgumentLayout(L, slot);
    } else {
        layout = renderArgumentLayout(L, slot, stage);
    }
    if (!layout) return luaL_error(L, "slot does not declare a supported argument buffer");
    __unsafe_unretained NSArray *schema = (__bridge NSArray *)layout;
    __unsafe_unretained id<MTLArgumentEncoder> encoder = schema[0];
    __unsafe_unretained MTLStructType *type = schema[1];
    ArgumentBuffer *args = newHandleWithValues(L, ARGUMENT_BUFFER, sizeof(*args), 2);
    args->layout = layout;
    args->maxThreads = NSUIntegerMax;
    int result = lua_gettop(L);
    lua_newtable(L);
    lua_pushvalue(L, 1);
    lua_rawseti(L, -2, SlotCount + 1);
    lua_setiuservalue(L, result, 2);
    lua_getiuservalue(L, result, 2);
    int pins = lua_gettop(L);
    BOOL expected[SlotCount] = {0};
    for (NSUInteger j = 0; j < type.members.count; j++) {
        __unsafe_unretained MTLStructMember *member = type.members[j];
        NSUInteger i = member.argumentIndex;
        expected[i] = YES;
        lua_rawgeti(L, 3, i);
        if (member.dataType == MTLDataTypePointer) {
            BufferStorage *storage = bufferStorage(L, -1);
            checkResourceOwner(L, -1, context);
            __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
            if (buffer.length < member.pointerType.dataSize) return luaL_error(L, "argument buffer member is too short");
            args->maxThreads = MIN(args->maxThreads, buffer.length / member.pointerType.dataSize);
            lua_remove(L, -2);
            args->resources[i] = storage->handle.object;
            lua_rawseti(L, pins, i); // Keep the storage alive before publishing its raw pointer.
            storage->pinnedPasses++;
            args->versions[i] = storage;
        } else {
            BOOL sampler = member.dataType == MTLDataTypeSampler;
            BOOL depth = !sampler && member.textureReferenceType.isDepthTexture;
            MetalHandle *handle = luaL_checkudata(L, -1, sampler ? SAMPLER : (depth ? DEPTH : TEXTURE));
            checkResourceOwner(L, -1, context);
            if (!sampler) {
                __unsafe_unretained id<MTLTexture> tex = (__bridge id<MTLTexture>)handle->object;
                if (tex.textureType != member.textureReferenceType.textureType || !(tex.usage & MTLTextureUsageShaderRead))
                    return luaL_error(L, "incompatible argument buffer texture");
            }
            args->resources[i] = handle->object;
            lua_rawseti(L, pins, i);
        }
    }
    lua_pushnil(L);
    while (lua_next(L, 3)) {
        lua_Integer i = lua_tointeger(L, -2);
        if (!lua_isinteger(L, -2) || i < 0 || i >= SlotCount || !expected[i])
            return luaL_error(L, "unexpected argument buffer member");
        lua_pop(L, 1);
    }
    if (context->bufferBytes > ResourceBudget - 4096) lua_gc(L, LUA_GCCOLLECT);
    if (context->bufferBytes > ResourceBudget - 4096) return luaL_error(L, "Metal argument buffer exceeds buffer budget");
    @autoreleasepool {
        id<MTLBuffer> buffer = [queueFor(context).device newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared];
        if (buffer) {
            args->handle = (MetalHandle){CFBridgingRetain(buffer), 4096, &context->bufferBytes};
            context->bufferBytes += 4096;
            [encoder setArgumentBuffer:buffer offset:0];
            for (MTLStructMember *member in type.members) {
                NSUInteger i = member.argumentIndex;
                id resource = (__bridge id)args->resources[i];
                if (member.dataType == MTLDataTypePointer) [encoder setBuffer:resource offset:0 atIndex:i];
                else if (member.dataType == MTLDataTypeTexture) [encoder setTexture:resource atIndex:i];
                else [encoder setSamplerState:resource atIndex:i];
            }
            [encoder setArgumentBuffer:nil offset:0];
        }
    }
    lua_settop(L, result);
    return args->handle.object ? 1 : luaL_error(L, "Unable to allocate Metal argument buffer");
}
