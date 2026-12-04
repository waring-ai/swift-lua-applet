#import "LuaMetal.h"
#import "lauxlib.h"

// The host links one Lua VM. All handles and quotas belong to that VM.
#define PIPELINE "lua-metal.pipeline"
#define BUFFER "lua-metal.buffer"
#define TEXTURE "lua-metal.texture"
#define SAMPLER "lua-metal.sampler"
#define ENCODER "lua-metal.encoder"
#define CONTEXT "lua-metal.context"
enum { SlotCount = 8, MaxBytes = 4096, TextureBudget = 32 << 20 };

typedef struct {
    CFTypeRef object;
    size_t cost;
    size_t *usage;
} MetalHandle;

typedef struct {
    NSUInteger buffers[SlotCount];
    BOOL textures[SlotCount], samplers[SlotCount];
} StageBindings;

typedef struct {
    MetalHandle handle;
    StageBindings vertex, fragment;
} Pipeline;

typedef struct {
    __unsafe_unretained id<MTLRenderCommandEncoder> encoder;
    CFTypeRef target;
    Pipeline *pipeline;
    NSUInteger commands;
    StageBindings vertex, fragment;
    NSUInteger draws, vertices, uploadedBytes;
} Encoding;

typedef struct {
    CFTypeRef queue;
    size_t textureBytes, bufferBytes, pipelines, samplers;
    BOOL rendering;
    __unsafe_unretained id<MTLCommandBuffer> frameCommand;
    __unsafe_unretained id<MTLTexture> drawableTexture;
    NSUInteger framePasses;
    BOOL frameFailed, presented;
} Context;

static int releaseHandle(lua_State *L) {
    MetalHandle *handle = lua_touserdata(L, 1);
    if (handle->object) {
        CFRelease(handle->object);
        *handle->usage -= handle->cost;
        handle->object = NULL;
    }
    return 0;
}

static int releaseContext(lua_State *L) {
    Context *context = lua_touserdata(L, 1);
    if (context->queue) CFRelease(context->queue);
    return 0;
}

static void *newHandle(lua_State *L, const char *type, size_t size) {
    void *handle = lua_newuserdatauv(L, size, 1);
    memset(handle, 0, size);
    luaL_setmetatable(L, type);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_setiuservalue(L, -2, 1);
    return handle;
}

static id<MTLCommandQueue> queueFor(Context *context) {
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
                if (texture.textureType != MTLTextureType2D || texture.isDepthTexture || texture.arrayLength != 1 ||
                    (texture.textureDataType != MTLDataTypeFloat && texture.textureDataType != MTLDataTypeHalf)) return NO;
                stage->textures[slot] = YES;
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

static int makePipeline(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t length;
    const char *bytes = luaL_checklstring(L, 1, &length);
    const char *vertex = luaL_checkstring(L, 2);
    const char *fragment = luaL_checkstring(L, 3);
    luaL_argcheck(L, length && length <= 65536, 1, "expected 1 to 65536 bytes of Metal source");
    static const char *const blends[] = {"replace", "alpha", "premultipliedAlpha", NULL};
    int blend = luaL_checkoption(L, 4, "replace", blends);
    if (context->pipelines >= 32) lua_gc(L, LUA_GCCOLLECT);
    if (context->pipelines >= 32) return luaL_error(L, "Metal pipeline limit reached");
    char failure[2048] = {0};
    Pipeline *pipeline = newHandle(L, PIPELINE, sizeof(Pipeline));
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        NSString *source = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        NSString *vertexName = [NSString stringWithUTF8String:vertex];
        NSString *fragmentName = [NSString stringWithUTF8String:fragment];
        if (!device || !source || !vertexName || !fragmentName) {
            strlcpy(failure, "Metal unavailable or shader source/name is invalid UTF-8", sizeof(failure));
        } else {
            NSError *error = nil;
            id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
            MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
            desc.vertexFunction = [library newFunctionWithName:vertexName];
            desc.fragmentFunction = [library newFunctionWithName:fragmentName];
            MTLRenderPipelineColorAttachmentDescriptor *color = desc.colorAttachments[0];
            color.pixelFormat = MTLPixelFormatBGRA8Unorm;
            if (blend) {
                color.blendingEnabled = YES;
                color.sourceRGBBlendFactor = blend == 1 ? MTLBlendFactorSourceAlpha : MTLBlendFactorOne;
                color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                color.sourceAlphaBlendFactor = MTLBlendFactorOne;
                color.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            }
            MTLRenderPipelineReflection *reflection = nil;
            id<MTLRenderPipelineState> state = nil;
            if (desc.vertexFunction && desc.fragmentFunction &&
                desc.vertexFunction.functionType == MTLFunctionTypeVertex &&
                desc.fragmentFunction.functionType == MTLFunctionTypeFragment) {
                state = [device newRenderPipelineStateWithDescriptor:desc options:MTLPipelineOptionBindingInfo
                                                          reflection:&reflection error:&error];
            }
            if (!state) strlcpy(failure, error.localizedDescription.UTF8String ?: "Invalid Metal entry points", sizeof(failure));
            else if (!reflection || !bindings(reflection.vertexBindings, &pipeline->vertex) ||
                     !bindings(reflection.fragmentBindings, &pipeline->fragment)) {
                strlcpy(failure, "Shaders accept fixed-size read-only buffers, color texture2d inputs and samplers at slots 0 through 7", sizeof(failure));
            } else {
                pipeline->handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)state), 1, &context->pipelines };
                context->pipelines++;
            }
        }
    }
    return pipeline->handle.object ? 1 : luaL_error(L, "%s", failure);
}

