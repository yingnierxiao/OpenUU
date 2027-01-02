#import "HiLinkaRemoteCallback.h"
#import "HiLinkaRemoteSession.h"

static NSMutableDictionary<NSNumber *, HiLinkaRemoteCallback *> *registry() {
    static NSMutableDictionary *items;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ items = [NSMutableDictionary new]; });
    return items;
}
@interface HiLinkaRemoteCallback ()
- (void)event:(id)value status:(BOOL)status;
- (void)audio:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags channels:(uint8_t)channels rate:(uint32_t)rate timestamp:(uint64_t)timestamp;
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags
       window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height;
@end

@implementation HiLinkaRemoteCallback {
    __weak HiLinkaRemoteSession *_session;
    NSNumber *_key;
    BOOL _active;
    BOOL _scheduled;
    NSUInteger _pendingEvents;
    NSMutableArray<NSDictionary *> *_frames;
    NSMutableSet<NSNumber *> *_waiting;
    NSMutableSet<NSNumber *> *_requests;
}
- (instancetype)initWithSession:(HiLinkaRemoteSession *)session {
    if ((self = [super init])) {
        _session = session; _active = YES;
        _frames = [NSMutableArray new]; _waiting = [NSMutableSet new];
        _requests = [NSMutableSet new];
        @synchronized ([HiLinkaRemoteCallback class]) {
            static uintptr_t next = 0;
            _key = @(++next); registry()[_key] = self;
        }
    }
    return self;
}
- (void *)context { return (void *)_key.unsignedLongLongValue; }
- (void)deactivate {
    @synchronized ([HiLinkaRemoteCallback class]) { [registry() removeObjectForKey:_key]; }
    @synchronized (self) {
        _active = NO; _session = nil;
        [_frames removeAllObjects]; [_waiting removeAllObjects]; [_requests removeAllObjects];
    }
}
- (void)event:(id)value status:(BOOL)status {
    @synchronized (self) { if (!_active || _pendingEvents >= 128) return; _pendingEvents++; }
    dispatch_async(dispatch_get_main_queue(), ^{
        HiLinkaRemoteSession *session;
        @synchronized (self) { self->_pendingEvents--; session = self->_active ? self->_session : nil; }
        if (status) [session callbackStatus:value from:self];
        else [session callbackControl:value from:self];
    });
}
- (void)audio:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags channels:(uint8_t)channels rate:(uint32_t)rate timestamp:(uint64_t)timestamp {
    @synchronized(self){if(!_active||_pendingEvents>=32)return;_pendingEvents++;}
    dispatch_async(dispatch_get_main_queue(),^{
        HiLinkaRemoteSession *session;
        @synchronized(self){self->_pendingEvents--;session=self->_active?self->_session:nil;}
        [session callbackAudio:packet codec:codec flags:flags channels:channels rate:rate timestamp:timestamp from:self];
    });
}
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags
       window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height {
    @synchronized (self) {
        if (!_active) return;
        NSNumber *key = @(window);
        if (_frames.count >= 6) {
            for (NSDictionary *old in _frames) {
                [_waiting addObject:old[@"window"]]; [_requests addObject:old[@"window"]];
            }
            [_frames removeAllObjects]; [_waiting addObject:key]; [_requests addObject:key];
        }
        if (![_waiting containsObject:key] || (flags & 1)) {
            [_waiting removeObject:key];
            [_frames addObject:@{@"packet":packet, @"codec":@(codec), @"flags":@(flags),
                                @"window":key, @"width":@(width), @"height":@(height)}];
        }
        if (_scheduled) return;
        _scheduled = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self drain]; });
}
- (void)drain {
    NSArray *frames; NSSet *requests; HiLinkaRemoteSession *session;
    @synchronized (self) {
        _scheduled = NO; session = _active ? _session : nil;
        frames = [_frames copy]; requests = [_requests copy];
        [_frames removeAllObjects]; [_requests removeAllObjects];
    }
    for (NSNumber *window in requests) [session callbackGap:window.unsignedIntValue from:self];
    for (NSDictionary *frame in frames)
        [session callbackVideo:frame[@"packet"] codec:[frame[@"codec"] unsignedCharValue]
                         flags:[frame[@"flags"] unsignedCharValue]
                        window:[frame[@"window"] unsignedIntValue]
                         width:[frame[@"width"] unsignedShortValue]
                        height:[frame[@"height"] unsignedShortValue] from:self];
}
@end
static HiLinkaRemoteCallback *lookup(void *ctx) {
    @synchronized ([HiLinkaRemoteCallback class]) { return registry()[@((uintptr_t)ctx)]; }
}
void HiLinkaRemoteStatus(void *ctx, const char *message) {
    if (!message || strnlen(message, 8193) > 8192) return;
    [lookup(ctx) event:@(message) status:YES];
}
void HiLinkaRemoteControl(void *ctx, const char *json) {
    if (!json || strnlen(json, 1048577) > 1048576) return;
    NSData *data = [@(json) dataUsingEncoding:NSUTF8StringEncoding];
    id event = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([event isKindOfClass:NSDictionary.class]) [lookup(ctx) event:event status:NO];
}
void HiLinkaRemoteVideo(void *ctx, uint8_t codec, uint8_t flags, uint32_t window,
                       uint64_t timestamp, uint16_t width, uint16_t height,
                       const uint8_t *data, size_t length) {
    @autoreleasepool {
        HiLinkaRemoteCallback *callback = lookup(ctx);
        if (!callback || !data || !length || length > 4 * 1024 * 1024) return;
        [callback video:[NSData dataWithBytes:data length:length] codec:codec flags:flags
                 window:window width:width height:height];
    }
}

void HiLinkaRemoteAudio(void *ctx,uint8_t codec,uint8_t flags,uint8_t channels,uint32_t rate,uint64_t timestamp,const uint8_t *bytes,size_t length){
    @autoreleasepool {if(!bytes||!length||length>256*1024)return;[lookup(ctx) audio:[NSData dataWithBytes:bytes length:length] codec:codec flags:flags channels:channels rate:rate timestamp:timestamp];}
}
