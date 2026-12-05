#import "LuaMetalInternal.h"

#define COMMAND_QUEUE "lua-metal.command-queue"
#define COMMAND_BUFFER "lua-metal.command-buffer"
#define BLIT_ENCODER "lua-metal.blit-encoder"
#define FENCE "lua-metal.fence"
#define FENCE_VERSION "lua-metal.fence-version"
#define SHARED_EVENT "lua-metal.shared-event"

enum { MaxCommandQueues = 4, MaxCommandBuffers = 16, MaxSyncObjects = 32, MaxBlitOperations = 64 };

@interface LuaMetalSubmission : NSObject
@property (nonatomic, strong) id<MTLCommandBuffer> command;
@property (nonatomic, strong) dispatch_group_t completion;
@property (atomic, copy) NSString *dependencyError;
@end

@implementation LuaMetalSubmission
@end

typedef struct {
    CFTypeRef object;
    Context *context;
    size_t *usage;
} CommandObject;

typedef struct {
    CommandObject native;
    CFTypeRef lastSubmission;
} CommandQueue;

typedef struct {
    CommandObject native;
    CFTypeRef producer;
    uint64_t scheduledValue;
} SharedEvent;

typedef struct {
    CommandObject native;
    CFTypeRef submission;
    CFMutableArrayRef dependencies;
    uint64_t generation;
    NSUInteger passes;
    NSUInteger computeThreads;
    BOOL borrowed, failed, submitted;
} CommandBuffer;

typedef struct {
    __unsafe_unretained id<MTLBlitCommandEncoder> encoder;
    Context *context;
    NSUInteger operations;
} BlitScope;

static char fenceKey, eventKey;

static BOOL finished(LuaMetalSubmission *submission) {
    return dispatch_group_wait(submission.completion, DISPATCH_TIME_NOW) == 0;
}

void drainMetalCommands(lua_State *L, Context *context) {
    for (NSUInteger i = 0; i < MaxPendingCommands; i++) {
        CFTypeRef pending = context->pendingCommands[i];
        if (!pending || !finished((__bridge LuaMetalSubmission *)pending)) continue;
        context->pendingCommands[i] = NULL;
        lm_release_frame(L, [(__bridge LuaMetalSubmission *)pending command]);
        CFRelease(pending);
    }
}

void releaseMetalCommands(Context *context) {
    for (NSUInteger i = 0; i < MaxPendingCommands; i++) {
        if (context->pendingCommands[i]) CFRelease(context->pendingCommands[i]);
    }
}

static int releaseObject(lua_State *L) {
    CommandObject *object = lua_touserdata(L, 1);
    if (object->object) {
        CFRelease(object->object);
        object->object = NULL;
    }
    if (object->usage) {
        --*object->usage;
        object->usage = NULL;
    }
    return 0;
}

static int releaseCommand(lua_State *L) {
    CommandBuffer *command = lua_touserdata(L, 1);
    if (command->native.object && !command->submitted)
        lm_release_frame(L, (__bridge id<MTLCommandBuffer>)command->native.object);
    if (command->submission) {
        CFRelease(command->submission);
        command->submission = NULL;
    }
    if (command->dependencies) {
        CFRelease(command->dependencies);
        command->dependencies = NULL;
    }
    return releaseObject(L);
}

static int releaseQueue(lua_State *L) {
    CommandQueue *queue = lua_touserdata(L, 1);
    if (queue->lastSubmission) {
        CFRelease(queue->lastSubmission);
        queue->lastSubmission = NULL;
    }
    return releaseObject(L);
}

static int releaseEvent(lua_State *L) {
    SharedEvent *event = lua_touserdata(L, 1);
    if (event->producer) {
        CFRelease(event->producer);
        event->producer = NULL;
    }
    return releaseObject(L);
}

static CommandObject *allocateObject(
    lua_State *L, const char *type, size_t size, int owner, size_t *usage, size_t limit
) {
    owner = lua_absindex(L, owner);
    CommandObject *object = lua_newuserdatauv(L, size, 2);
    memset(object, 0, size);
    luaL_setmetatable(L, type);
    lua_pushvalue(L, owner);
    lua_setiuservalue(L, -2, 1);
    object->context = lua_touserdata(L, owner);
    if (usage) {
        if (*usage >= limit) lua_gc(L, LUA_GCCOLLECT);
        if (*usage >= limit) luaL_error(L, "Metal command or synchronization object limit reached");
        object->usage = usage;
        ++*usage;
    }
    return object;
}

static void requireOutsideRecording(lua_State *L, Context *context) {
    if (context->frameCommand || context->rendering)
        luaL_error(L, "operation requires being outside a Metal recording scope");
}