static Encoding *active(lua_State *L) {
    Encoding *scope = luaL_checkudata(L, 1, ENCODER);
    if (!scope->encoder) luaL_error(L, "Metal render encoder has ended");
    if (++scope->commands > 4096) luaL_error(L, "Metal encoder command limit reached");
    return scope;
}

static int setBytes(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    size_t count;
    const char *bytes = luaL_checklstring(L, 3, &count);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, count && count <= MaxBytes, 3, "expected 1 through 4096 packed bytes");
    if (scope->uploadedBytes + count > (1 << 20)) return luaL_error(L, "Metal pass upload limit reached");
    scope->uploadedBytes += count;
    if (vertex) {
        [scope->encoder setVertexBytes:bytes length:count atIndex:slot];
        scope->vertex.buffers[slot] = count;
    } else {
        [scope->encoder setFragmentBytes:bytes length:count atIndex:slot];
        scope->fragment.buffers[slot] = count;
    }
    return 0;
}

static int makeBuffer(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    size_t count;
    const char *bytes = luaL_checklstring(L, 1, &count);
    luaL_argcheck(L, count && count <= (4 << 20), 1, "expected 1 byte through 4 MiB");
    size_t cost = (count + 4095) & ~(size_t)4095;
    if (context->bufferBytes + cost > TextureBudget) lua_gc(L, LUA_GCCOLLECT);
    if (context->bufferBytes + cost > TextureBudget) return luaL_error(L, "Metal buffer limit reached");
    MetalHandle *handle = newHandle(L, BUFFER, sizeof(MetalHandle));
    @autoreleasepool {
        id<MTLBuffer> buffer = [queueFor(context).device newBufferWithBytes:bytes length:count
                                                                    options:MTLResourceStorageModeShared];
        if (buffer) {
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)buffer), cost, &context->bufferBytes };
            context->bufferBytes += cost;
        }
    }
    return handle->object ? 1 : luaL_error(L, "Unable to allocate Metal buffer");
}

// Keep encoded resources charged to the Lua state until the command finishes.
static void pinResource(lua_State *L) {
    lua_getiuservalue(L, 1, 1);
    lua_pushvalue(L, 3);
    lua_pushboolean(L, 1);
    lua_rawset(L, -3);
    lua_pop(L, 1);
}

static int setBuffer(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_checkudata(L, 3, BUFFER);
    lua_Integer offset = luaL_optinteger(L, 4, 0);
    id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)handle->object;
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, offset >= 0 && (NSUInteger)offset < buffer.length && offset % 256 == 0,
                  4, "offset must be inside the buffer and aligned to 256 bytes");
    pinResource(L);
    if (vertex) {
        [scope->encoder setVertexBuffer:buffer offset:offset atIndex:slot];
        scope->vertex.buffers[slot] = buffer.length - offset;
    } else {
        [scope->encoder setFragmentBuffer:buffer offset:offset atIndex:slot];
        scope->fragment.buffers[slot] = buffer.length - offset;
    }
    return 0;
}

static int setVertexBuffer(lua_State *L) { return setBuffer(L, YES); }
static int setFragmentBuffer(lua_State *L) { return setBuffer(L, NO); }

static int setVertexBytes(lua_State *L) { return setBytes(L, YES); }
static int setFragmentBytes(lua_State *L) { return setBytes(L, NO); }

