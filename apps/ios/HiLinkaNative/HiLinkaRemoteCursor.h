#import <UIKit/UIKit.h>

/// 缓存矢量路径的光标覆盖层，不拦截视频区域的触控。
@interface HiLinkaRemoteCursor : UIView
@property(nonatomic,assign) CGPoint normalizedPosition;
- (void)setKind:(NSString *)kind;
@end
