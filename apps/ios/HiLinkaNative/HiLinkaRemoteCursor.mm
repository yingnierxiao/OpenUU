#import "HiLinkaRemoteCursor.h"

@implementation HiLinkaRemoteCursor {
    CAShapeLayer *_shape;
    CGPathRef _arrow;
    CGPathRef _text;
}
/// 只在初始化时创建箭头和文本光标路径。
- (instancetype)init {
    if((self=[super initWithFrame:CGRectZero])) {
        self.userInteractionEnabled=NO;
        _normalizedPosition=CGPointMake(.5,.5);
        _shape=[CAShapeLayer layer];_shape.fillColor=UIColor.blackColor.CGColor;_shape.strokeColor=UIColor.whiteColor.CGColor;_shape.lineWidth=1.5;_shape.lineJoin=kCALineJoinRound;
        CGMutablePathRef path=CGPathCreateMutable();
        CGPathMoveToPoint(path,nullptr,0,0);CGPathAddLineToPoint(path,nullptr,0,18);CGPathAddLineToPoint(path,nullptr,5.8,13);CGPathAddLineToPoint(path,nullptr,10,19.4);CGPathAddLineToPoint(path,nullptr,13.3,17.3);CGPathAddLineToPoint(path,nullptr,9,11.2);CGPathAddLineToPoint(path,nullptr,15.3,10.4);CGPathCloseSubpath(path);_arrow=path;
        path=CGPathCreateMutable();CGPathMoveToPoint(path,nullptr,0,-9);CGPathAddLineToPoint(path,nullptr,0,9);CGPathMoveToPoint(path,nullptr,-4,-9);CGPathAddLineToPoint(path,nullptr,4,-9);CGPathMoveToPoint(path,nullptr,-4,9);CGPathAddLineToPoint(path,nullptr,4,9);_text=path;
        _shape.path=_arrow;[self.layer addSublayer:_shape];
    }return self;
}
/// 光标位置归一化保存，横竖屏切换不改变它指向的远端位置。
- (void)setNormalizedPosition:(CGPoint)position {_normalizedPosition=position;[self setNeedsLayout];}
/// 使用缓存路径切换形状，避免按帧重新创建图形对象。
- (void)setKind:(NSString *)kind {
    [CATransaction begin];[CATransaction setDisableActions:YES];_shape.path=([kind isEqual:@"ibeam"]||[kind isEqual:@"text"])?_text:_arrow;[CATransaction commit];
}
/// 尖端热点和视频客户区采用同一坐标系，并关闭位置动画。
- (void)layoutSubviews {
    [super layoutSubviews];[CATransaction begin];[CATransaction setDisableActions:YES];_shape.position=CGPointMake(_normalizedPosition.x*self.bounds.size.width,_normalizedPosition.y*self.bounds.size.height);[CATransaction commit];
}
/// 释放初始化时保留的 Core Graphics 路径。
- (void)dealloc {CGPathRelease(_arrow);CGPathRelease(_text);}
@end