static int makeSampler(lua_State *L) {
    static const char *const filters[] = {"nearest", "linear", NULL};
    static const char *const addresses[] = {"clampToEdge", "repeat", "mirrorRepeat", NULL};
    static const MTLSamplerAddressMode modes[] = {
        MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat
    };
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    int filter = luaL_checkoption(L, 1, "nearest", filters);
    int address = luaL_checkoption(L, 2, "clampToEdge", addresses);
    if (context->samplers >= 32) lua_gc(L, LUA_GCCOLLECT);
    if (context->samplers >= 32) return luaL_error(L, "Metal sampler limit reached");
    MetalHandle *handle = newHandle(L, SAMPLER, sizeof(MetalHandle));
    @autoreleasepool {
        MTLSamplerDescriptor *desc = [MTLSamplerDescriptor new];
        desc.minFilter = desc.magFilter = filter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        desc.sAddressMode = desc.tAddressMode = modes[address];
        id<MTLSamplerState> sampler = [queueFor(context).device newSamplerStateWithDescriptor:desc];
        if (sampler) {
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)sampler), 1, &context->samplers };
            context->samplers++;
        }
    }
    return handle->object ? 1 : luaL_error(L, "Unable to allocate Metal sampler");
}

static int bindTexture(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_checkudata(L, 3, TEXTURE);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    luaL_argcheck(L, handle->object != scope->target, 3, "cannot sample the active render target");
    pinResource(L);
    id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    if (vertex) {
        [scope->encoder setVertexTexture:texture atIndex:slot];
        scope->vertex.textures[slot] = YES;
    } else {
        [scope->encoder setFragmentTexture:texture atIndex:slot];
        scope->fragment.textures[slot] = YES;
    }
    return 0;
}

static int bindSampler(lua_State *L, BOOL vertex) {
    Encoding *scope = active(L);
    lua_Integer slot = luaL_checkinteger(L, 2);
    MetalHandle *handle = luaL_checkudata(L, 3, SAMPLER);
    luaL_argcheck(L, slot >= 0 && slot < SlotCount, 2, "slot must be 0 through 7");
    pinResource(L);
    id<MTLSamplerState> sampler = (__bridge id<MTLSamplerState>)handle->object;
    if (vertex) {
        [scope->encoder setVertexSamplerState:sampler atIndex:slot];
        scope->vertex.samplers[slot] = YES;
    } else {
        [scope->encoder setFragmentSamplerState:sampler atIndex:slot];
        scope->fragment.samplers[slot] = YES;
    }
    return 0;
}

static int setVertexTexture(lua_State *L) { return bindTexture(L, YES); }
static int setFragmentTexture(lua_State *L) { return bindTexture(L, NO); }
static int setVertexSampler(lua_State *L) { return bindSampler(L, YES); }
static int setFragmentSampler(lua_State *L) { return bindSampler(L, NO); }

static int draw(lua_State *L) {
    static const char *const modes[] = {"point", "line", "lineStrip", "triangle", "triangleStrip", NULL};
    static const MTLPrimitiveType types[] = { MTLPrimitiveTypePoint, MTLPrimitiveTypeLine, MTLPrimitiveTypeLineStrip,
                                              MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip };
    Encoding *scope = active(L);
    int mode = luaL_checkoption(L, 2, NULL, modes);
    lua_Integer start = luaL_checkinteger(L, 3), count = luaL_checkinteger(L, 4);
    luaL_argcheck(L, start >= 0 && start <= 65535, 3, "invalid vertex start");
    luaL_argcheck(L, count > 0 && count <= 65535, 4, "invalid vertex count");
    if (scope->draws >= 256 || scope->vertices + count > 262144) return luaL_error(L, "Metal draw limit reached");
    for (int i = 0; i < SlotCount; i++) {
        if (scope->vertex.buffers[i] < scope->pipeline->vertex.buffers[i] ||
            scope->fragment.buffers[i] < scope->pipeline->fragment.buffers[i])
            return luaL_error(L, "missing or short Metal shader buffer at slot %d", i);
        if ((scope->pipeline->vertex.textures[i] && !scope->vertex.textures[i]) ||
            (scope->pipeline->fragment.textures[i] && !scope->fragment.textures[i]))
            return luaL_error(L, "missing Metal shader texture at slot %d", i);
        if ((scope->pipeline->vertex.samplers[i] && !scope->vertex.samplers[i]) ||
            (scope->pipeline->fragment.samplers[i] && !scope->fragment.samplers[i]))
            return luaL_error(L, "missing Metal shader sampler at slot %d", i);
    }
    scope->draws++;
    scope->vertices += count;
    [scope->encoder drawPrimitives:types[mode] vertexStart:start vertexCount:count];
    return 0;
}

