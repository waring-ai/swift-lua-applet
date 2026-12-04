#import "LuaMetalInternal.h"

typedef enum { NoTexture, ColorTexture, DepthTexture } TextureBinding;

typedef struct {
    NSUInteger buffers[SlotCount];
    TextureBinding textures[SlotCount];
    BOOL samplers[SlotCount];
} StageBindings;

enum { MaxColorTargets = 2 };

typedef struct {
    NSUInteger count;
    MTLPixelFormat formats[MaxColorTargets];
} ColorLayout;

typedef struct {
    NSUInteger count;
    CFTypeRef textures[MaxColorTargets]; // One depth texture for a depth-only pass.
} PassTargets;

typedef struct {
    MetalHandle handle;
    ColorLayout colors;
    StageBindings geometry, fragment;
    CFTypeRef depthState;
    BOOL depthOnly, mesh;
    NSUInteger vertexSlot, vertexStride, instanceSlot, instanceStride;
} Pipeline;

typedef struct {
    __unsafe_unretained id<MTLRenderCommandEncoder> encoder;
    PassTargets targets;
    Pipeline *pipeline;
    Context *context;
    NSUInteger commands;
    StageBindings vertex, mesh, fragment;
    NSUInteger draws, vertices, uploadedBytes;
} Encoding;

static int releaseHandle(lua_State *L) {
    MetalHandle *handle = lua_touserdata(L, 1);
    if (handle->object) {
        CFRelease(handle->object);
        *handle->usage -= handle->cost;
        handle->object = NULL;
    }
    return 0;
}

static int releaseInstanceScene(lua_State *L) {
    InstanceScene *scene = lua_touserdata(L, 1);
    if (scene->meshes) {
        CFRelease(scene->meshes);
        scene->meshes = NULL;
    }
    return releaseHandle(L);
}

static int releasePipeline(lua_State *L) {
    Pipeline *pipeline = lua_touserdata(L, 1);
    if (pipeline->depthState) {
        CFRelease(pipeline->depthState);
        pipeline->depthState = NULL;
    }
    return releaseHandle(L);
}

static int releaseContext(lua_State *L) {
    Context *context = lua_touserdata(L, 1);
    if (context->indirectCountPipeline) CFRelease(context->indirectCountPipeline);
    if (context->queue) CFRelease(context->queue);
    return 0;
}

void *newHandle(lua_State *L, const char *type, size_t size) {
    return newHandleWithValues(L, type, size, 1);
}

void *newHandleWithValues(lua_State *L, const char *type, size_t size, int values) {
    void *handle = lua_newuserdatauv(L, size, values);
    memset(handle, 0, size);
    luaL_setmetatable(L, type);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_setiuservalue(L, -2, 1);
    return handle;
}

void checkResourceOwner(lua_State *L, int handle, Context *context) {
    lua_getiuservalue(L, handle, 1);
    BOOL same = lua_touserdata(L, -1) == context;
    lua_pop(L, 1);
    if (!same) luaL_error(L, "resource belongs to another Metal context");
}

id<MTLCommandQueue> queueFor(Context *context) {
    if (!context->queue) {
        id<MTLCommandQueue> queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
        if (queue) context->queue = CFRetain((__bridge CFTypeRef)queue);
    }
    return (__bridge id<MTLCommandQueue>)context->queue;
}

static BOOL bindings(NSArray<id<MTLBinding>> *bindings, StageBindings *stage) {
    for (id<MTLBinding> binding in bindings) {
        if (!binding.used) continue;
        NSUInteger slot = binding.index;
        if (slot >= SlotCount || binding.access != MTLBindingAccessReadOnly) return NO;
        switch (binding.type) {
            case MTLBindingTypeBuffer: {
                id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
                if (!buffer.bufferDataSize || buffer.bufferDataSize > MaxBytes ||
                    buffer.bufferDataType == MTLDataTypePointer) return NO;
                stage->buffers[slot] = buffer.bufferDataSize;
                break;
            }
            case MTLBindingTypeTexture: {
                id<MTLTextureBinding> texture = (id<MTLTextureBinding>)binding;
                if (texture.textureType != MTLTextureType2D || texture.arrayLength != 1 ||
                    (texture.textureDataType != MTLDataTypeFloat && texture.textureDataType != MTLDataTypeHalf)) return NO;
                stage->textures[slot] = texture.isDepthTexture ? DepthTexture : ColorTexture;
                break;
            }
            case MTLBindingTypeSampler:
                stage->samplers[slot] = YES;
                break;
            default:
                return NO;
        }
    }
    return YES;
}

typedef struct {
    NSUInteger slot, stride, count, offsets[SlotCount];
    MTLVertexFormat formats[SlotCount];
} VertexLayout;

