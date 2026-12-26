#import "LuaMetalResources.h"

enum { MaxDispatchThreads = 262144, ComputeThreadBudget = FramePassLimit * MaxDispatchThreads };
enum { IndirectDispatch = 0, IndirectDispatch2D = -1 };

typedef enum { SlotUnused, SlotReadBuffer, SlotWriteBuffer, SlotArgumentBuffer, SlotPrimitiveStructure, SlotInstanceStructure, SlotIntersectionTable } KernelSlotType;

typedef struct {
    KernelSlotType type;
    NSUInteger recordSize;
} KernelBinding;

typedef enum { TextureUnused, TextureRead, TextureWrite } TextureAccess;

typedef struct {
    MetalHandle handle;
    MetalHandle *intersectionTable; // Anchored by the second Lua uservalue.
    CFTypeRef argumentLayouts[SlotCount];
    KernelBinding slots[SlotCount];
    NSUInteger threadgroupMemory[SlotCount];
    TextureAccess textures[SlotCount];
    MTLTextureType textureTypes[SlotCount];
} ComputePipeline;

CFTypeRef computeArgumentLayout(lua_State *L, NSUInteger slot) {
    ComputePipeline *pipeline = luaL_checkudata(L, 1, COMPUTE_PIPELINE);
    return pipeline->argumentLayouts[slot];
}

int releaseComputePipeline(lua_State *L) {
    ComputePipeline *pipeline = lua_touserdata(L, 1);
    for (NSUInteger i = 0; i < SlotCount; i++) {
        if (pipeline->argumentLayouts[i]) CFRelease(pipeline->argumentLayouts[i]);
        pipeline->argumentLayouts[i] = NULL;
    }
    return releaseHandle(L);
}

static BOOL readKernelBindings(MTLComputePipelineReflection *reflection, ComputePipeline *pipeline, id<MTLFunction> function) {
    for (id<MTLBinding> binding in reflection.bindings) {
        if (!binding.used) continue;
        if (binding.index >= SlotCount) return NO;
        if (binding.type == MTLBindingTypeTexture) {
            id<MTLTextureBinding> texture = (id<MTLTextureBinding>)binding;
            if (!supportedTextureType(texture.textureType) || texture.isDepthTexture || texture.arrayLength != 1 ||
                (texture.textureDataType != MTLDataTypeFloat && texture.textureDataType != MTLDataTypeHalf)) return NO;
            if (binding.access == MTLBindingAccessReadOnly) pipeline->textures[binding.index] = TextureRead;
            else if (binding.access == MTLBindingAccessWriteOnly && texture.textureType != MTLTextureTypeCube)
                pipeline->textures[binding.index] = TextureWrite;
            else return NO;
            pipeline->textureTypes[binding.index] = texture.textureType;
            continue;
        }
        if (binding.type == MTLBindingTypeThreadgroupMemory) {
            id<MTLThreadgroupBinding> memory = (id<MTLThreadgroupBinding>)binding;
            pipeline->threadgroupMemory[binding.index] = MAX(1, memory.threadgroupMemoryDataSize);
            continue;
        }
        if (binding.type == MTLBindingTypeIntersectionFunctionTable) {
            if (!pipeline->intersectionTable) return NO;
            pipeline->slots[binding.index].type = SlotIntersectionTable;
            continue;
        }
        if (binding.type == MTLBindingTypePrimitiveAccelerationStructure) {
            pipeline->slots[binding.index].type = SlotPrimitiveStructure;
            continue;
        }
        if (binding.type == MTLBindingTypeInstanceAccelerationStructure) {
            pipeline->slots[binding.index].type = SlotInstanceStructure;
            continue;
        }
        if (binding.type != MTLBindingTypeBuffer) return NO;
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        MTLPointerType *pointer = buffer.bufferPointerType;
        if (pointer.elementIsArgumentBuffer) {
            pipeline->argumentLayouts[binding.index] = newArgumentLayout(function, buffer);
            if (!pipeline->argumentLayouts[binding.index]) return NO;
            pipeline->slots[binding.index].type = SlotArgumentBuffer;
            continue;
        }
        if (!pointer || !buffer.bufferDataSize ||
            buffer.bufferDataSize > (4 << 20)) return NO;
        pipeline->slots[binding.index] = (KernelBinding){
            binding.access == MTLBindingAccessReadOnly ? SlotReadBuffer : SlotWriteBuffer, buffer.bufferDataSize
        };
    }
    return YES;
}