static NSUInteger dimension(lua_State *L, int index) {
    lua_Integer value = luaL_checkinteger(L, index);
    luaL_argcheck(L, value > 0 && value <= 2048, index, "texture dimension must be 1 through 2048");
    return (NSUInteger)value;
}

// Push the texture and reserve its budget before Lua can run the encoding callback.
static MetalHandle *allocateTexture(lua_State *L, Context *context, NSUInteger width, NSUInteger height,
                                    const char *pixels) {
    size_t cost = MAX(4096, ((width * 4 + 255) & ~(size_t)255) * height);
    if (context->textureBytes + cost > TextureBudget) lua_gc(L, LUA_GCCOLLECT);
    if (context->textureBytes + cost > TextureBudget) luaL_error(L, "Metal texture limit reached");
    MetalHandle *handle = newHandle(L, TEXTURE, sizeof(MetalHandle));
    @autoreleasepool {
        id<MTLDevice> device = queueFor(context).device;
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                        width:width height:height mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        if (pixels) desc.storageMode = device.hasUnifiedMemory ? MTLStorageModeShared : MTLStorageModeManaged;
        id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
        if (texture) {
            if (pixels) [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0
                                     withBytes:pixels bytesPerRow:width * 4];
            *handle = (MetalHandle){ CFRetain((__bridge CFTypeRef)texture), cost, &context->textureBytes };
            context->textureBytes += cost;
        }
    }
    if (!handle->object) luaL_error(L, "Unable to allocate Metal texture");
    return handle;
}

static int makeTexture(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    NSUInteger width = dimension(L, 1), height = dimension(L, 2);
    size_t length;
    luaL_checktype(L, 3, LUA_TSTRING);
    const char *pixels = lua_tolstring(L, 3, &length);
    luaL_argcheck(L, length == width * height * 4, 3, "expected width * height * 4 tightly packed BGRA bytes");
    allocateTexture(L, context, width, height, pixels);
    return 1;
}

// Host entry points run on the interpreter thread, outside a Lua call.
static char contextKey;

static Context *installedContext(lua_State *L) {
    lua_rawgetp(L, LUA_REGISTRYINDEX, &contextKey);
    Context *context = lua_touserdata(L, -1);
    lua_pop(L, 1);
    return context;
}

id<MTLCommandBuffer> lm_begin_frame(lua_State *L, id<MTLTexture> target) {
    if (!lua_checkstack(L, 4)) return nil;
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
    lua_pushnil(L);
    lua_rawsetp(L, LUA_REGISTRYINDEX, (__bridge const void *)command);
}