// Parse both streams before creating any native resources.
static VertexLayout readLayout(lua_State *L, int options, const char *field, int defaultSlot) {
    VertexLayout layout = {0};
    lua_getfield(L, options, field);
    if (!lua_isnil(L, -1)) {
        luaL_checktype(L, -1, LUA_TTABLE);
        lua_getfield(L, -1, "slot");
        lua_Integer slot = luaL_optinteger(L, -1, defaultSlot);
        lua_pop(L, 1);
        lua_getfield(L, -1, "stride");
        lua_Integer stride = luaL_checkinteger(L, -1);
        lua_pop(L, 1);
        if (slot < 0 || slot >= SlotCount) luaL_error(L, "vertex layout slot must be 0 through 7");
        if (stride < 4 || stride > 2048 || stride % 4) luaL_error(L, "invalid vertex stride");
        layout.slot = slot;
        layout.stride = stride;
        lua_getfield(L, -1, "attributes");
        luaL_checktype(L, -1, LUA_TTABLE);
        layout.count = lua_rawlen(L, -1);
        if (layout.count < 1 || layout.count > SlotCount) luaL_error(L, "expected 1 through 8 vertex attributes");
        for (NSUInteger i = 0; i < layout.count; i++) {
            static const char *const names[] = {"float", "float2", "float3", "float4", NULL};
            static const MTLVertexFormat formats[] = {
                MTLVertexFormatFloat, MTLVertexFormatFloat2, MTLVertexFormatFloat3, MTLVertexFormatFloat4
            };
            lua_rawgeti(L, -1, i + 1);
            luaL_checktype(L, -1, LUA_TTABLE);
            lua_getfield(L, -1, "format");
            int format = luaL_checkoption(L, -1, NULL, names);
            lua_pop(L, 1);
            lua_getfield(L, -1, "offset");
            lua_Integer offset = luaL_optinteger(L, -1, 0);
            if (offset < 0 || offset % 4 || offset > stride - (format + 1) * 4)
                luaL_error(L, "vertex attribute must fit inside the stride at a float-aligned offset");
            layout.offsets[i] = offset;
            layout.formats[i] = formats[format];
            lua_pop(L, 2);
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    return layout;
}

static void setLayout(MTLVertexDescriptor *descriptor, const VertexLayout *layout,
                      NSUInteger firstAttribute, MTLVertexStepFunction step) {
    if (!layout->count) return;
    descriptor.layouts[layout->slot].stride = layout->stride;
    descriptor.layouts[layout->slot].stepFunction = step;
    descriptor.layouts[layout->slot].stepRate = 1;
    for (NSUInteger i = 0; i < layout->count; i++) {
        MTLVertexAttributeDescriptor *attribute = descriptor.attributes[firstAttribute + i];
        attribute.format = layout->formats[i];
        attribute.offset = layout->offsets[i];
        attribute.bufferIndex = layout->slot;
    }
}

void checkPipelineBudget(lua_State *L, Context *context) {
    if (context->pipelines >= 32) lua_gc(L, LUA_GCCOLLECT);
    if (context->pipelines >= 32) luaL_error(L, "Metal pipeline limit reached");
}

static MTLPixelFormat colorFormat(lua_State *L, int index) {
    static const char *const names[] = {"bgra8Unorm", "rgba16Float", NULL};
    return luaL_checkoption(L, index, NULL, names) == 0 ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA16Float;
}

// Reject sparse lists as well as indices beyond the supported attachment count.
static NSUInteger attachmentCount(lua_State *L, int index) {
    luaL_checktype(L, index, LUA_TTABLE);
    index = lua_absindex(L, index);
    NSUInteger count = lua_rawlen(L, index);
    if (!count || count > MaxColorTargets) luaL_error(L, "expected one or two color attachments");
    lua_pushnil(L);
    while (lua_next(L, index)) {
        lua_Integer key = lua_tointeger(L, -2);
        if (!lua_isinteger(L, -2) || key < 1 || (NSUInteger)key > count)
            luaL_error(L, "expected an ordered list of color attachments");
        lua_pop(L, 1);
    }
    return count;
}

static BOOL deviceSupportsMesh(id<MTLDevice> device) {
    return [device supportsFamily:MTLGPUFamilyMetal3] || [device supportsFamily:MTLGPUFamilyApple7];
}

static int supportsMesh(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    lua_pushboolean(L, deviceSupportsMesh(queueFor(context).device));
    return 1;
}

typedef enum { VertexPipeline, DepthPipeline, MeshPipeline } PipelineKind;

static int makePipeline(lua_State *L, PipelineKind kind) {
    BOOL depthOnly = kind == DepthPipeline;
    BOOL mesh = kind == MeshPipeline;
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t length;
    const char *bytes = luaL_checklstring(L, 1, &length);
    const char *vertex = luaL_checkstring(L, 2);
    const char *fragment = depthOnly ? NULL : luaL_checkstring(L, 3);
    int options = depthOnly ? 3 : 4;
    luaL_argcheck(L, length && length <= 65536, 1, "expected 1 to 65536 bytes of Metal source");
    static const char *const blends[] = {"replace", "alpha", "premultipliedAlpha", NULL};
    int blend = 0, depth = depthOnly ? 1 : 0;
    ColorLayout colors = depthOnly ? (ColorLayout){0} : (ColorLayout){1, {MTLPixelFormatBGRA8Unorm}};
    VertexLayout layout = {0}, instances = {0};
    if (lua_istable(L, options)) {
        lua_getfield(L, options, "colorFormats");
        if (!lua_isnil(L, -1)) {
            if (depthOnly) return luaL_error(L, "a depth-only pipeline cannot declare color attachments");
            colors.count = attachmentCount(L, -1);
            for (NSUInteger i = 0; i < colors.count; i++) {
                lua_rawgeti(L, -1, i + 1);
                colors.formats[i] = colorFormat(L, -1);
                lua_pop(L, 1);
            }
        }
        lua_pop(L, 1);
        lua_getfield(L, options, "blend");
        blend = luaL_checkoption(L, -1, "replace", blends);
        lua_pop(L, 1);
        if (depthOnly && blend) return luaL_error(L, "a depth-only pipeline cannot blend color");
        static const char *const depths[] = {"none", "less", "lessEqual", NULL};
        lua_getfield(L, options, "depth");
        depth = luaL_checkoption(L, -1, depthOnly ? "less" : "none", depths);
        lua_pop(L, 1);
        if (depthOnly && !depth) return luaL_error(L, "a depth-only pipeline requires depth testing");
        layout = readLayout(L, options, "vertexLayout", 0);
        instances = readLayout(L, options, "instanceLayout", 1);
        if (instances.count && layout.count && instances.slot == layout.slot)
            return luaL_error(L, "vertex and instance layouts require distinct buffer slots");
        if (layout.count + instances.count > SlotCount)
            return luaL_error(L, "expected at most 8 vertex and instance attributes in total");
    } else if (depthOnly) {
        luaL_argcheck(L, lua_isnoneornil(L, options), options, "expected pipeline options table");
    } else {
        blend = luaL_checkoption(L, options, "replace", blends);
    }
    if (mesh && (layout.count || instances.count)) return luaL_error(L, "mesh pipelines generate their own vertices");
    if (mesh && !deviceSupportsMesh(queueFor(context).device)) return luaL_error(L, "Metal mesh shaders are unavailable");
    checkPipelineBudget(L, context);
    char failure[2048] = {0};
    Pipeline *pipeline = newHandle(L, PIPELINE, sizeof(Pipeline));
    pipeline->depthOnly = depthOnly;
    pipeline->mesh = mesh;
    pipeline->colors = colors;
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        NSString *source = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        NSString *vertexName = [NSString stringWithUTF8String:vertex];
        NSString *fragmentName = depthOnly ? nil : [NSString stringWithUTF8String:fragment];
        if (!device || !source || !vertexName || (!depthOnly && !fragmentName)) {
            strlcpy(failure, "Metal unavailable or shader source/name is invalid UTF-8", sizeof(failure));
        } else {
            NSError *error = nil;
            MTLCompileOptions *compileOptions = nil;
            if (mesh) {
                compileOptions = [MTLCompileOptions new];
                compileOptions.languageVersion = MTLLanguageVersion3_0;
            }
            id<MTLLibrary> library = [device newLibraryWithSource:source options:compileOptions error:&error];
            id<MTLFunction> geometry = [library newFunctionWithName:vertexName];
            id<MTLFunction> fragmentFunction = depthOnly ? nil : [library newFunctionWithName:fragmentName];
            MTLRenderPipelineDescriptor *desc = mesh ? nil : [MTLRenderPipelineDescriptor new];
            MTLMeshRenderPipelineDescriptor *meshDesc = mesh ? [MTLMeshRenderPipelineDescriptor new] : nil;
            if (layout.count || instances.count) {
                MTLVertexDescriptor *vertices = [MTLVertexDescriptor vertexDescriptor];
                setLayout(vertices, &layout, 0, MTLVertexStepFunctionPerVertex);
                setLayout(vertices, &instances, layout.count, MTLVertexStepFunctionPerInstance);
                desc.vertexDescriptor = vertices;
                pipeline->vertexSlot = layout.slot;
                pipeline->vertexStride = layout.stride;
                pipeline->instanceSlot = instances.slot;
                pipeline->instanceStride = instances.stride;
            }
            id<MTLDepthStencilState> depthState = nil;
            if (depth) {
                desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                meshDesc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                MTLDepthStencilDescriptor *settings = [MTLDepthStencilDescriptor new];
                settings.depthCompareFunction = depth == 1 ? MTLCompareFunctionLess : MTLCompareFunctionLessEqual;
                settings.depthWriteEnabled = YES;
                depthState = [device newDepthStencilStateWithDescriptor:settings];
            }
            for (NSUInteger i = 0; i < colors.count; i++) {
                MTLRenderPipelineColorAttachmentDescriptor *color = mesh ? meshDesc.colorAttachments[i] : desc.colorAttachments[i];
                color.pixelFormat = colors.formats[i];
                if (!blend) continue;
                color.blendingEnabled = YES;
                color.sourceRGBBlendFactor = blend == 1 ? MTLBlendFactorSourceAlpha : MTLBlendFactorOne;
                color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                color.sourceAlphaBlendFactor = MTLBlendFactorOne;
                color.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            }
            MTLRenderPipelineReflection *reflection = nil;
            id<MTLRenderPipelineState> state = nil;
            if (geometry && geometry.functionType == (mesh ? MTLFunctionTypeMesh : MTLFunctionTypeVertex) &&
                (depthOnly || (fragmentFunction && fragmentFunction.functionType == MTLFunctionTypeFragment))) {
                if (mesh) {
                    meshDesc.meshFunction = geometry;
                    meshDesc.fragmentFunction = fragmentFunction;
                    state = [device newRenderPipelineStateWithMeshDescriptor:meshDesc options:MTLPipelineOptionBindingInfo
                                                                  reflection:&reflection error:&error];
                } else {
                    desc.vertexFunction = geometry;
                    desc.fragmentFunction = fragmentFunction;
                    state = [device newRenderPipelineStateWithDescriptor:desc options:MTLPipelineOptionBindingInfo
                                                              reflection:&reflection error:&error];
                }
            }
            if (!state) strlcpy(failure, error.localizedDescription.UTF8String ?: "Invalid Metal entry points", sizeof(failure));
            else if (depth && !depthState) strlcpy(failure, "Unable to allocate Metal depth state", sizeof(failure));
            else if (!reflection || !bindings(mesh ? reflection.meshBindings : reflection.vertexBindings, &pipeline->geometry) ||
                     !bindings(reflection.fragmentBindings, &pipeline->fragment)) {
                strlcpy(failure, "Shaders accept fixed-size read-only buffers, 2D texture inputs and samplers at slots 0 through 7", sizeof(failure));
            } else {
                if (depthState) pipeline->depthState = CFRetain((__bridge CFTypeRef)depthState);
                pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
                context->pipelines++;
            }
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

static int makeRenderPipeline(lua_State *L) { return makePipeline(L, VertexPipeline); }
static int makeDepthPipeline(lua_State *L) { return makePipeline(L, DepthPipeline); }

static int makeMeshPipeline(lua_State *L) { return makePipeline(L, MeshPipeline); }

static Encoding *active(lua_State *L) {
    Encoding *scope = luaL_checkudata(L, 1, ENCODER);
    if (!scope->encoder) luaL_error(L, "Metal render encoder has ended");
    if (++scope->commands > 4096) luaL_error(L, "Metal encoder command limit reached");
    return scope;
}

typedef enum { VertexStage, MeshStage, FragmentStage } ShaderStage;

static StageBindings *stageBindings(Encoding *scope, ShaderStage stage) {
    if (stage == FragmentStage) return &scope->fragment;
    return stage == MeshStage ? &scope->mesh : &scope->vertex;
}

static void checkStage(lua_State *L, Encoding *scope, ShaderStage stage) {
    if (stage != FragmentStage && (stage == MeshStage) != scope->pipeline->mesh)
        luaL_error(L, "binding stage must match the active geometry pipeline");
}

static int setBytes(lua_State *L, ShaderStage stage) {
    Encoding *scope = active(L);
    checkStage(L, scope, stage);
    lua_Integer slot = luaL_checkinteger(L, 2);
    size_t count;
    const char *bytes = luaL_checklstring(L, 3, &count);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, count && count <= MaxBytes, 3, "expected 1 through 4096 packed bytes");
    if (scope->uploadedBytes + count > (1 << 20)) return luaL_error(L, "Metal pass upload limit reached");
    scope->uploadedBytes += count;
    if (stage == VertexStage) [scope->encoder setVertexBytes:bytes length:count atIndex:slot];
    else if (stage == MeshStage) [scope->encoder setMeshBytes:bytes length:count atIndex:slot];
    else [scope->encoder setFragmentBytes:bytes length:count atIndex:slot];
    stageBindings(scope, stage)->buffers[slot] = count;
    return 0;
}

// Push the exact storage version being inspected or encoded.
BufferStorage *bufferStorage(lua_State *L, int argument) {
    luaL_checkudata(L, argument, BUFFER);
    lua_getiuservalue(L, argument, 1);
    return luaL_checkudata(L, -1, BUFFER_STORAGE);
}

// Buffer versions and texture upload staging share the context's buffer budget.
BufferStorage *newBufferStorage(lua_State *L, int contextIndex, size_t count) {
    Context *context = lua_touserdata(L, contextIndex);
    size_t cost = (count + 4095) & ~(size_t)4095;
    if (context->bufferBytes + cost > ResourceBudget) lua_gc(L, LUA_GCCOLLECT);
    BufferStorage *storage = lua_newuserdatauv(L, sizeof(BufferStorage), 1);
    memset(storage, 0, sizeof(*storage));
    luaL_setmetatable(L, BUFFER_STORAGE);
    lua_pushvalue(L, contextIndex);
    lua_setiuservalue(L, -2, 1);
    // Lua allocation can run finalizers. Check the budget afterwards.
    if (context->bufferBytes + cost > ResourceBudget) luaL_error(L, "Metal buffer limit reached");
    storage->handle.cost = cost;
    storage->handle.usage = &context->bufferBytes;
    return storage;
}

void retainBuffer(BufferStorage *storage, id<MTLBuffer> buffer) {
    if (buffer) {
        storage->handle.object = CFRetain((__bridge CFTypeRef)buffer);
        *storage->handle.usage += storage->handle.cost;
    }
}

static BufferStorage *allocateBuffer(lua_State *L, int contextIndex, int source, size_t count) {
    Context *context = lua_touserdata(L, contextIndex);
    BufferStorage *storage = newBufferStorage(L, contextIndex, count);
    const void *bytes;
    if (lua_type(L, source) == LUA_TSTRING) {
        bytes = lua_tostring(L, source);
    } else {
        BufferStorage *current = bufferStorage(L, source);
        bytes = [(__bridge id<MTLBuffer>)current->handle.object contents];
        lua_pop(L, 1);
    }
    @autoreleasepool {
        id<MTLBuffer> buffer = [queueFor(context).device newBufferWithBytes:bytes length:count
                                                                    options:MTLResourceStorageModeShared];
        retainBuffer(storage, buffer);
    }
    if (!storage->handle.object) luaL_error(L, "Unable to allocate Metal buffer");
    return storage;
}

static int makeBufferWithAccess(lua_State *L, BOOL gpuWritable) {
    size_t count;
    luaL_checklstring(L, 1, &count);
    luaL_argcheck(L, count && count <= (4 << 20), 1, "expected 1 byte through 4 MiB");
    lua_newuserdatauv(L, 0, 1);
    luaL_setmetatable(L, BUFFER);
    BufferStorage *storage = allocateBuffer(L, lua_upvalueindex(1), 1, count);
    storage->gpuWritable = gpuWritable;
    lua_setiuservalue(L, -2, 1);
    return 1;
}

static int makeBuffer(lua_State *L) { return makeBufferWithAccess(L, NO); }
static int makeComputeBuffer(lua_State *L) { return makeBufferWithAccess(L, YES); }

static int writeBuffer(lua_State *L) {
    lua_Integer offset = luaL_checkinteger(L, 2);
    size_t count;
    luaL_checktype(L, 3, LUA_TSTRING);
    const char *bytes = lua_tolstring(L, 3, &count);
    BufferStorage *storage = bufferStorage(L, 1);
    if (storage->gpuWritable) return luaL_error(L, "compute buffers can only be updated by GPU kernels");
    __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
    luaL_argcheck(L, offset >= 0 && (NSUInteger)offset <= buffer.length &&
                  count <= buffer.length - (NSUInteger)offset, 2, "write exceeds Metal buffer bounds");
    if (!count) return 0;
    if (storage->pinnedPasses) {
        lua_getiuservalue(L, -1, 1);
        storage = allocateBuffer(L, lua_gettop(L), 1, buffer.length);
        buffer = (__bridge id<MTLBuffer>)storage->handle.object;
        lua_setiuservalue(L, 1, 1);
    }
    memcpy((uint8_t *)buffer.contents + offset, bytes, count);
    return 0;
}

// Keep encoded resources charged to the Lua state until the command finishes.
static void pinResource(lua_State *L, int argument) {
    lua_getiuservalue(L, 1, 1);
    lua_pushvalue(L, argument);
    lua_pushboolean(L, 1);
    lua_rawset(L, -3);
    lua_pop(L, 1);
}

// Each pass holds a given storage version once, including overwritten bindings.
void pinStorageInTable(lua_State *L, int table, int version, BufferStorage *storage) {
    lua_pushvalue(L, version);
    lua_rawget(L, table);
    BOOL pinned = !lua_isnil(L, -1);
    lua_pop(L, 1);
    if (!pinned) {
        lua_pushvalue(L, version);
        lua_pushboolean(L, 1);
        lua_rawset(L, table);
        storage->pinnedPasses++;
    }
}

static void pinBufferStorage(lua_State *L, BufferStorage *storage) {
    int version = lua_gettop(L);
    lua_getiuservalue(L, 1, 1);
    pinStorageInTable(L, lua_gettop(L), version, storage);
    lua_pop(L, 1);
}

// Storage versions are keys. Other pinned resources need no release bookkeeping.
static void releasePassBuffers(lua_State *L) {
    lua_pushnil(L);
    while (lua_next(L, -2)) {
        BufferStorage *storage = luaL_testudata(L, -2, BUFFER_STORAGE);
        if (storage) storage->pinnedPasses--;
        lua_pop(L, 1);
    }
}

static void usePipeline(Encoding *scope, Pipeline *pipeline) {
    [scope->encoder setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)pipeline->handle.object];
    if (pipeline->depthState)
        [scope->encoder setDepthStencilState:(__bridge id<MTLDepthStencilState>)pipeline->depthState];
    scope->pipeline = pipeline;
}

static int setRenderPipelineState(lua_State *L) {
    Encoding *scope = active(L);
    Pipeline *pipeline = luaL_checkudata(L, 2, PIPELINE);
    checkResourceOwner(L, 2, scope->context);
    if (pipeline->colors.count != scope->pipeline->colors.count ||
        memcmp(pipeline->colors.formats, scope->pipeline->colors.formats, pipeline->colors.count * sizeof(MTLPixelFormat)))
        return luaL_argerror(L, 2, "pipeline color attachment must match the render pass");
    if ((pipeline->depthState != NULL) != (scope->pipeline->depthState != NULL))
        return luaL_argerror(L, 2, "pipeline depth attachment must match the render pass");
    pinResource(L, 2);
    usePipeline(scope, pipeline);
    return 0;
}

static int setViewport(lua_State *L) {
    Encoding *scope = active(L);
    __unsafe_unretained id<MTLTexture> target = (__bridge id<MTLTexture>)scope->targets.textures[0];
    double x = luaL_checknumber(L, 2), y = luaL_checknumber(L, 3);
    double width = luaL_checknumber(L, 4), height = luaL_checknumber(L, 5);
    luaL_argcheck(L, x >= 0 && x < target.width, 2, "viewport x outside render target");
    luaL_argcheck(L, y >= 0 && y < target.height, 3, "viewport y outside render target");
    luaL_argcheck(L, width > 0 && width <= target.width - x, 4, "viewport width outside render target");
    luaL_argcheck(L, height > 0 && height <= target.height - y, 5, "viewport height outside render target");
    [scope->encoder setViewport:(MTLViewport){x, y, width, height, 0, 1}];
    return 0;
}

static int setScissorRect(lua_State *L) {
    Encoding *scope = active(L);
    __unsafe_unretained id<MTLTexture> target = (__bridge id<MTLTexture>)scope->targets.textures[0];
    lua_Integer x = luaL_checkinteger(L, 2), y = luaL_checkinteger(L, 3);
    lua_Integer width = luaL_checkinteger(L, 4), height = luaL_checkinteger(L, 5);
    luaL_argcheck(L, x >= 0 && (NSUInteger)x <= target.width, 2, "scissor x outside render target");
    luaL_argcheck(L, y >= 0 && (NSUInteger)y <= target.height, 3, "scissor y outside render target");
    luaL_argcheck(L, width >= 0 && (NSUInteger)width <= target.width - (NSUInteger)x,
                  4, "scissor width outside render target");
    luaL_argcheck(L, height >= 0 && (NSUInteger)height <= target.height - (NSUInteger)y,
                  5, "scissor height outside render target");
    [scope->encoder setScissorRect:(MTLScissorRect){x, y, width, height}];
    return 0;
}

static int setBuffer(lua_State *L, ShaderStage stage) {
    Encoding *scope = active(L);
    checkStage(L, scope, stage);
    lua_Integer slot = luaL_checkinteger(L, 2);
    lua_Integer offset = luaL_optinteger(L, 4, 0);
    BufferStorage *storage = bufferStorage(L, 3);
    if (stage == MeshStage || storage->gpuWritable) checkResourceOwner(L, -1, scope->context);
    __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, offset >= 0 && (NSUInteger)offset < buffer.length && offset % 256 == 0,
                  4, "offset must be inside the buffer and aligned to 256 bytes");
    pinBufferStorage(L, storage);
    if (stage == VertexStage) [scope->encoder setVertexBuffer:buffer offset:offset atIndex:slot];
    else if (stage == MeshStage) [scope->encoder setMeshBuffer:buffer offset:offset atIndex:slot];
    else [scope->encoder setFragmentBuffer:buffer offset:offset atIndex:slot];
    stageBindings(scope, stage)->buffers[slot] = buffer.length - offset;
    return 0;
}

static int setVertexBuffer(lua_State *L) { return setBuffer(L, VertexStage); }
static int setMeshBuffer(lua_State *L) { return setBuffer(L, MeshStage); }
static int setFragmentBuffer(lua_State *L) { return setBuffer(L, FragmentStage); }

static int setVertexBytes(lua_State *L) { return setBytes(L, VertexStage); }
static int setMeshBytes(lua_State *L) { return setBytes(L, MeshStage); }
static int setFragmentBytes(lua_State *L) { return setBytes(L, FragmentStage); }

static int makeSampler(lua_State *L) {
    static const char *const filters[] = {"nearest", "linear", NULL};
    static const char *const addresses[] = {"clampToEdge", "repeat", "mirrorRepeat", NULL};
    static const MTLSamplerAddressMode modes[] = {
        MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat
    };
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    int filter = luaL_checkoption(L, 1, "nearest", filters);
    int address = luaL_checkoption(L, 2, "clampToEdge", addresses);
    static const char *const comparisons[] = {"never", "less", "lessEqual", NULL};
    int comparison = luaL_checkoption(L, 3, "never", comparisons);
    if (context->samplers >= 32) lua_gc(L, LUA_GCCOLLECT);
    if (context->samplers >= 32) return luaL_error(L, "Metal sampler limit reached");
    MetalHandle *handle = newHandle(L, SAMPLER, sizeof(MetalHandle));
    @autoreleasepool {
        MTLSamplerDescriptor *desc = [MTLSamplerDescriptor new];
        desc.minFilter = desc.magFilter = filter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        if (comparison) desc.compareFunction = comparison == 1 ? MTLCompareFunctionLess : MTLCompareFunctionLessEqual;
        desc.sAddressMode = desc.tAddressMode = modes[address];
        id<MTLSamplerState> sampler = [queueFor(context).device newSamplerStateWithDescriptor:desc];
        if (sampler) {
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)sampler), 1, &context->samplers };
            context->samplers++;
        }
    }
    return handle->object ? 1 : luaL_error(L, "Unable to allocate Metal sampler");
}