static NSString *attachIntersectionTable(id<MTLComputePipelineState> state, id<MTLFunction> intersection,
                                         ComputePipeline *pipeline, Context *context) {
    BOOL used = NO;
    for (NSUInteger slot = 0; slot < SlotCount; slot++)
        if (pipeline->slots[slot].type == SlotIntersectionTable) used = YES;
    if (!used) return @"Compute kernel needs an active intersection_function_table binding";
    MTLIntersectionFunctionTableDescriptor *descriptor = [MTLIntersectionFunctionTableDescriptor intersectionFunctionTableDescriptor];
    descriptor.functionCount = ProceduralFunctionIndex + 1;
    id<MTLFunctionHandle> function = [state functionHandleWithFunction:intersection];
    id<MTLIntersectionFunctionTable> table = [state newIntersectionFunctionTableWithDescriptor:descriptor];
    if (!function || !table) return @"Unable to create Metal intersection function table";
    size_t cost = accelerationAllocationCost(MAX(table.allocatedSize, 1));
    if (cost > ResourceBudget - context->bufferBytes) return accelerationBudgetExceeded;
    [table setFunction:function atIndex:ProceduralFunctionIndex];
    *pipeline->intersectionTable = (MetalHandle){CFBridgingRetain(table), cost, &context->bufferBytes};
    context->bufferBytes += cost;
    return nil;
}