static int newQueue(lua_State *L) {
    int owner = lua_upvalueindex(1);
    Context *context = lua_touserdata(L, owner);
    requireOutsideRecording(L, context);
    drainMetalCommands(L, context);
    CommandObject *queue = allocateObject(L, COMMAND_QUEUE, sizeof(CommandQueue), owner,
                                         &context->commandQueues, MaxCommandQueues);
    @autoreleasepool {
        id<MTLCommandQueue> native = [queueFor(context).device newCommandQueueWithMaxCommandBufferCount:
                                     MaxCommandBuffers + MaxPendingCommands + 1];
        if (native) queue->object = CFRetain((__bridge CFTypeRef)native);
    }
    if (!queue->object) return luaL_error(L, "Unable to allocate Metal command queue");
    return 1;
}

static int newCommand(lua_State *L) {
    CommandObject *queue = luaL_checkudata(L, 1, COMMAND_QUEUE);
    Context *context = queue->context;
    requireOutsideRecording(L, context);
    drainMetalCommands(L, context);
    lua_getiuservalue(L, 1, 1);
    CommandBuffer *command = (CommandBuffer *)allocateObject(
        L, COMMAND_BUFFER, sizeof(CommandBuffer), -1, &context->commandBuffers, MaxCommandBuffers
    );
    command->generation = ++context->nextCommandGeneration;
    lua_pushvalue(L, 1);
    lua_setiuservalue(L, -2, 2);
    @autoreleasepool {
        id<MTLCommandBuffer> native = [(__bridge id<MTLCommandQueue>)queue->object commandBuffer];
        if (native) command->native.object = CFRetain((__bridge CFTypeRef)native);
    }
    if (!command->native.object) return luaL_error(L, "Unable to allocate Metal command buffer");
    return 1;
}

static int borrowFrame(lua_State *L) {
    int owner = lua_upvalueindex(1);
    Context *context = lua_touserdata(L, owner);
    if (!context->drawableTexture) return luaL_error(L, "operation requires a live Metal frame");
    CommandBuffer *command = (CommandBuffer *)allocateObject(L, COMMAND_BUFFER, sizeof(CommandBuffer), owner,
                                                           &context->commandBuffers, MaxCommandBuffers);
    command->borrowed = YES;
    command->generation = context->frameGeneration;
    return 1;
}

static int encode(lua_State *L) {
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    Context *context = command->native.context;
    requireOutsideRecording(L, context);
    if (command->borrowed || command->failed || command->submitted || !command->native.object)
        return luaL_error(L, "expected an open Lua-owned command buffer");
    lua_pushvalue(L, 2);
    lua_pushvalue(L, 1);
    context->frameCommand = (__bridge id<MTLCommandBuffer>)command->native.object;
    context->frameGeneration = command->generation;
    context->recordingOwnedCommand = command;
    context->framePasses = command->passes;
    context->frameComputeThreads = command->computeThreads;
    context->frameFailed = NO;
    context->presented = NO;
    int status = lua_pcall(L, 1, 0, 0);
    command->passes = context->framePasses;
    command->computeThreads = context->frameComputeThreads;
    command->failed = status != LUA_OK || context->frameFailed;
    context->frameCommand = nil;
    context->recordingOwnedCommand = NULL;
    context->frameFailed = NO;
    if (command->failed) {
        lm_release_frame(L, (__bridge id<MTLCommandBuffer>)command->native.object);
        CFRelease(command->native.object);
        command->native.object = NULL;
    }
    if (status != LUA_OK) return lua_error(L);
    if (command->failed) return luaL_error(L, "Metal command recording failed");
    return 0;
}

static int discard(lua_State *L) {
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    requireOutsideRecording(L, command->native.context);
    if (command->borrowed || command->submitted)
        return luaL_error(L, "only an unsubmitted Lua-owned command buffer can be discarded");
    return releaseCommand(L);
}

static int pushCommandMap(lua_State *L, Context *context, const void *mapKey);

static void addDependency(CommandBuffer *command, CFTypeRef submission) {
    if (!command->dependencies)
        command->dependencies = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFRange range = CFRangeMake(0, CFArrayGetCount(command->dependencies));
    if (!CFArrayContainsValue(command->dependencies, range, submission))
        CFArrayAppendValue(command->dependencies, submission);
}