static int bindTexture(lua_State *L, ShaderStage stage) {
    Encoding *scope = active(L);
    checkStage(L, scope, stage);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_testudata(L, 3, DEPTH);
    BOOL depth = handle != NULL;
    if (!depth) handle = luaL_checkudata(L, 3, TEXTURE);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    for (NSUInteger i = 0; i < scope->targets.count; i++) {
        luaL_argcheck(L, handle->object != scope->targets.textures[i], 3, "cannot sample the active render target");
    }
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    if (stage == MeshStage || depth || (texture.usage & MTLTextureUsageShaderWrite)) checkResourceOwner(L, 3, scope->context);
    pinResource(L, 3);
    if (stage == VertexStage) [scope->encoder setVertexTexture:texture atIndex:slot];
    else if (stage == MeshStage) [scope->encoder setMeshTexture:texture atIndex:slot];
    else [scope->encoder setFragmentTexture:texture atIndex:slot];
    stageBindings(scope, stage)->textures[slot] = depth ? DepthTexture : ColorTexture;
    return 0;
}

static int bindSampler(lua_State *L, ShaderStage stage) {
    Encoding *scope = active(L);
    checkStage(L, scope, stage);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_checkudata(L, 3, SAMPLER);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    if (stage == MeshStage) checkResourceOwner(L, 3, scope->context);
    pinResource(L, 3);
    id<MTLSamplerState> sampler = (__bridge id<MTLSamplerState>)handle->object;
    if (stage == VertexStage) [scope->encoder setVertexSamplerState:sampler atIndex:slot];
    else if (stage == MeshStage) [scope->encoder setMeshSamplerState:sampler atIndex:slot];
    else [scope->encoder setFragmentSamplerState:sampler atIndex:slot];
    stageBindings(scope, stage)->samplers[slot] = YES;
    return 0;
}