int makeComputePipeline(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t length;
    const char *bytes = luaL_checklstring(L, 1, &length);
    const char *name = luaL_checkstring(L, 2);
    luaL_argcheck(L, length && length <= 65536, 1, "expected 1 to 65536 bytes of Metal source");
    const char *intersectionName = luaL_optstring(L, 3, NULL);
    checkPipelineBudget(L, context);
    ComputePipeline *pipeline = newHandleWithValues(L, COMPUTE_PIPELINE, sizeof(*pipeline), intersectionName ? 2 : 1);
    if (intersectionName) {
        pipeline->intersectionTable = newHandle(L, INTERSECTION_TABLE, sizeof(MetalHandle));
        lua_setiuservalue(L, -2, 2);
    }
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
        id<MTLFunction> intersection = nil;
        NSString *failureReason = nil;
        if (intersectionName) {
            NSString *symbol = [NSString stringWithUTF8String:intersectionName];
            intersection = symbol ? [library newFunctionWithName:symbol] : nil;
            if (!device.supportsRaytracing) failureReason = @"Metal ray tracing is unavailable";
            else if (library && intersection.functionType != MTLFunctionTypeIntersection)
                failureReason = @"Expected a Metal intersection function";
        }
        if (!failureReason && function && function.functionType == MTLFunctionTypeKernel) {
            MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
            descriptor.computeFunction = function;
            if (intersection) {
                MTLLinkedFunctions *linked = [MTLLinkedFunctions new];
                linked.functions = @[intersection];
                descriptor.linkedFunctions = linked;
            }
            state = [device newComputePipelineStateWithDescriptor:descriptor
                                                          options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo
                                                       reflection:&reflection error:&error];
        }
        if (!state) failureReason = failureReason ?: error.localizedDescription ?: @"Invalid Metal compute kernel";
        else if (!reflection || !readKernelBindings(reflection, pipeline, function))
            failureReason = @"Unsupported Metal compute binding or missing linked intersection function at slots 0 through 7";
        else if (intersection) {
            failureReason = attachIntersectionTable(state, intersection, pipeline, context);
            if (failureReason == accelerationBudgetExceeded) {
                lua_gc(L, LUA_GCCOLLECT);
                failureReason = attachIntersectionTable(state, intersection, pipeline, context);
            }
        }
        if (failureReason) strlcpy(failure, failureReason.UTF8String, sizeof(failure));
        else {
            pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
            context->pipelines++;
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

static void checkSlots(lua_State *L, int table, ComputePipeline *pipeline, BOOL textures) {
    lua_pushnil(L);
    while (lua_next(L, table)) {
        lua_Integer slot = lua_tointeger(L, -2);
        if (!lua_isinteger(L, -2) || slot < 0 || slot >= SlotCount ||
            !(textures ? pipeline->textures[slot] : pipeline->slots[slot].type) ||
            (!textures && pipeline->slots[slot].type == SlotIntersectionTable))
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
        if (binding.type == SlotUnused || binding.type == SlotIntersectionTable) continue;
        lua_rawgeti(L, table, slot);
        if (binding.type == SlotArgumentBuffer) {
            ArgumentBuffer *args = luaL_checkudata(L, -1, ARGUMENT_BUFFER);
            checkResourceOwner(L, -1, context);
            if (args->layout != pipeline->argumentLayouts[slot] || count > args->maxThreads)
                luaL_error(L, "incompatible Metal argument buffer or insufficient buffer records");
            inputs[slot].arguments = args;
            inputs[slot].stackIndex = lua_gettop(L);
            continue;
        }
        if (binding.type == SlotPrimitiveStructure || binding.type == SlotInstanceStructure) {
            BOOL instanced = binding.type == SlotInstanceStructure;
            MetalHandle *handle;
            BOOL requiresTable;
            if (instanced) {
                InstanceScene *scene = luaL_checkudata(L, -1, INSTANCE_STRUCTURE);
                handle = &scene->handle;
                inputs[slot].instancedMeshes = scene->meshes;
                requiresTable = scene->containsBoxes;
            } else {
                handle = luaL_testudata(L, -1, BOX_STRUCTURE);
                requiresTable = handle != NULL;
                if (!handle) handle = luaL_checkudata(L, -1, TRIANGLE_STRUCTURE);
            }
            if (requiresTable && !pipeline->intersectionTable)
                luaL_error(L, "procedural geometry requires a linked intersection function");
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
        if (texture.textureType != pipeline->textureTypes[slot])
            luaL_error(L, "Metal compute texture type mismatch at slot %d", slot);
        if (access == TextureRead && !(texture.usage & MTLTextureUsageShaderRead))
            luaL_error(L, "Metal compute texture slot %d requires shader read usage", slot);
        if (access == TextureWrite) {
            if (!(texture.usage & MTLTextureUsageShaderWrite))
                luaL_error(L, "writable texture slot %d requires a compute texture", slot);
            NSUInteger layers = texture.textureType == MTLTextureType2DArray ? texture.arrayLength : texture.depth;
            if (grid.width > texture.width || grid.height > texture.height || grid.depth > layers)
                luaL_error(L, "dispatch exceeds output texture at slot %d", slot);
        }
        for (int earlier = 0; earlier < slot; earlier++) {
            if ((access == TextureWrite || pipeline->textures[earlier] == TextureWrite) &&
                texturesAlias(texture, (__bridge id<MTLTexture>)inputs[earlier].texture))
                luaL_error(L, "compute output textures must be distinct from all other bindings");
        }
        inputs[slot].texture = handle->object;
        inputs[slot].textureIndex = lua_gettop(L);
    }
}

static MTLSize threadgroupSize(lua_State *L, int options, MTLSize grid,
                               __unsafe_unretained id<MTLComputePipelineState> state) {
    MTLSize limit = state.device.maxThreadsPerThreadgroup;
    NSUInteger total = state.maxTotalThreadsPerThreadgroup;
    NSUInteger width = MIN(grid.width, MIN(limit.width, MIN(total, state.threadExecutionWidth)));
    NSUInteger height = MIN(grid.height, MIN(limit.height, MIN(8, total / width)));
    MTLSize group = MTLSizeMake(width, height, 1);
    MTLSize required = MTLSizeMake(0, 0, 0);
#if !TARGET_OS_SIMULATOR  // The simulator's Metal lacks the property.
    if (@available(macOS 26.0, iOS 26.0, *)) required = state.requiredThreadsPerThreadgroup;
#endif
    if (required.width) group = required;
    if (!options) return group;
    lua_pushliteral(L, "threadsPerThreadgroup");
    lua_rawget(L, options);
    if (!lua_isnil(L, -1)) {
        luaL_checktype(L, -1, LUA_TTABLE);
        if (lua_rawlen(L, -1) != 3) luaL_error(L, "expected three threadgroup dimensions");
        lua_rawgeti(L, -1, 1);
        lua_rawgeti(L, -2, 2);
        lua_rawgeti(L, -3, 3);
        lua_Integer x = luaL_checkinteger(L, -3), y = luaL_checkinteger(L, -2), z = luaL_checkinteger(L, -1);
        if (x < 1 || y < 1 || z < 1 || (NSUInteger)x > limit.width || (NSUInteger)y > limit.height ||
            (NSUInteger)z > limit.depth || (NSUInteger)x > total || (NSUInteger)y > total / x ||
            (NSUInteger)z > total / x / y)
            luaL_error(L, "threadgroup dimensions exceed Metal pipeline limits");
        if (required.width && (x != required.width || y != required.height || z != required.depth))
            luaL_error(L, "threadgroup dimensions must match the kernel requirement");
        group = MTLSizeMake(x, y, z);
        lua_pop(L, 3);
    }
    lua_pop(L, 1);
    return group;
}

static void readThreadgroupMemory(lua_State *L, int options, ComputePipeline *pipeline,
                                  NSUInteger budget, NSUInteger lengths[SlotCount]) {
    if (options) {
        lua_pushliteral(L, "threadgroupMemory");
        lua_rawget(L, options);
    } else {
        lua_pushnil(L);
    }
    if (!lua_isnil(L, -1)) {
        luaL_checktype(L, -1, LUA_TTABLE);
        lua_pushnil(L);
        while (lua_next(L, -2)) {
            lua_Integer slot = lua_tointeger(L, -2);
            if (!lua_isinteger(L, -2) || slot < 0 || slot >= SlotCount || !pipeline->threadgroupMemory[slot])
                luaL_error(L, "unexpected Metal threadgroup memory binding");
            lua_Integer length = luaL_checkinteger(L, -1);
            if (length < 1 || length % 16 || (NSUInteger)length < pipeline->threadgroupMemory[slot] ||
                (NSUInteger)length > budget)
                luaL_error(L, "threadgroup memory length must cover the reflected data, align to 16 bytes, and fit in the pipeline budget");
            lengths[slot] = length;
            budget -= length;
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    for (int slot = 0; slot < SlotCount; slot++)
        if (pipeline->threadgroupMemory[slot] && !lengths[slot])
            luaL_error(L, "missing Metal threadgroup memory at slot %d", slot);
}

// Bound each factor before multiplication, including values supplied by untrusted Lua.
static MTLSize indirectDimensions(lua_State *L, int index, BOOL twoDimensional, NSUInteger limit) {
    if (!twoDimensional) {
        lua_Integer x = luaL_checkinteger(L, index);
        luaL_argcheck(L, x > 0 && (NSUInteger)x <= limit, index, "invalid indirect grid dimension");
        return MTLSizeMake(x, 1, 1);
    }
    luaL_checktype(L, index, LUA_TTABLE);
    luaL_argcheck(L, lua_rawlen(L, index) == 2, index, "expected two indirect grid dimensions");
    lua_rawgeti(L, index, 1);
    lua_rawgeti(L, index, 2);
    lua_Integer x = luaL_checkinteger(L, -2), y = luaL_checkinteger(L, -1);
    lua_pop(L, 2);
    luaL_argcheck(L, x > 0 && (NSUInteger)x <= limit && y > 0 && (NSUInteger)y <= limit / x,
                  index, "indirect grid exceeds dispatch thread limit");
    return MTLSizeMake(x, y, 1);
}

static void checkIndirectThreadgroup(lua_State *L, MTLSize group, __unsafe_unretained id<MTLComputePipelineState> state) {
    MTLSize limit = state.device.maxThreadsPerThreadgroup;
    if (group.width > limit.width || group.height > limit.height ||
        group.width * group.height > state.maxTotalThreadsPerThreadgroup)
        luaL_argerror(L, 4, "threadgroup dimensions exceed Metal pipeline limits");
#if !TARGET_OS_SIMULATOR
    if (@available(macOS 26.0, iOS 26.0, *)) {
        MTLSize required = state.requiredThreadsPerThreadgroup;
        if (required.width && (group.width != required.width || group.height != required.height || required.depth != 1))
            luaL_argerror(L, 4, "threadgroup dimensions must match the kernel requirement");
    }
#endif
}

static void checkComputeBudget(lua_State *L, Context *context, NSUInteger passes, NSUInteger threads) {
    checkFramePass(L, context);
    if (passes > FramePassLimit - context->framePasses) luaL_error(L, "Metal frame pass limit reached");
    if (threads > ComputeThreadBudget - context->frameComputeThreads)
        luaL_error(L, "Metal command compute thread budget exceeded");
}

static int dispatch(lua_State *L, int dimensions, Metal4Dispatch *metal4Pass) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    ComputePipeline *pipeline = luaL_checkudata(L, 1, COMPUTE_PIPELINE);
    BOOL indirect = dimensions == IndirectDispatch || dimensions == IndirectDispatch2D;
    BOOL indirect2D = dimensions == IndirectDispatch2D;
    NSUInteger limit = dimensions == 2 || indirect2D ? ComputeThreadBudget : MaxDispatchThreads;
    NSUInteger passCount = indirect ? 2 : 1;
    MTLSize maxGroups = {0}, group = {0}, grid;
    if (indirect) {
        maxGroups = indirectDimensions(L, 3, indirect2D, limit);
        group = indirectDimensions(L, 4, indirect2D, limit / (maxGroups.width * maxGroups.height));
        grid = MTLSizeMake(maxGroups.width * group.width, maxGroups.height * group.height, 1);
    } else {
        lua_Integer width = luaL_checkinteger(L, 2);
        luaL_argcheck(L, width > 0 && (NSUInteger)width <= limit, 2, "grid exceeds dispatch thread limit");
        lua_Integer height = dimensions >= 2 ? luaL_checkinteger(L, 3) : 1;
        luaL_argcheck(L, height > 0 && (NSUInteger)height <= limit / width, 3, "grid exceeds dispatch thread limit");
        lua_Integer depth = dimensions == 3 ? luaL_checkinteger(L, 4) : 1;
        luaL_argcheck(L, depth > 0 && (NSUInteger)depth <= limit / width / height, 4, "grid exceeds dispatch thread limit");
        grid = MTLSizeMake(width, height, depth);
    }
    NSUInteger threads = grid.width * grid.height * grid.depth;
    int buffers = indirect ? 5 : dimensions + 2;
    int textures = lua_isnoneornil(L, buffers + 1) ? 0 : buffers + 1;
    int options = indirect || lua_isnoneornil(L, buffers + 2) ? 0 : buffers + 2;
    luaL_checktype(L, buffers, LUA_TTABLE);
    if (textures) luaL_checktype(L, textures, LUA_TTABLE);
    if (options) luaL_checktype(L, options, LUA_TTABLE);
    checkResourceOwner(L, 1, context);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    BOOL live = context->frameCommand != nil;
    if (live && metal4Pass) return luaL_error(L, "Metal 4 submission requires a separate command scope");
    if (live) checkComputeBudget(L, context, passCount, threads);

    __unsafe_unretained id<MTLComputePipelineState> state = (__bridge id<MTLComputePipelineState>)pipeline->handle.object;
    if (indirect) checkIndirectThreadgroup(L, group, state);
    else group = threadgroupSize(L, options, grid, state);
    NSUInteger lengths[SlotCount] = {0};
    NSUInteger maxMemory = state.device.maxThreadgroupMemoryLength;
    NSUInteger staticMemory = state.staticThreadgroupMemoryLength;
    readThreadgroupMemory(L, options, pipeline, maxMemory - MIN(maxMemory, staticMemory), lengths);
    DispatchInput inputs[SlotCount] = {0};
    luaL_checkstack(L, 2 * SlotCount + 10, "compute bindings");
    BufferStorage *countStorage = NULL;
    int countVersion = 0;
    uint32_t countIndex = 0;
    if (indirect) {
        lua_Integer offset = luaL_optinteger(L, 7, 0);
        countStorage = bufferStorage(L, 2);
        countVersion = lua_gettop(L);
        checkResourceOwner(L, countVersion, context);
        luaL_argcheck(L, countStorage->gpuWritable, 2, "expected a compute count buffer");
        NSUInteger size = [(__bridge id<MTLBuffer>)countStorage->handle.object length];
        NSUInteger countBytes = (indirect2D ? 2 : 1) * sizeof(uint32_t);
        luaL_argcheck(L, offset >= 0 && offset % 4 == 0 && size >= countBytes && (NSUInteger)offset <= size - countBytes,
                      7, "invalid count offset or alignment");
        countIndex = (uint32_t)(offset / 4);
    }
    readInputs(L, context, pipeline, buffers, threads, inputs);
    readTextures(L, context, pipeline, textures, grid, inputs);
    int waitIndex = 0, updateIndex = 0;
    if (options) {
        lua_pushliteral(L, "waitForFence");
        lua_rawget(L, options);
        if (!lua_isnil(L, -1)) waitIndex = lua_gettop(L);
        lua_pushliteral(L, "updateFence");
        lua_rawget(L, options);
        if (!lua_isnil(L, -1)) updateIndex = lua_gettop(L);
        if ((waitIndex || updateIndex) && !live)
            return luaL_error(L, "compute fences require a command recording scope");
    }
    for (int i = 0; i < SlotCount; i++) {
        if (!inputs[i].arguments) continue;
        for (int j = 0; j < SlotCount; j++) {
            __unsafe_unretained id resource = (__bridge id)inputs[i].arguments->resources[j];
            if (![resource conformsToProtocol:@protocol(MTLTexture)]) continue;
            for (int k = 0; k < SlotCount; k++)
                if (pipeline->textures[k] == TextureWrite && texturesAlias(resource, (__bridge id)inputs[k].texture))
                    return luaL_error(L, "argument buffer texture aliases a compute output");
        }
    }
    if (metal4Pass) {
        metal4Pass->pipeline = pipeline->handle.object;
        metal4Pass->grid = grid;
        metal4Pass->group = group;
        memcpy(metal4Pass->inputs, inputs, sizeof(inputs));
        memcpy(metal4Pass->lengths, lengths, sizeof(lengths));
        for (int i = 0; i < SlotCount; i++)
            if (pipeline->slots[i].type == SlotIntersectionTable)
                metal4Pass->intersectionTables[i] = pipeline->intersectionTable->object;
        // Anchor inline strings, textures, the pipeline and exact storage versions until commit feedback.
        int top = lua_gettop(L);
        lua_createtable(L, top, 0);
        for (int i = 1; i <= top; i++) {
            lua_pushvalue(L, i);
            lua_rawseti(L, -2, i);
        }
        return 1;
    }
    BufferStorage *indirectStorage = NULL;
    int indirectVersion = 0;
    if (indirect) {
        indirectStorage = newBufferStorage(L, lua_upvalueindex(1), sizeof(MTLDispatchThreadgroupsIndirectArguments));
        indirectVersion = lua_gettop(L);
        @autoreleasepool {
            retainBuffer(indirectStorage, [state.device newBufferWithLength:sizeof(MTLDispatchThreadgroupsIndirectArguments)
                          options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked]);
        }
        if (!indirectStorage->handle.object) return luaL_error(L, "Unable to allocate Metal indirect dispatch arguments");
    }
    if (live) {
        lua_createtable(L, SlotCount + 1, SlotCount);
        int resources = lua_gettop(L);
        lua_pushvalue(L, 1);
        lua_rawseti(L, resources, 1);
        checkComputeBudget(L, context, passCount, threads);
        context->frameFailed = YES;
        context->framePasses += passCount;
        context->frameComputeThreads += threads;
        pinFrameResources(L, context);
        if (indirect) {
            pinStorageInTable(L, resources, countVersion, countStorage);
            pinStorageInTable(L, resources, indirectVersion, indirectStorage);
        }
        for (int slot = 0; slot < SlotCount; slot++) {
            DispatchInput input = inputs[slot];
            if (input.texture) {
                lua_pushvalue(L, input.textureIndex);
                lua_rawseti(L, resources, slot + 2);
            }
            if (input.accelerationStructure || input.arguments) {
                lua_pushvalue(L, input.stackIndex);
                lua_rawseti(L, resources, SlotCount + slot + 2);
            }
            if (input.storage) pinStorageInTable(L, resources, input.stackIndex, input.storage);
        }
    }

    __unsafe_unretained id<MTLFence> waitFence = waitIndex ? commandFence(L, context, waitIndex, NO) : nil;
    __unsafe_unretained id<MTLFence> updateFence = updateIndex ? commandFence(L, context, updateIndex, YES) : nil;
    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queueFor(context) commandBuffer];
        id<MTLBuffer> indirectArguments = indirect ? (__bridge id<MTLBuffer>)indirectStorage->handle.object : nil;
        NSString *preparationError = indirect ? encodeIndirectCount(context, command,
            indirect2D ? IndirectGroupCount2D : IndirectGroupCount,
            (__bridge id<MTLBuffer>)countStorage->handle.object, countIndex, maxGroups,
            indirectArguments) : nil;
        id<MTLComputeCommandEncoder> encoder = preparationError ? nil : [command computeCommandEncoder];
        if (!encoder) strlcpy(failure, preparationError.UTF8String ?: "Unable to allocate Metal compute encoder",
                              sizeof(failure));
        else {
            if (waitFence) [encoder waitForFence:waitFence];
            [encoder setComputePipelineState:state];
            for (int slot = 0; slot < SlotCount; slot++) {
                DispatchInput input = inputs[slot];
                if (lengths[slot]) [encoder setThreadgroupMemoryLength:lengths[slot] atIndex:slot];
                if (pipeline->slots[slot].type == SlotIntersectionTable)
                    [encoder setIntersectionFunctionTable:(__bridge id<MTLIntersectionFunctionTable>)pipeline->intersectionTable->object
                                            atBufferIndex:slot];
                if (input.texture) [encoder setTexture:(__bridge id<MTLTexture>)input.texture atIndex:slot];
                if (input.accelerationStructure) {
                    for (id<MTLAccelerationStructure> mesh in (__bridge NSArray *)input.instancedMeshes)
                        [encoder useResource:mesh usage:MTLResourceUsageRead];
                    [encoder setAccelerationStructure:(__bridge id<MTLAccelerationStructure>)input.accelerationStructure atBufferIndex:slot];
                } else if (input.arguments) {
                    for (NSUInteger i = 0; i < SlotCount; i++) {
                        id resource = (__bridge id)input.arguments->resources[i];
                        if ([resource conformsToProtocol:@protocol(MTLResource)])
                            [encoder useResource:resource usage:MTLResourceUsageRead];
                    }
                    [encoder setBuffer:(__bridge id<MTLBuffer>)input.arguments->handle.object offset:0 atIndex:slot];
                } else if (input.storage)
                    [encoder setBuffer:(__bridge id<MTLBuffer>)input.storage->handle.object offset:0 atIndex:slot];
                else if (input.bytes)
                    [encoder setBytes:input.bytes length:input.length atIndex:slot];
            }
            if (indirect)
                [encoder dispatchThreadgroupsWithIndirectBuffer:indirectArguments indirectBufferOffset:0
                                          threadsPerThreadgroup:group];
            else
                [encoder dispatchThreads:grid threadsPerThreadgroup:group];
            if (updateFence) [encoder updateFence:updateFence];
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

int compute(lua_State *L) { return dispatch(L, 1, NULL); }
int compute2D(lua_State *L) { return dispatch(L, 2, NULL); }
int compute3D(lua_State *L) { return dispatch(L, 3, NULL); }
int computeIndirect(lua_State *L) { return dispatch(L, IndirectDispatch, NULL); }
int computeIndirect2D(lua_State *L) { return dispatch(L, IndirectDispatch2D, NULL); }

static int prepareMetal4Pass(lua_State *L) {
    return dispatch(L, 3, lua_touserdata(L, lua_upvalueindex(2)));
}

int submitMetal4(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    MetalHandle *queue = luaL_checkudata(L, 1, METAL4_QUEUE);
    checkResourceOwner(L, 1, context);
    BOOL batch = lua_istable(L, 2);
    NSUInteger count = batch ? lua_rawlen(L, 2) : 1;
    luaL_argcheck(L, count > 0 && count <= 16, 2, "expected 1 through 16 ordered compute passes");
    if (batch) {
        lua_pushnil(L);
        while (lua_next(L, 2)) {
            lua_Integer key = lua_tointeger(L, -2);
            if (!lua_isinteger(L, -2) || key < 1 || (NSUInteger)key > count)
                return luaL_error(L, "expected a dense list of Metal 4 compute passes");
            lua_pop(L, 1);
        }
    }
    Metal4Dispatch passes[16] = {0};
    lua_settop(L, batch ? 2 : 8);
    lua_createtable(L, (int)count, 0);
    int pins = lua_gettop(L);
    for (NSUInteger i = 0; i < count; i++) {
        if (batch) {
            lua_rawgeti(L, 2, i+1);
            luaL_checktype(L, -1, LUA_TTABLE);
        }
        int spec = lua_gettop(L);
        lua_pushvalue(L, lua_upvalueindex(1));
        lua_pushlightuserdata(L, &passes[i]);
        lua_pushcclosure(L, prepareMetal4Pass, 2);
        for (int arg = 1; arg <= 7; arg++) {
            if (batch) lua_rawgeti(L, spec, arg);
            else lua_pushvalue(L, 1+arg);
        }
        lua_call(L, 7, 1);
        lua_rawseti(L, pins, i+1);
        if (batch) lua_pop(L, 1);
    }
    char error[2048] = {0};
    @autoreleasepool {
        NSString *failure = runMetal4(context, queue, passes, count);
        if (failure) strlcpy(error, failure.UTF8String, sizeof(error));
    }
    return error[0] ? luaL_error(L, "%s", error) : 0;
}