// The destination userdata is on top and remains the result on success.
static int encodePass(lua_State *L, Context *context, Pipeline *pipeline, CFTypeRef destination,
                      int callback, MTLLoadAction loadAction) {
    BOOL live = context->frameCommand != nil;
    if (live) {
        if (context->frameFailed || context->presented) return luaL_error(L, "Metal frame has already ended");
        if (++context->framePasses > 16) return luaL_error(L, "Metal frame pass limit reached");
        // Even if Lua catches an encoder error, a partially encoded frame must never be submitted.
        context->frameFailed = YES;
    }
    Encoding *scope = lua_newuserdatauv(L, sizeof(Encoding), 1);
    memset(scope, 0, sizeof(*scope));
    int encoderIndex = lua_gettop(L);
    luaL_setmetatable(L, ENCODER);
    lua_newtable(L);
    if (live) {
        // Keep the pipeline, destination and all bound resources charged through GPU completion.
        lua_pushvalue(L, 1);
        lua_rawseti(L, -2, 1);
        lua_pushvalue(L, encoderIndex - 1);
        lua_rawseti(L, -2, 2);
        const void *frameKey = (__bridge const void *)context->frameCommand;
        if (context->framePasses == 1) {
            // Allocate Lua storage only inside the protected script call.
            lua_newtable(L);
            lua_pushvalue(L, -1);
            lua_rawsetp(L, LUA_REGISTRYINDEX, frameKey);
        } else {
            lua_rawgetp(L, LUA_REGISTRYINDEX, frameKey);
        }
        lua_pushvalue(L, -2);
        lua_rawseti(L, -2, context->framePasses);
        lua_pop(L, 1);
    }
    lua_setiuservalue(L, -2, 1);
    lua_pushvalue(L, callback);
    lua_pushvalue(L, -2);
    BOOL ok = NO;
    char failure[2048] = {0};
    @autoreleasepool {
        id<MTLCommandQueue> queue = queueFor(context);
        id<MTLTexture> texture = (__bridge id<MTLTexture>)destination;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = texture;
        pass.colorAttachments[0].loadAction = loadAction;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> command = live ? context->frameCommand : [queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
        if (!encoder) strlcpy(failure, "Unable to allocate Metal render target", sizeof(failure));
        else {
            [encoder setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)pipeline->handle.object];
            scope->target = destination;
            scope->pipeline = pipeline;
            scope->encoder = encoder;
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
    lua_pushnil(L);
    lua_setiuservalue(L, encoderIndex, 1);
    if (failure[0]) return luaL_error(L, "%s", failure);
    if (!ok) return lua_error(L);
    lua_pop(L, 1); // Encoder. The result texture is now on top.
    return 1;
}

static int render(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    NSUInteger width = dimension(L, 2), height = dimension(L, 3);
    luaL_checktype(L, 4, LUA_TFUNCTION);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    MetalHandle *output = allocateTexture(L, context, width, height, NULL);
    return encodePass(L, context, pipeline, output->object, 4, MTLLoadActionClear);
}

static int renderInto(lua_State *L) {
    static const char *const actions[] = {"load", "clear", NULL};
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    MetalHandle *target = luaL_checkudata(L, 2, TEXTURE);
    luaL_checktype(L, 3, LUA_TFUNCTION);
    int action = luaL_checkoption(L, 4, "load", actions);
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    lua_pushvalue(L, 2);
    return encodePass(L, context, pipeline, target->object, 3, action ? MTLLoadActionClear : MTLLoadActionLoad);
}

static int present(lua_State *L) {
    Context *context = lua_touserdata(L, lua_upvalueindex(1));
    Pipeline *pipeline = luaL_checkudata(L, 1, PIPELINE);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    if (!context->frameCommand) return luaL_error(L, "metal.present requires a live canvas frame");
    if (context->rendering) return luaL_error(L, "nested Metal passes are unavailable");
    lua_pushnil(L); // No Lua handle to the borrowed drawable.
    encodePass(L, context, pipeline, (__bridge CFTypeRef)context->drawableTexture, 2, MTLLoadActionClear);
    context->presented = YES;
    return 0;
}

id<MTLTexture> lm_texture(lua_State *L, int index) {
    MetalHandle *handle = luaL_testudata(L, index, TEXTURE);
    return handle ? (__bridge id<MTLTexture>)handle->object : nil;
}

// Copy through a shared staging buffer so private and discrete-GPU textures also work.
static int readPixels(lua_State *L) {
    MetalHandle *handle = luaL_checkudata(L, 1, TEXTURE);
    lua_getiuservalue(L, 1, 1);
    Context *context = luaL_checkudata(L, -1, CONTEXT);
    if (context->frameCommand) return luaL_error(L, "readPixels requires a completed frame");
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    size_t row = texture.width * 4;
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
    metatable(L, BUFFER, releaseHandle);
    metatable(L, PIPELINE, releaseHandle);
    metatable(L, SAMPLER, releaseHandle);
    metatable(L, TEXTURE, releaseHandle);
    luaL_getmetatable(L, TEXTURE);
    lua_newtable(L);
    lua_pushcfunction(L, readPixels);
    lua_setfield(L, -2, "readPixels");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    metatable(L, ENCODER, NULL);
    luaL_getmetatable(L, ENCODER);
    const luaL_Reg methods[] = {
        {"setVertexTexture", setVertexTexture}, {"setFragmentTexture", setFragmentTexture},
        {"setVertexSamplerState", setVertexSampler}, {"setFragmentSamplerState", setFragmentSampler},
        {"setVertexBuffer", setVertexBuffer}, {"setFragmentBuffer", setFragmentBuffer},
        {"setVertexBytes", setVertexBytes}, {"setFragmentBytes", setFragmentBytes}, {"drawPrimitives", draw}, {NULL, NULL}
    };
    luaL_newlib(L, methods);
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
    lua_newtable(L);
    Context *context = lua_newuserdatauv(L, sizeof(Context), 0);
    memset(context, 0, sizeof(*context));
    luaL_setmetatable(L, CONTEXT);
    lua_pushvalue(L, -1);
    lua_rawsetp(L, LUA_REGISTRYINDEX, &contextKey);
    const luaL_Reg functions[] = {
        {"makeBuffer", makeBuffer}, {"makeRenderPipelineState", makePipeline}, {"makeTexture", makeTexture},
        {"makeSamplerState", makeSampler}, {"render", render}, {"renderInto", renderInto}, {"present", present}, {NULL, NULL}
    };
    luaL_setfuncs(L, functions, 1);
    return 1;
}