static int setVertexTexture(lua_State *L) { return bindTexture(L, VertexStage); }
static int setMeshTexture(lua_State *L) { return bindTexture(L, MeshStage); }
static int setFragmentTexture(lua_State *L) { return bindTexture(L, FragmentStage); }
static int setVertexSampler(lua_State *L) { return bindSampler(L, VertexStage); }
static int setMeshSampler(lua_State *L) { return bindSampler(L, MeshStage); }
static int setFragmentSampler(lua_State *L) { return bindSampler(L, FragmentStage); }

static MTLPrimitiveType primitive(lua_State *L) {
    static const char *const modes[] = {"point", "line", "lineStrip", "triangle", "triangleStrip", NULL};
    static const MTLPrimitiveType types[] = { MTLPrimitiveTypePoint, MTLPrimitiveTypeLine, MTLPrimitiveTypeLineStrip,
                                              MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip };
    return types[luaL_checkoption(L, 2, NULL, modes)];
}

static NSUInteger instanceCount(lua_State *L, int argument) {
    lua_Integer count = luaL_optinteger(L, argument, 1);
    luaL_argcheck(L, count > 0, argument, "invalid instance count");
    return (NSUInteger)count;
}

static void validateDraw(lua_State *L, Encoding *scope, NSUInteger count, NSUInteger instances) {
    if (scope->draws >= 256 || instances > (PassVertexLimit - scope->vertices) / count)
        luaL_error(L, "Metal draw limit reached");
    Pipeline *pipeline = scope->pipeline;
    StageBindings *geometry = pipeline->mesh ? &scope->mesh : &scope->vertex;
    if (pipeline->instanceStride && instances > geometry->buffers[pipeline->instanceSlot] / pipeline->instanceStride)
        luaL_error(L, "instance count exceeds bound instance layout data");
    for (int i = 0; i < SlotCount; i++) {
        if (geometry->buffers[i] < scope->pipeline->geometry.buffers[i] ||
            scope->fragment.buffers[i] < scope->pipeline->fragment.buffers[i])
            luaL_error(L, "missing or short Metal shader buffer at slot %d", i);
        if ((scope->pipeline->geometry.textures[i] && !geometry->textures[i]) ||
            (scope->pipeline->fragment.textures[i] && !scope->fragment.textures[i]))
            luaL_error(L, "missing Metal shader texture at slot %d", i);
        if ((pipeline->geometry.textures[i] && pipeline->geometry.textures[i] != geometry->textures[i]) ||
            (pipeline->fragment.textures[i] && pipeline->fragment.textures[i] != scope->fragment.textures[i]))
            luaL_error(L, "Metal shader texture depth/color type mismatch at slot %d", i);
        if ((scope->pipeline->geometry.samplers[i] && !geometry->samplers[i]) ||
            (scope->pipeline->fragment.samplers[i] && !scope->fragment.samplers[i]))
            luaL_error(L, "missing Metal shader sampler at slot %d", i);
    }
}