static void publishSignals(lua_State *L, CommandBuffer *command, CFTypeRef submission) {
    lua_rawgetp(L, LUA_REGISTRYINDEX, command->native.object);
    if (lua_istable(L, -1)) {
        lua_rawgetp(L, -1, &eventKey);
        if (lua_istable(L, -1)) {
            lua_pushnil(L);
            while (lua_next(L, -2)) {
                SharedEvent *event = lua_touserdata(L, -2);
                uint64_t value = (uint64_t)lua_tointeger(L, -1);
                if (value) {
                    if (event->producer) CFRelease(event->producer);
                    event->producer = CFRetain(submission);
                    event->scheduledValue = value;
                }
                lua_pop(L, 1);
            }
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
}

static void checkSignals(lua_State *L, CommandBuffer *command) {
    lua_rawgetp(L, LUA_REGISTRYINDEX, command->native.object);
    if (lua_istable(L, -1)) {
        lua_rawgetp(L, -1, &eventKey);
        if (lua_istable(L, -1)) {
            lua_pushnil(L);
            while (lua_next(L, -2)) {
                SharedEvent *event = lua_touserdata(L, -2);
                uint64_t value = (uint64_t)lua_tointeger(L, -1);
                if (value && value <= [(__bridge id<MTLSharedEvent>)event->native.object signaledValue])
                    luaL_error(L, "event signal must increase the signaled timeline");
                if (value && event->producer) {
                    __unsafe_unretained LuaMetalSubmission *producer = (__bridge LuaMetalSubmission *)event->producer;
                    if (!finished(producer)) {
                        if (value <= event->scheduledValue)
                            luaL_error(L, "event signal must increase the submitted timeline");
                        addDependency(command, event->producer);
                    }
                }
                lua_pop(L, 1);
            }
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
}

static NSArray *retainSynchronizationObjects(lua_State *L, CommandBuffer *command) {
    NSMutableArray *objects = [NSMutableArray array];
    lua_rawgetp(L, LUA_REGISTRYINDEX, command->native.object);
    if (lua_istable(L, -1)) {
        const void *const keys[] = {&fenceKey, &eventKey};
        for (NSUInteger i = 0; i < 2; i++) {
            lua_rawgetp(L, -1, keys[i]);
            if (lua_istable(L, -1)) {
                lua_pushnil(L);
                while (lua_next(L, -2)) {
                    CommandObject *resource = lua_touserdata(L, keys[i] == &fenceKey ? -1 : -2);
                    [objects addObject:(__bridge id)resource->object];
                    lua_pop(L, 1);
                }
            }
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    return objects;
}

static void submitWhenReady(LuaMetalSubmission *submission, NSArray<LuaMetalSubmission *> *dependencies,
                            LuaMetalSubmission *queuePredecessor, NSArray *synchronizationObjects) {
    dispatch_block_t start = ^{
        for (LuaMetalSubmission *dependency in dependencies) {
            if (dependency.command.status != MTLCommandBufferStatusCompleted) {
                submission.dependencyError = @"Metal shared event producer did not complete successfully";
                dispatch_group_leave(submission.completion);
                return;
            }
        }
        dispatch_group_t completion = submission.completion;
        [submission.command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            // These native objects must outlive a Lua state closed while a submission is pending.
            (void)synchronizationObjects;
            dispatch_group_leave(completion);
        }];
        [submission.command commit];
    };
    dispatch_group_t ready = dispatch_group_create();
    dispatch_queue_t service = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    for (LuaMetalSubmission *dependency in dependencies) {
        if (finished(dependency)) continue;
        dispatch_group_enter(ready);
        dispatch_group_notify(dependency.completion, service, ^{ dispatch_group_leave(ready); });
    }
    // Preserve call order on this Metal queue even when dependencies delay a previous commit.
    if (queuePredecessor && !finished(queuePredecessor) &&
        queuePredecessor.command.status < MTLCommandBufferStatusCommitted) {
        dispatch_group_enter(ready);
        dispatch_group_notify(queuePredecessor.completion, service, ^{ dispatch_group_leave(ready); });
    }
    if (dispatch_group_wait(ready, DISPATCH_TIME_NOW) == 0) start();
    else dispatch_group_notify(ready, service, start);
}

static int commit(lua_State *L) {
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    Context *context = command->native.context;
    requireOutsideRecording(L, context);
    if (command->borrowed || command->failed || command->submitted || !command->native.object)
        return luaL_error(L, "expected an open Lua-owned command buffer");
    drainMetalCommands(L, context);
    NSUInteger slot = 0;
    while (slot < MaxPendingCommands && context->pendingCommands[slot]) slot++;
    if (slot == MaxPendingCommands) return luaL_error(L, "Metal in-flight command limit reached");
    checkSignals(L, command);
    lua_getiuservalue(L, 1, 2);
    CommandQueue *queue = lua_touserdata(L, -1);
    @autoreleasepool {
        LuaMetalSubmission *submission = [LuaMetalSubmission new];
        submission.command = (__bridge id<MTLCommandBuffer>)command->native.object;
        submission.completion = dispatch_group_create();
        dispatch_group_enter(submission.completion);
        command->submission = CFBridgingRetain(submission);
        context->pendingCommands[slot] = CFRetain(command->submission);
        command->submitted = YES;
        publishSignals(L, command, command->submission);
        LuaMetalSubmission *previous = (__bridge LuaMetalSubmission *)queue->lastSubmission;
        if (queue->lastSubmission) CFRelease(queue->lastSubmission);
        queue->lastSubmission = CFRetain(command->submission);
        NSArray<LuaMetalSubmission *> *dependencies = [(__bridge NSArray *)command->dependencies copy];
        if (command->dependencies) {
            CFRelease(command->dependencies);
            command->dependencies = NULL;
        }
        submitWhenReady(submission, dependencies, previous, retainSynchronizationObjects(L, command));
    }
    return 0;
}

static int status(lua_State *L) {
    static const char *const names[] = {"notEnqueued", "enqueued", "committed", "scheduled", "completed", "error"};
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    if (command->borrowed) return luaL_error(L, "the host owns live frame submission");
    drainMetalCommands(L, command->native.context);
    __unsafe_unretained id<MTLCommandBuffer> native = (__bridge id<MTLCommandBuffer>)command->native.object;
    __unsafe_unretained LuaMetalSubmission *submission = (__bridge LuaMetalSubmission *)command->submission;
    const char *name = "discarded";
    if (command->failed || submission.dependencyError) name = "error";
    else if (command->submitted && native.status < MTLCommandBufferStatusCommitted) name = "committed";
    else if (native) name = names[native.status];
    lua_pushstring(L, name);
    return 1;
}

static int waitForCompletion(lua_State *L) {
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    Context *context = command->native.context;
    requireOutsideRecording(L, context);
    if (command->borrowed || !command->submitted)
        return luaL_error(L, "expected a submitted Lua-owned command buffer");
    lua_Integer milliseconds = luaL_optinteger(L, 2, 1000);
    luaL_argcheck(L, milliseconds >= 0 && milliseconds <= 1000, 2, "expected a timeout from 0 to 1000 ms");
    __unsafe_unretained id<MTLCommandBuffer> native = (__bridge id<MTLCommandBuffer>)command->native.object;
    __unsafe_unretained LuaMetalSubmission *submission = (__bridge LuaMetalSubmission *)command->submission;
    dispatch_group_wait(submission.completion, dispatch_time(DISPATCH_TIME_NOW, milliseconds * NSEC_PER_MSEC));
    drainMetalCommands(L, context);
    if (native.status == MTLCommandBufferStatusCompleted) {
        lua_pushboolean(L, 1);
        return 1;
    }
    char error[1024] = "timeout";
    @autoreleasepool {
        if (submission.dependencyError)
            strlcpy(error, submission.dependencyError.UTF8String, sizeof(error));
        else if (native.status == MTLCommandBufferStatusError)
            strlcpy(error, native.error.localizedDescription.UTF8String ?: "Metal command failed", sizeof(error));
    }
    lua_pushnil(L);
    lua_pushstring(L, error);
    return 2;
}

static Context *activeCommand(lua_State *L) {
    CommandBuffer *command = luaL_checkudata(L, 1, COMMAND_BUFFER);
    Context *context = command->native.context;
    if (!context->frameCommand || command->generation != context->frameGeneration)
        luaL_error(L, "command buffer is outside its recording scope");
    if (context->rendering) luaL_error(L, "operation requires being between Metal encoders");
    checkFramePass(L, context);
    return context;
}

static int encodeBlit(lua_State *L) {
    Context *context = activeCommand(L);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    BlitScope *scope = lua_newuserdatauv(L, sizeof(BlitScope), 1);
    *scope = (BlitScope){.context = context};
    int encoderIndex = lua_gettop(L);
    luaL_setmetatable(L, BLIT_ENCODER);
    lua_newtable(L);
    checkFramePass(L, context);
    context->frameFailed = YES;
    context->framePasses++;
    pinFrameResources(L, context);
    lua_setiuservalue(L, encoderIndex, 1);
    lua_pushvalue(L, 2);
    lua_pushvalue(L, encoderIndex);
    int result = LUA_ERRRUN;
    BOOL created = NO;
    @autoreleasepool {
        id<MTLBlitCommandEncoder> encoder = [context->frameCommand blitCommandEncoder];
        if (encoder) {
            created = YES;
            scope->encoder = encoder;
            context->rendering = YES;
            result = lua_pcall(L, 1, 0, 0);
            context->rendering = NO;
            scope->encoder = nil;
            [encoder endEncoding];
        }
    }
    lua_pushnil(L);
    lua_setiuservalue(L, encoderIndex, 1);
    if (!created) return luaL_error(L, "Unable to allocate Metal blit encoder");
    if (result != LUA_OK) return lua_error(L);
    context->frameFailed = NO;
    return 0;
}

static BlitScope *activeBlit(lua_State *L) {
    BlitScope *scope = luaL_checkudata(L, 1, BLIT_ENCODER);
    if (!scope->encoder) luaL_error(L, "Metal blit encoder has ended");
    if (scope->operations >= MaxBlitOperations) luaL_error(L, "Metal blit operation limit reached");
    return scope;
}

static NSUInteger nonnegative(lua_State *L, int argument, lua_Integer fallback) {
    lua_Integer value = luaL_optinteger(L, argument, fallback);
    luaL_argcheck(L, value >= 0, argument, "expected a nonnegative integer");
    return (NSUInteger)value;
}

static BufferStorage *blitBuffer(lua_State *L, BlitScope *scope, int argument, BOOL writes) {
    BufferStorage *storage = bufferStorage(L, argument);
    int version = lua_gettop(L);
    checkResourceOwner(L, version, scope->context);
    if (writes && !storage->gpuWritable) luaL_argerror(L, argument, "destination requires a GPU-writable buffer");
    lua_getiuservalue(L, 1, 1);
    pinStorageInTable(L, lua_gettop(L), version, storage);
    lua_pop(L, 2);
    return storage;
}

static void validateRange(lua_State *L, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger size, int argument) {
    luaL_argcheck(L, size > 0 && offset <= buffer.length && size <= buffer.length - offset,
                  argument, "range exceeds Metal buffer bounds");
}

static int copyBuffer(lua_State *L) {
    BlitScope *scope = activeBlit(L);
    NSUInteger sourceOffset = nonnegative(L, 3, 0), destinationOffset = nonnegative(L, 5, 0);
    NSUInteger size = nonnegative(L, 6, 0);
    BufferStorage *source = blitBuffer(L, scope, 2, NO);
    BufferStorage *destination = blitBuffer(L, scope, 4, YES);
    __unsafe_unretained id<MTLBuffer> src = (__bridge id<MTLBuffer>)source->handle.object;
    __unsafe_unretained id<MTLBuffer> dst = (__bridge id<MTLBuffer>)destination->handle.object;
    validateRange(L, src, sourceOffset, size, 3);
    validateRange(L, dst, destinationOffset, size, 5);
    luaL_argcheck(L, (sourceOffset | destinationOffset | size) % 4 == 0, 6, "copy ranges must be 4-byte aligned");
    luaL_argcheck(L, src != dst || sourceOffset + size <= destinationOffset || destinationOffset + size <= sourceOffset,
                  4, "buffer copy ranges overlap");
    [scope->encoder copyFromBuffer:src sourceOffset:sourceOffset toBuffer:dst destinationOffset:destinationOffset
                             size:size];
    scope->operations++;
    return 0;
}

static int fillBuffer(lua_State *L) {
    BlitScope *scope = activeBlit(L);
    NSUInteger offset = nonnegative(L, 3, 0), size = nonnegative(L, 4, 0), value = nonnegative(L, 5, 0);
    BufferStorage *storage = blitBuffer(L, scope, 2, YES);
    __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
    validateRange(L, buffer, offset, size, 3);
    luaL_argcheck(L, (offset | size) % 4 == 0, 4, "fill range must be 4-byte aligned");
    luaL_argcheck(L, value <= UINT8_MAX, 5, "expected a byte from 0 to 255");
    [scope->encoder fillBuffer:buffer range:NSMakeRange(offset, size) value:(uint8_t)value];
    scope->operations++;
    return 0;
}

typedef struct {
    NSUInteger x, y, z, slice, level;
} TextureLocation;

static NSUInteger tableInteger(lua_State *L, int table, const char *key, lua_Integer fallback) {
    if (!table) return fallback;
    lua_pushstring(L, key);
    lua_rawget(L, table);
    NSUInteger value = nonnegative(L, -1, fallback);
    lua_pop(L, 1);
    return value;
}

static TextureLocation textureLocation(lua_State *L, int options) {
    return (TextureLocation){ tableInteger(L, options, "x", 0), tableInteger(L, options, "y", 0),
                             tableInteger(L, options, "z", 0),
                             tableInteger(L, options, "slice", 0), tableInteger(L, options, "level", 0) };
}

static int optionalTable(lua_State *L, int argument) {
    if (lua_isnoneornil(L, argument)) return 0;
    luaL_checktype(L, argument, LUA_TTABLE);
    return argument;
}

static id<MTLTexture> blitTexture(lua_State *L, BlitScope *scope, int argument) {
    MetalHandle *handle = luaL_testudata(L, argument, TEXTURE);
    if (!handle) handle = luaL_checkudata(L, argument, DEPTH);
    checkResourceOwner(L, argument, scope->context);
    __unsafe_unretained id<MTLTexture> texture = (__bridge id<MTLTexture>)handle->object;
    luaL_argcheck(L, texture.sampleCount == 1 && texture.storageMode != MTLStorageModeMemoryless &&
                  (texture.textureType == MTLTextureType2D || texture.textureType == MTLTextureType2DArray ||
                   texture.textureType == MTLTextureTypeCube || texture.textureType == MTLTextureTypeCubeArray ||
                   texture.textureType == MTLTextureType3D), argument, "expected a single-sample texture");
    lua_getiuservalue(L, 1, 1);
    lua_pushvalue(L, argument);
    lua_pushboolean(L, 1);
    lua_rawset(L, -3);
    lua_pop(L, 1);
    return texture;
}

static MTLSize availableSize(lua_State *L, id<MTLTexture> texture, TextureLocation location, int argument) {
    NSUInteger slices = texture.arrayLength;
    if (texture.textureType == MTLTextureTypeCube || texture.textureType == MTLTextureTypeCubeArray) slices *= 6;
    luaL_argcheck(L, location.level < texture.mipmapLevelCount && location.slice < slices,
                  argument, "texture level or slice exceeds Metal bounds");
    NSUInteger width = MAX(1, texture.width >> location.level), height = MAX(1, texture.height >> location.level);
    NSUInteger depth = MAX(1, texture.depth >> location.level);
    luaL_argcheck(L, location.x < width && location.y < height && location.z < depth,
                  argument, "texture origin exceeds Metal bounds");
    return MTLSizeMake(width - location.x, height - location.y, depth - location.z);
}

static id<MTLResource> backingResource(id<MTLTexture> texture) {
    while (texture.parentTexture) texture = texture.parentTexture;
    return texture.buffer ?: (id<MTLResource>)texture;
}

static int copyTexture(lua_State *L) {
    BlitScope *scope = activeBlit(L);
    TextureLocation source = textureLocation(L, optionalTable(L, 4));
    TextureLocation destination = textureLocation(L, optionalTable(L, 5));
    NSUInteger width = nonnegative(L, 6, 0), height = nonnegative(L, 7, 0);
    NSUInteger depth = nonnegative(L, 8, 0);
    __unsafe_unretained id<MTLTexture> src = blitTexture(L, scope, 2);
    __unsafe_unretained id<MTLTexture> dst = blitTexture(L, scope, 3);
    MTLSize a = availableSize(L, src, source, 4), b = availableSize(L, dst, destination, 5);
    MTLSize size = MTLSizeMake(width ?: a.width, height ?: a.height, depth ?: a.depth);
    luaL_argcheck(L, size.width <= a.width && size.height <= a.height && size.depth <= a.depth &&
                  size.width <= b.width && size.height <= b.height && size.depth <= b.depth,
                  6, "copy exceeds Metal texture bounds");
    luaL_argcheck(L, src.pixelFormat == dst.pixelFormat, 3, "texture pixel formats must match");
    luaL_argcheck(L, (src == dst && (source.level != destination.level || source.slice != destination.slice)) ||
                  !texturesAlias(src, dst), 3, "source and destination texture storage must be distinct");
    [scope->encoder copyFromTexture:src sourceSlice:source.slice sourceLevel:source.level
                       sourceOrigin:MTLOriginMake(source.x, source.y, source.z) sourceSize:size
                          toTexture:dst destinationSlice:destination.slice destinationLevel:destination.level
                  destinationOrigin:MTLOriginMake(destination.x, destination.y, destination.z)];
    scope->operations++;
    return 0;
}

static int copyBufferTexture(lua_State *L, BOOL toTexture) {
    BlitScope *scope = activeBlit(L);
    TextureLocation location = textureLocation(L, optionalTable(L, 4));
    NSUInteger offset = nonnegative(L, 5, 0), rowBytes = nonnegative(L, 6, 0);
    NSUInteger width = nonnegative(L, 7, 0), height = nonnegative(L, 8, 0);
    NSUInteger depth = nonnegative(L, 9, 0);
    NSUInteger imageBytes = nonnegative(L, 10, 0);
    int bufferArgument = toTexture ? 2 : 3, textureArgument = toTexture ? 3 : 2;
    BufferStorage *storage = blitBuffer(L, scope, bufferArgument, !toTexture);
    __unsafe_unretained id<MTLBuffer> buffer = (__bridge id<MTLBuffer>)storage->handle.object;
    __unsafe_unretained id<MTLTexture> texture = blitTexture(L, scope, textureArgument);
    MTLSize available = availableSize(L, texture, location, 4);
    MTLSize size = MTLSizeMake(width ?: available.width, height ?: available.height, depth ?: available.depth);
    luaL_argcheck(L, size.width <= available.width && size.height <= available.height && size.depth <= available.depth,
                  7, "copy exceeds Metal texture bounds");
    NSUInteger pixelBytes = bytesPerPixel(texture.pixelFormat);
    luaL_argcheck(L, pixelBytes != 0, textureArgument, "unsupported texture pixel format");
    luaL_argcheck(L, backingResource(texture) != (id<MTLResource>)buffer,
                  textureArgument, "buffer and texture storage must be distinct");
    if (!rowBytes) rowBytes = (size.width * pixelBytes + 255) & ~(NSUInteger)255;
    luaL_argcheck(L, (offset | rowBytes) % 256 == 0 && rowBytes >= size.width * pixelBytes,
                  6, "expected a 256-byte-aligned row stride and buffer offset");
    luaL_argcheck(L, rowBytes <= buffer.length / size.height, 6, "row stride exceeds buffer bounds");
    if (!imageBytes) imageBytes = rowBytes * size.height;
    luaL_argcheck(L, imageBytes % 256 == 0 && imageBytes >= rowBytes * size.height &&
                  imageBytes <= buffer.length / size.depth, 10, "image stride is misaligned or exceeds buffer bounds");
    validateRange(L, buffer, offset, imageBytes * size.depth, 5);
    MTLOrigin origin = MTLOriginMake(location.x, location.y, location.z);
    if (toTexture) {
        [scope->encoder copyFromBuffer:buffer sourceOffset:offset sourceBytesPerRow:rowBytes
                   sourceBytesPerImage:imageBytes sourceSize:size toTexture:texture destinationSlice:location.slice
                      destinationLevel:location.level destinationOrigin:origin];
    } else {
        [scope->encoder copyFromTexture:texture sourceSlice:location.slice sourceLevel:location.level
                           sourceOrigin:origin sourceSize:size toBuffer:buffer destinationOffset:offset
                 destinationBytesPerRow:rowBytes destinationBytesPerImage:imageBytes];
    }
    scope->operations++;
    return 0;
}

static int copyBufferToTexture(lua_State *L) { return copyBufferTexture(L, YES); }
static int copyTextureToBuffer(lua_State *L) { return copyBufferTexture(L, NO); }

// Store synchronization metadata beside the regular pass pins. Its lifetime follows the command.
static int pushCommandMap(lua_State *L, Context *context, const void *mapKey) {
    const void *commandKey = (__bridge const void *)context->frameCommand;
    lua_rawgetp(L, LUA_REGISTRYINDEX, commandKey);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        lua_newtable(L);
        lua_pushvalue(L, -1);
        lua_rawsetp(L, LUA_REGISTRYINDEX, commandKey);
    }
    lua_rawgetp(L, -1, mapKey);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        lua_newtable(L);
        lua_pushvalue(L, -1);
        lua_rawsetp(L, -3, mapKey);
    }
    lua_remove(L, -2);
    return lua_gettop(L);
}

typedef struct {
    CommandObject native;
    NSUInteger updatePass;
} FenceVersion;

id<MTLFence> commandFence(lua_State *L, Context *context, int argument, BOOL update) {
    luaL_checkudata(L, argument, FENCE);
    checkResourceOwner(L, argument, context);
    if (!context->frameCommand) luaL_error(L, "fences require a command recording scope");
    int map = pushCommandMap(L, context, &fenceKey);
    lua_pushvalue(L, argument);
    lua_rawget(L, map);
    FenceVersion *version = lua_touserdata(L, -1);
    if (!version && update) {
        lua_pop(L, 1);
        version = lua_newuserdatauv(L, sizeof(FenceVersion), 0);
        memset(version, 0, sizeof(*version));
        luaL_setmetatable(L, FENCE_VERSION);
        @autoreleasepool {
            id<MTLFence> fence = [context->frameCommand.device newFence];
            if (fence) version->native.object = CFRetain((__bridge CFTypeRef)fence);
        }
        if (!version->native.object) luaL_error(L, "Unable to allocate Metal fence");
        lua_pushvalue(L, argument);
        lua_pushvalue(L, -2);
        lua_rawset(L, map);
    }
    if (!version || (!update && version->updatePass >= context->framePasses))
        luaL_error(L, "fence wait requires an update in an earlier encoder of this command buffer");
    if (update) {
        if (version->updatePass == context->framePasses) luaL_error(L, "fence already updated in this encoder");
        version->updatePass = context->framePasses;
    }
    __unsafe_unretained id<MTLFence> fence = (__bridge id<MTLFence>)version->native.object;
    lua_pop(L, 2);
    return fence;
}

static int newFence(lua_State *L) {
    int owner = lua_upvalueindex(1);
    Context *context = lua_touserdata(L, owner);
    allocateObject(L, FENCE, sizeof(CommandObject), owner, &context->synchronizationObjects, MaxSyncObjects);
    return 1;
}

static int blitFence(lua_State *L, BOOL update) {
    BlitScope *scope = activeBlit(L);
    __unsafe_unretained id<MTLFence> fence = commandFence(L, scope->context, 2, update);
    if (update) [scope->encoder updateFence:fence];
    else [scope->encoder waitForFence:fence];
    scope->operations++;
    return 0;
}

static int updateBlitFence(lua_State *L) { return blitFence(L, YES); }
static int waitForBlitFence(lua_State *L) { return blitFence(L, NO); }

static int newSharedEvent(lua_State *L) {
    int owner = lua_upvalueindex(1);
    Context *context = lua_touserdata(L, owner);
    CommandObject *event = allocateObject(L, SHARED_EVENT, sizeof(SharedEvent), owner,
                                        &context->synchronizationObjects, MaxSyncObjects);
    @autoreleasepool {
        id<MTLSharedEvent> native = [queueFor(context).device newSharedEvent];
        if (native) event->object = CFRetain((__bridge CFTypeRef)native);
    }
    if (!event->object) return luaL_error(L, "Unable to allocate Metal shared event");
    return 1;
}

static int eventValue(lua_State *L) {
    CommandObject *event = luaL_checkudata(L, 1, SHARED_EVENT);
    lua_pushinteger(L, [(__bridge id<MTLSharedEvent>)event->object signaledValue]);
    return 1;
}

static int signalEventFromCPU(lua_State *L) {
    SharedEvent *event = luaL_checkudata(L, 1, SHARED_EVENT);
    uint64_t value = nonnegative(L, 2, 0);
    requireOutsideRecording(L, event->native.context);
    if (event->producer && !finished((__bridge LuaMetalSubmission *)event->producer))
        return luaL_error(L, "a Metal command is still producing this event");
    __unsafe_unretained id<MTLSharedEvent> native = (__bridge id<MTLSharedEvent>)event->native.object;
    if (value > native.signaledValue) native.signaledValue = value;
    return 0;
}

static int waitForEventFromCPU(lua_State *L) {
    CommandObject *event = luaL_checkudata(L, 1, SHARED_EVENT);
    uint64_t value = nonnegative(L, 2, 0), timeout = nonnegative(L, 3, 1000);
    luaL_argcheck(L, timeout <= 1000, 3, "expected a timeout from 0 to 1000 ms");
    requireOutsideRecording(L, event->context);
    __unsafe_unretained id<MTLSharedEvent> native = (__bridge id<MTLSharedEvent>)event->object;
    lua_pushboolean(L, native.signaledValue >= value || (timeout && [native waitUntilSignaledValue:value timeoutMS:timeout]));
    drainMetalCommands(L, event->context);
    return 1;
}

static int encodeEvent(lua_State *L, BOOL signal) {
    Context *context = activeCommand(L);
    SharedEvent *event = luaL_checkudata(L, 2, SHARED_EVENT);
    checkResourceOwner(L, 2, context);
    uint64_t value = nonnegative(L, 3, 0);
    int map = pushCommandMap(L, context, &eventKey);
    lua_pushvalue(L, 2);
    lua_rawget(L, map);
    uint64_t earlierSignal = (uint64_t)lua_tointeger(L, -1);
    lua_pop(L, 1);
    __unsafe_unretained id<MTLSharedEvent> native = (__bridge id<MTLSharedEvent>)event->native.object;
    CommandBuffer *owned = context->recordingOwnedCommand;
    if (!signal && value > MAX(native.signaledValue, earlierSignal)) {
        __unsafe_unretained LuaMetalSubmission *producer = (__bridge LuaMetalSubmission *)event->producer;
        if (!owned || !producer || event->scheduledValue < value ||
            (finished(producer) && producer.command.status != MTLCommandBufferStatusCompleted))
            return luaL_error(L, "event wait requires a signaled value, a preceding signal, or a submitted producer");
        addDependency(owned, event->producer);
    }
    if (signal && value <= MAX(native.signaledValue, earlierSignal))
        return luaL_argerror(L, 3, "signal value must increase the event timeline");
    if (signal && !owned && event->producer && !finished((__bridge LuaMetalSubmission *)event->producer))
        return luaL_error(L, "a Metal command is still producing this event");
    lua_pushvalue(L, 2);
    lua_pushinteger(L, signal ? value : earlierSignal);
    lua_rawset(L, map);
    checkFramePass(L, context);
    context->framePasses++;
    @autoreleasepool {
        if (signal) [context->frameCommand encodeSignalEvent:native value:value];
        else [context->frameCommand encodeWaitForEvent:native value:value];
    }
    return 0;
}

static int signalEvent(lua_State *L) { return encodeEvent(L, YES); }
static int waitForEvent(lua_State *L) { return encodeEvent(L, NO); }

static void registerMetatable(lua_State *L, const char *type, lua_CFunction gc, const luaL_Reg *methods) {
    luaL_newmetatable(L, type);
    lua_pushboolean(L, 0);
    lua_setfield(L, -2, "__metatable");
    if (gc) {
        lua_pushcfunction(L, gc);
        lua_setfield(L, -2, "__gc");
    }
    if (methods) {
        lua_newtable(L);
        luaL_setfuncs(L, methods, 0);
        lua_setfield(L, -2, "__index");
    }
    lua_pop(L, 1);
}

void registerMetalCommands(lua_State *L) {
    static const luaL_Reg queues[] = {{"commandBuffer", newCommand}, {NULL, NULL}};
    static const luaL_Reg commands[] = {
        {"encode", encode}, {"blit", encodeBlit}, {"commit", commit}, {"discard", discard},
        {"status", status}, {"waitUntilCompleted", waitForCompletion},
        {"signalEvent", signalEvent}, {"waitForEvent", waitForEvent}, {NULL, NULL}
    };
    static const luaL_Reg blits[] = {
        {"copyBuffer", copyBuffer}, {"fillBuffer", fillBuffer}, {"copyTexture", copyTexture},
        {"copyBufferToTexture", copyBufferToTexture}, {"copyTextureToBuffer", copyTextureToBuffer},
        {"updateFence", updateBlitFence}, {"waitForFence", waitForBlitFence}, {NULL, NULL}
    };
    static const luaL_Reg events[] = {
        {"signaledValue", eventValue}, {"signal", signalEventFromCPU},
        {"waitUntilSignaled", waitForEventFromCPU}, {NULL, NULL}
    };
    static const luaL_Reg functions[] = {
        {"newCommandQueue", newQueue}, {"frameCommandBuffer", borrowFrame},
        {"newFence", newFence}, {"newSharedEvent", newSharedEvent}, {NULL, NULL}
    };
    registerMetatable(L, COMMAND_QUEUE, releaseQueue, queues);
    registerMetatable(L, COMMAND_BUFFER, releaseCommand, commands);
    registerMetatable(L, BLIT_ENCODER, NULL, blits);
    registerMetatable(L, FENCE, releaseObject, NULL);
    registerMetatable(L, FENCE_VERSION, releaseObject, NULL);
    registerMetatable(L, SHARED_EVENT, releaseEvent, events);
    lua_pushvalue(L, -2);
    lua_pushvalue(L, -2);
    luaL_setfuncs(L, functions, 1);
    lua_pop(L, 1);
}
