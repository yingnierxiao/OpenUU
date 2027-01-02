#import <Foundation/Foundation.h>
#import "openuu_core.h"
@class HiLinkaRemoteSession;

/// 原生回调只持有数字句柄，断开时立即撤销，避免访问销毁对象。
@interface HiLinkaRemoteCallback : NSObject
- (instancetype)initWithSession:(HiLinkaRemoteSession *)session;
- (void *)context;
- (void)deactivate;
@end
void HiLinkaRemoteStatus(void *ctx, const char *message);
void HiLinkaRemoteControl(void *ctx, const char *json);
void HiLinkaRemoteVideo(void *ctx, uint8_t codec, uint8_t flags, uint32_t window,
                       uint64_t timestamp, uint16_t width, uint16_t height,
                       const uint8_t *data, size_t length);

void HiLinkaRemoteAudio(void *ctx, uint8_t codec, uint8_t flags, uint8_t channels, uint32_t rate, uint64_t timestamp, const uint8_t *data, size_t length);