static void validateVertex(lua_State *L, Encoding *scope, NSUInteger last) {
    Pipeline *pipeline = scope->pipeline;
    if (pipeline->vertexStride && last >= scope->vertex.buffers[pipeline->vertexSlot] / pipeline->vertexStride)
        luaL_error(L, "vertex index exceeds bound vertex layout data");
}

// A Metal 3 mesh can output 512 triangles (1536 indices) or 256 unique vertices.
// Charge the larger bound for every group, independent of the applet's shader or its chosen LOD.
static int drawMesh(lua_State *L) {
    Encoding *scope = active(L);
    checkStage(L, scope, MeshStage);
    lua_Integer groups = luaL_checkinteger(L, 2), threads = luaL_checkinteger(L, 3);
    const NSUInteger cost = 512 * 3;
    luaL_argcheck(L, groups > 0 && groups <= PassVertexLimit / cost, 2, "invalid mesh group count");
    __unsafe_unretained id<MTLRenderPipelineState> state = (__bridge id<MTLRenderPipelineState>)scope->pipeline->handle.object;
    luaL_argcheck(L, threads > 0 && (NSUInteger)threads <= state.maxTotalThreadsPerMeshThreadgroup,
                  3, "invalid mesh threadgroup width");
    if (@available(macOS 26.0, *)) {
        MTLSize required = state.requiredThreadsPerMeshThreadgroup;
        if (required.width && (required.width != (NSUInteger)threads || required.height != 1 || required.depth != 1))
            return luaL_argerror(L, 3, "threadgroup dimensions do not match the mesh pipeline");
    }
    validateDraw(L, scope, cost, groups);
    scope->draws++;
    scope->vertices += cost * groups;
    [scope->encoder drawMeshThreadgroups:MTLSizeMake(groups, 1, 1)
               threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(threads, 1, 1)];
    return 0;
}

static int draw(lua_State *L) {
    Encoding *scope = active(L);
    checkStage(L, scope, VertexStage);
    MTLPrimitiveType mode = primitive(L);
    lua_Integer start = luaL_checkinteger(L, 3), count = luaL_checkinteger(L, 4);
    luaL_argcheck(L, start >= 0 && start <= 65535, 3, "invalid vertex start");
    luaL_argcheck(L, count > 0 && count <= 65535, 4, "invalid vertex count");
    NSUInteger instances = instanceCount(L, 5);
    validateDraw(L, scope, count, instances);
    validateVertex(L, scope, start + count - 1);
    scope->draws++;
    scope->vertices += count * instances;
    [scope->encoder drawPrimitives:mode vertexStart:start vertexCount:count instanceCount:instances];
    return 0;
}

static int drawIndirect(lua_State *L) {
    Encoding *scope = active(L);
    checkStage(L, scope, VertexStage);
    MTLPrimitiveType mode = primitive(L);
    IndirectDraw *draw = luaL_checkudata(L, 3, INDIRECT_DRAW);
    lua_getiuservalue(L, 3, 1);
    BufferStorage *arguments = luaL_checkudata(L, -1, BUFFER_STORAGE);
    checkResourceOwner(L, -1, scope->context);
    validateDraw(L, scope, draw->count, draw->maximumInstances);
    validateVertex(L, scope, draw->start + draw->count - 1);
    pinResource(L, 3);
    scope->draws++;
    scope->vertices += draw->count * draw->maximumInstances;
    [scope->encoder drawPrimitives:mode indirectBuffer:(__bridge id<MTLBuffer>)arguments->handle.object
              indirectBufferOffset:0];
    return 0;
}

static int drawIndexed(lua_State *L) {
    static const char *const formats[] = {"uint16", "uint32", NULL};
    Encoding *scope = active(L);
    checkStage(L, scope, VertexStage);
    MTLPrimitiveType mode = primitive(L);
    lua_Integer count = luaL_checkinteger(L, 3);
    luaL_argcheck(L, count > 0 && count <= 65535, 3, "invalid index count");
    BOOL wide = luaL_checkoption(L, 4, NULL, formats) == 1;
    lua_Integer offset = luaL_optinteger(L, 6, 0);
    NSUInteger instances = instanceCount(L, 7);
    BufferStorage *storage = bufferStorage(L, 5);
    if (storage->gpuWritable) return luaL_argerror(L, 5, "index data requires a CPU-owned buffer");
    __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
    NSUInteger size = wide ? sizeof(uint32_t) : sizeof(uint16_t);
    luaL_argcheck(L, offset >= 0 && offset % size == 0 && (NSUInteger)offset <= buffer.length &&
                  (NSUInteger)count <= (buffer.length - offset) / size, 6, "invalid index buffer range or alignment");
    validateDraw(L, scope, count, instances);
    if (scope->pipeline->vertexStride) {
        const void *indices = (const uint8_t *)buffer.contents + offset;
        NSUInteger maximum = 0;
        for (NSUInteger i = 0; i < (NSUInteger)count; i++) {
            NSUInteger index = wide ? ((const uint32_t *)indices)[i] : ((const uint16_t *)indices)[i];
            maximum = MAX(maximum, index);
        }
        validateVertex(L, scope, maximum);
    }
    pinBufferStorage(L, storage);
    scope->draws++;
    scope->vertices += count * instances;
    [scope->encoder drawIndexedPrimitives:mode indexCount:count indexType:wide ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16
                              indexBuffer:buffer indexBufferOffset:offset instanceCount:instances];
    return 0;
}

static NSUInteger dimension(lua_State *L, int index) {
    lua_Integer value = luaL_checkinteger(L, index);
    luaL_argcheck(L, value > 0 && value <= 2048, index, "texture dimension must be 1 through 2048");
    return (NSUInteger)value;
}

static size_t bytesPerPixel(MTLPixelFormat format) {
    return format == MTLPixelFormatRGBA16Float ? 8 : 4;
}

// Push the texture and reserve its budget before Lua can run the encoding callback.
static MetalHandle *allocateTexture(lua_State *L, Context *context, NSUInteger width, NSUInteger height,
                                    const char *pixels, MTLPixelFormat format, MTLTextureUsage usage) {
    size_t row = width * bytesPerPixel(format);
    size_t cost = MAX(4096, ((row + 255) & ~(size_t)255) * height);
    if (context->textureBytes + cost > ResourceBudget) lua_gc(L, LUA_GCCOLLECT);
    BOOL depth = format == MTLPixelFormatDepth32Float;
    MetalHandle *handle = newHandle(L, depth ? DEPTH : TEXTURE, sizeof(MetalHandle));
    if (context->textureBytes + cost > ResourceBudget) luaL_error(L, "Metal texture limit reached");
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                        width:width height:height mipmapped:NO];
        desc.usage = usage;
        if (depth) desc.storageMode = MTLStorageModePrivate;
        if (pixels) desc.storageMode = device.hasUnifiedMemory ? MTLStorageModeShared : MTLStorageModeManaged;
        id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
        if (texture) {
            if (pixels) [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0
                                     withBytes:pixels bytesPerRow:row];
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)texture), cost, &context->textureBytes };
            context->textureBytes += cost;
        }
    }
    if (!handle->object) luaL_error(L, "Unable to allocate Metal texture");
    return handle;
}

static int makeRenderTexture(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    NSUInteger width = dimension(L, 1), height = dimension(L, 2);
    allocateTexture(L, context, width, height, NULL, colorFormat(L, 3),
                    MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    return 1;
}

static int makeDepthTexture(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    NSUInteger width = dimension(L, 1), height = dimension(L, 2);
    allocateTexture(L, context, width, height, NULL, MTLPixelFormatDepth32Float,
                    MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    return 1;
}

// A single ordered queue can reuse same-sized depth storage even across in-flight frames.
// Weak cache entries let the texture budget reclaim sizes that are no longer in use.
static CFTypeRef pinDepth(lua_State *L, Context *context, NSUInteger width, NSUInteger height) {
    int pins = lua_gettop(L);
    lua_getiuservalue(L, lua_upvalueindex(1), 1);
    lua_Integer key = (lua_Integer)((uint64_t)width << 32 | height);
    lua_rawgeti(L, -1, key);
    MetalHandle *handle = lua_touserdata(L, -1);
    if (!handle) {
        lua_pop(L, 1);
        handle = allocateTexture(L, context, width, height, NULL, MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget);
        lua_pushvalue(L, -1);
        lua_rawseti(L, -3, key);
    }
    lua_rawseti(L, pins, 3);
    lua_pop(L, 1);
    return handle->object;
}

static const char *texelLengthError(MTLPixelFormat format) {
    if (format == MTLPixelFormatRGBA16Float) return "expected width * height * 8 tightly packed RGBA16Float bytes";
    return format == MTLPixelFormatRG16Float ? "expected width * height * 4 tightly packed RG16Float bytes"
                                             : "expected width * height * 4 tightly packed BGRA bytes";
}

static int makeDataTexture(lua_State *L, BOOL writable) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    NSUInteger width = dimension(L, 1), height = dimension(L, 2);
    MTLPixelFormat format = MTLPixelFormatBGRA8Unorm;
    MTLTextureUsage usage = MTLTextureUsageShaderRead;
    if (writable) {
        static const char *const formats[] = {"bgra8Unorm", "rg16Float", "rgba16Float", NULL};
        int index = luaL_checkoption(L, 3, NULL, formats);
        if (index == 1) format = MTLPixelFormatRG16Float;
        if (index == 2) format = MTLPixelFormatRGBA16Float;
        usage |= MTLTextureUsageShaderWrite;
    }
    if (format == MTLPixelFormatBGRA8Unorm) usage |= MTLTextureUsageRenderTarget;
    int data = writable ? 4 : 3;
    size_t length;
    luaL_checktype(L, data, LUA_TSTRING);
    const char *pixels = lua_tolstring(L, data, &length);
    luaL_argcheck(L, length == width * height * bytesPerPixel(format), data, texelLengthError(format));
    allocateTexture(L, context, width, height, pixels, format, usage);
    return 1;
}

static int makeTexture(lua_State *L) { return makeDataTexture(L, NO); }
static int makeComputeTexture(lua_State *L) { return makeDataTexture(L, YES); }

// Host entry points run on the interpreter thread, outside a Lua call.
static char contextKey;

static Context *installedContext(lua_State *L) {
    lua_rawgetp(L, LUA_REGISTRYINDEX, &contextKey);
    Context *context = lua_touserdata(L, -1);
    lua_pop(L, 1);
    return context;
}

id<MTLCommandBuffer> lm_begin_frame(lua_State *L, id<MTLTexture> target) {
    if (!lua_checkstack(L, 6)) return nil;
    Context *context = installedContext(L);
    if (!context || context->frameCommand || target.pixelFormat != MTLPixelFormatBGRA8Unorm) return nil;
    id<MTLCommandQueue> queue = queueFor(context);
    if (!queue || target.device != queue.device) return nil;
    id<MTLCommandBuffer> command = [queue commandBuffer];
    if (!command) return nil;
    context->frameCommand = command;
    context->drawableTexture = target;
    context->framePasses = 0;
    context->frameFailed = NO;
    context->presented = NO;
    return command;
}

BOOL lm_end_frame(lua_State *L) {
    Context *context = installedContext(L);
    if (!context || !context->frameCommand) return NO;
    context->frameCommand = nil;
    context->drawableTexture = nil;
    return context->presented && !context->frameFailed;
}

void lm_release_frame(lua_State *L, id<MTLCommandBuffer> command) {
    const void *key = (__bridge const void *)command;
    lua_rawgetp(L, LUA_REGISTRYINDEX, key);
    if (lua_istable(L, -1)) {
        size_t passes = lua_rawlen(L, -1);
        for (size_t i = 1; i <= passes; i++) {
            lua_rawgeti(L, -1, i);
            releasePassBuffers(L);
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    lua_pushnil(L);
    lua_rawsetp(L, LUA_REGISTRYINDEX, key);
}

// The table on top holds all Lua resources used by this pass.
void pinFrameResources(lua_State *L, Context *context) {
    const void *key = (__bridge const void *)context->frameCommand;
    lua_rawgetp(L, LUA_REGISTRYINDEX, key);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        lua_newtable(L);
        lua_pushvalue(L, -1);
        lua_rawsetp(L, LUA_REGISTRYINDEX, key);
    }
    lua_pushvalue(L, -2);
    lua_rawseti(L, -2, lua_rawlen(L, -2) + 1);
    lua_pop(L, 1);
}

void checkFramePass(lua_State *L, Context *context) {
    if (context->frameFailed || context->presented) luaL_error(L, "Metal frame has already ended");
    if (context->framePasses >= 16) luaL_error(L, "Metal frame pass limit reached");
}

// Consecutive stack slots hold the exact destination handles, even if Lua mutates the caller's table.
static int encodePass(lua_State *L, Context *context, Pipeline *pipeline, PassTargets targets,
                      int firstHandle, int result, int callback, MTLLoadAction loadAction) {
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)targets.textures[0];
    checkResourceOwner(L, 1, context);
    if (pipeline->depthOnly != (texture.pixelFormat == MTLPixelFormatDepth32Float) ||
        (!pipeline->depthOnly && pipeline->colors.count != targets.count))
        return luaL_argerror(L, 1, "pipeline color attachment count or type must match the render pass");
    for (NSUInteger i = 0; i < pipeline->colors.count; i++) {
        __unsafe_unretained id<MTLTexture> target = (__bridge id<MTLTexture>)targets.textures[i];
        if (target.pixelFormat != pipeline->colors.formats[i] ||
            (target.usage != MTLTextureUsageUnknown && !(target.usage & MTLTextureUsageRenderTarget)))
            return luaL_argerror(L, 1, "pipeline color attachment format must match the render target");
        if (target.width != texture.width || target.height != texture.height)
            return luaL_argerror(L, 2, "render targets must have matching dimensions");
        for (NSUInteger j = 0; j < i; j++)
            if (targets.textures[j] == targets.textures[i]) return luaL_argerror(L, 2, "duplicate render target");
    }
    BOOL live = context->frameCommand != nil;
    if (live) {
        checkFramePass(L, context);
        context->framePasses++;
        // Even if Lua catches an encoder error, a partially encoded frame must never be submitted.
        context->frameFailed = YES;
    }
    Encoding *scope = lua_newuserdatauv(L, sizeof(Encoding), 1);
    memset(scope, 0, sizeof(*scope));
    int encoderIndex = lua_gettop(L);
    luaL_setmetatable(L, ENCODER);
    lua_newtable(L);
    CFTypeRef depth = pipeline->depthOnly ? targets.textures[0] : NULL;
    if (!depth && pipeline->depthState) depth = pinDepth(L, context, texture.width, texture.height);
    if (live) {
        // Keep the pipeline, destination and all bound resources charged through GPU completion.
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        for (NSUInteger i = 0; i < targets.count; i++) {
            lua_pushvalue(L, firstHandle + (int)i);
            lua_rawseti(L, -2, 4 + i); // Slot 3 holds the pass-local depth attachment.
        }
        pinFrameResources(L, context);
    }
    lua_setiuservalue(L, -2, 1);
    lua_pushvalue(L, callback);
    lua_pushvalue(L, -2);
    BOOL ok = NO;
    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLCommandQueue> queue = queueFor(context);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        for (NSUInteger i = 0; i < pipeline->colors.count; i++) {
            pass.colorAttachments[i].texture = (__bridge id<MTLTexture>)targets.textures[i];
            pass.colorAttachments[i].loadAction = loadAction;
            pass.colorAttachments[i].storeAction = MTLStoreActionStore;
        }
        if (depth) {
            pass.depthAttachment.texture = (__bridge id<MTLTexture>)depth;
            pass.depthAttachment.clearDepth = 1;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = pipeline->depthOnly ? MTLStoreActionStore : MTLStoreActionDontCare;
        }
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
        if (!encoder) strlcpy(failure, "Unable to allocate Metal render target", sizeof(failure));
        else {
            scope->context = context;
            scope->targets = targets;
            scope->encoder = encoder;
            usePipeline(scope, pipeline);
            context->rendering = YES;
            int status = lua_pcall(L, 1, 0, 0);
            context->rendering = NO;
            scope->encoder = nil;
            [encoder endEncoding];
            if (status == LUA_OK && live) {
                context->frameFailed = NO;
                ok = YES;
            } else if (status == LUA_OK) {
                [command commit];
                [command waitUntilCompleted];
                if (command.status == MTLCommandBufferStatusCompleted) {
                    ok = YES;
                } else strlcpy(failure, command.error.localizedDescription.UTF8String ?: "Metal command failed", sizeof(failure));
            }
        }
    }
    if (!live) {
        lua_getiuservalue(L, encoderIndex, 1);
        releasePassBuffers(L);
        lua_pop(L, 1);
    }
    lua_pushnil(L);
    lua_setiuservalue(L, encoderIndex, 1);
    if (failure[0]) return luaL_error(L, "%s", failure);
    if (!ok) return lua_error(L);
    lua_pushvalue(L, result);
    return 1;
}

static int encodeSingle(lua_State *L, Context *context, Pipeline *pipeline, CFTypeRef target, int callback) {
    int handle = lua_gettop(L);
    return encodePass(L, context, pipeline, (PassTargets){1, {target}}, handle, handle, callback, MTLLoadActionClear);
}

static int render(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    NSUInteger width = dimension(L, 2), height = dimension(L, 3);
    luaL_checktype(L, 4, LUA_TFUNCTION);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    if (pipeline->colors.count != 1) return luaL_argerror(L, 1, "render requires one color attachment");
    MetalHandle *output = allocateTexture(L, context, width, height, NULL, pipeline->colors.formats[0],
                                          MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    return encodeSingle(L, context, pipeline, output->object, 4);
}

static int renderInto(lua_State *L) {
    static const char *const actions[] = {"load", "clear", NULL};
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    luaL_checktype(L, 3, LUA_TFUNCTION);
    int action = luaL_checkoption(L, 4, "load", actions);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    BOOL list = lua_istable(L, 2);
    PassTargets targets = {.count = list ? attachmentCount(L, 2) : 1};
    int firstHandle = lua_gettop(L) + 1;
    for (NSUInteger i = 0; i < targets.count; i++) {
        if (list) lua_rawgeti(L, 2, i + 1);
        else lua_pushvalue(L, 2);
        MetalHandle *target = luaL_checkudata(L, -1, TEXTURE);
        checkResourceOwner(L, -1, context);
        targets.textures[i] = target->object;
    }
    return encodePass(L, context, pipeline, targets, firstHandle, 2, 3, action ? MTLLoadActionClear : MTLLoadActionLoad);
}

static int renderDepth(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    MetalHandle *target = luaL_checkudata(L, 2, DEPTH);
    checkResourceOwner(L, 2, context);
    luaL_checktype(L, 3, LUA_TFUNCTION);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    lua_pushvalue(L, 2);
    return encodeSingle(L, context, pipeline, target->object, 3);
}

static int present(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    if (!context->frameCommand) return luaL_error(L, "metal.present requires a live canvas frame");
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    lua_pushnil(L); // No Lua handle to the borrowed drawable.
    encodeSingle(L, context, pipeline, (__bridge CFTypeRef)context->drawableTexture, 2);
    context->presented = YES;
    return 0;
}

id<MTLTexture> lm_texture(lua_State *L, int index) {
    MetalHandle *handle = luaL_testudata(L, index, TEXTURE);
    return handle ? (__bridge id<MTLTexture>)handle->object : nil;
}

static int writeRegion(lua_State *L) {
    MetalHandle *target = luaL_checkudata(L, 1, TEXTURE);
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)target->object;
    lua_Integer x = luaL_checkinteger(L, 2), y = luaL_checkinteger(L, 3);
    NSUInteger width = dimension(L, 4), height = dimension(L, 5);
    luaL_argcheck(L, x >= 0 && (NSUInteger)x < texture.width && width <= texture.width - (NSUInteger)x,
                  2, "region exceeds Metal texture bounds");
    luaL_argcheck(L, y >= 0 && (NSUInteger)y < texture.height && height <= texture.height - (NSUInteger)y,
                  3, "region exceeds Metal texture bounds");
    size_t row = width * bytesPerPixel(texture.pixelFormat), length;
    luaL_checktype(L, 6, LUA_TSTRING);
    const char *pixels = lua_tolstring(L, 6, &length);
    luaL_argcheck(L, length == row * height, 6, texelLengthError(texture.pixelFormat));

    lua_getiuservalue(L, 1, 1);
    Context *context = luaL_checkudata(L, -1, CONTEXT);
    if (context->rendering) return luaL_error(L, "writeRegion must be called between Metal render passes");
    BOOL live = context->frameCommand != nil;
    if (live) checkFramePass(L, context);

    size_t stride = (row + 255) & ~(size_t)255;
    BufferStorage *storage = newBufferStorage(L, lua_gettop(L), stride * height);
    @autoreleasepool {
        id<MTLBuffer> staging = [texture.device newBufferWithLength:stride * height options:MTLResourceStorageModeShared];
        retainBuffer(storage, staging);
    }
    if (!storage->handle.object) return luaL_error(L, "Unable to allocate Metal texture upload buffer");
    __unsafe_unretained id<MTLBuffer> staging = (__bridge id<MTLBuffer>)storage->handle.object;
    for (NSUInteger i = 0; i < height; i++)
        memcpy((char *)staging.contents + i * stride, pixels + i * row, row);

    if (live) {
        lua_createtable(L, 2, 0);
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        lua_pushvalue(L, -2); // Staging storage.
        lua_rawseti(L, -2, 2);
        // Staging allocation can run Lua finalizers. Recheck before reserving the pass.
        checkFramePass(L, context);
        context->framePasses++;
        context->frameFailed = YES;
        pinFrameResources(L, context);
    }
    BOOL copied = NO;
    @autoreleasepool {
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queueFor(context) commandBuffer];
        id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
        if (blit) {
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:stride * height
                      sourceSize:MTLSizeMake(width, height, 1) toTexture:texture destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(x, y, 0)];
            [blit endEncoding];
            if (live) {
                context->frameFailed = NO;
                copied = YES;
            } else {
                [command commit];
                [command waitUntilCompleted];
                copied = command.status == MTLCommandBufferStatusCompleted;
            }
        }
    }
    if (!copied) return luaL_error(L, "Metal texture upload failed");
    return 0;
}

// Copy through a shared staging buffer so private and discrete-GPU textures also work.
static int readPixels(lua_State *L) {
    MetalHandle *handle = luaL_checkudata(L, 1, TEXTURE);
    lua_getiuservalue(L, 1, 1);
    Context *context = luaL_checkudata(L, -1, CONTEXT);
    if (context->frameCommand) return luaL_error(L, "readPixels requires a completed frame");
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    size_t row = texture.width * bytesPerPixel(texture.pixelFormat);
    size_t stride = (row + 255) & ~(size_t)255;
    luaL_Buffer result;
    char *bytes = luaL_buffinitsize(L, &result, row * texture.height);
    BOOL copied = NO;
    @autoreleasepool {
        id<MTLCommandQueue> queue = queueFor(context);
        id<MTLBuffer> staging = [queue.device newBufferWithLength:stride * texture.height
                                                          options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = staging ? [command blitCommandEncoder] : nil;
        if (blit) {
            [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(texture.width, texture.height, 1) toBuffer:staging destinationOffset:0
               destinationBytesPerRow:stride destinationBytesPerImage:stride * texture.height];
            [blit endEncoding];
            [command commit];
            [command waitUntilCompleted];
            if (command.status == MTLCommandBufferStatusCompleted) {
                for (NSUInteger y = 0; y < texture.height; y++)
                    memcpy(bytes + y * row, (const char *)staging.contents + y * stride, row);
                copied = YES;
            }
        }
    }
    if (!copied) return luaL_error(L, "Metal texture readback failed");
    luaL_pushresultsize(&result, row * texture.height);
    return 1;
}

static void metatable(lua_State *L, const char *name, lua_CFunction gc) {
    luaL_newmetatable(L, name);
    lua_pushboolean(L, 0);
    lua_setfield(L, -2, "__metatable");
    if (gc) {
        lua_pushcfunction(L, gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_pop(L, 1);
}

int luaopen_metal(lua_State *L) {
    luaL_checkversion(L);
    metatable(L, CONTEXT, releaseContext);
    metatable(L, BUFFER_STORAGE, releaseHandle);
    metatable(L, INDIRECT_DRAW, NULL);
    metatable(L, BUFFER, NULL);
    luaL_getmetatable(L, BUFFER);
    lua_newtable(L);
    lua_pushcfunction(L, writeBuffer);
    lua_setfield(L, -2, "write");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    metatable(L, PIPELINE, releasePipeline);
    metatable(L, COMPUTE_PIPELINE, releaseHandle);
    metatable(L, INTERSECTION_TABLE, releaseHandle);
    metatable(L, BOX_STRUCTURE, releaseHandle);
    metatable(L, TRIANGLE_STRUCTURE, releaseHandle);
    metatable(L, INSTANCE_STRUCTURE, releaseInstanceScene);
    metatable(L, ACCELERATION_WORK, releaseHandle);
    metatable(L, DEPTH, releaseHandle);
    metatable(L, SAMPLER, releaseHandle);
    metatable(L, TEXTURE, releaseHandle);
    luaL_getmetatable(L, TEXTURE);
    lua_newtable(L);
    lua_pushcfunction(L, readPixels);
    lua_setfield(L, -2, "readPixels");
    lua_pushcfunction(L, writeRegion);
    lua_setfield(L, -2, "writeRegion");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    metatable(L, ENCODER, NULL);
    luaL_getmetatable(L, ENCODER);
    const luaL_Reg methods[] = {
        {"setMeshBytes", setMeshBytes}, {"setMeshBuffer", setMeshBuffer},
        {"setMeshTexture", setMeshTexture}, {"setMeshSamplerState", setMeshSampler}, {"drawMeshThreadgroups", drawMesh},
        {"setRenderPipelineState", setRenderPipelineState},
        {"setViewport", setViewport}, {"setScissorRect", setScissorRect},
        {"setVertexTexture", setVertexTexture}, {"setFragmentTexture", setFragmentTexture},
        {"setVertexSamplerState", setVertexSampler}, {"setFragmentSamplerState", setFragmentSampler},
        {"setVertexBuffer", setVertexBuffer}, {"setFragmentBuffer", setFragmentBuffer},
        {"setVertexBytes", setVertexBytes}, {"setFragmentBytes", setFragmentBytes},
        {"drawPrimitivesIndirect", drawIndirect}, {"drawPrimitives", draw}, {"drawIndexedPrimitives", drawIndexed}, {NULL, NULL}
    };
    luaL_newlib(L, methods);
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    lua_newtable(L);
    Context *context = lua_newuserdatauv(L, sizeof(Context), 1);
    memset(context, 0, sizeof(*context));
    luaL_setmetatable(L, CONTEXT);
    lua_newtable(L);
    lua_newtable(L);
    lua_pushliteral(L, "v");
    lua_setfield(L, -2, "__mode");
    lua_setmetatable(L, -2);
    lua_setiuservalue(L, -2, 1);
    lua_pushvalue(L, -1);
    lua_rawsetp(L, LUA_REGISTRYINDEX, &contextKey);
    const luaL_Reg functions[] = {
        {"supportsRaytracing", supportsRaytracing}, {"makeTriangleAccelerationStructure", makeTriangleAccelerationStructure},
        {"makeBoundingBoxAccelerationStructure", makeBoundingBoxAccelerationStructure},
        {"makeInstanceAccelerationStructure", makeInstanceAccelerationStructure}, {"refitInstances", refitInstances}, {"refitTriangles", refitTriangles},
        {"supportsMeshShaders", supportsMesh}, {"makeMeshPipelineState", makeMeshPipeline},
        {"makeIndirectDraw", makeIndirectDraw}, {"updateIndirectDraw", updateIndirectDraw},
        {"compute2D", compute2D}, {"makeComputeTexture", makeComputeTexture},
        {"makeComputePipelineState", makeComputePipeline}, {"compute", compute}, {"makeComputeBuffer", makeComputeBuffer},
        {"makeBuffer", makeBuffer}, {"makeRenderPipelineState", makeRenderPipeline}, {"makeTexture", makeTexture},
        {"makeRenderTexture", makeRenderTexture},
        {"makeDepthPipelineState", makeDepthPipeline}, {"makeDepthTexture", makeDepthTexture}, {"renderDepth", renderDepth},
        {"makeSamplerState", makeSampler}, {"render", render}, {"renderInto", renderInto}, {"present", present}, {NULL, NULL}
    };
    luaL_setfuncs(L, functions, 1);
    return 1;
}
