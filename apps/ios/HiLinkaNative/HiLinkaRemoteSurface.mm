#import "HiLinkaRemoteSurface.h"
#import "HiLinkaRemoteCursor.h"
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <vector>

@interface HiLinkaRemoteSurface () <UIGestureRecognizerDelegate>
@end
@implementation HiLinkaRemoteSurface {
    AVSampleBufferDisplayLayer *_display;
    CMVideoFormatDescriptionRef _format;
    NSData *_sps;
    NSData *_pps;
    uint16_t _logicalWidth;
    uint16_t _logicalHeight;
    BOOL _waitingKeyframe;
    NSTimeInterval _lastKeyframe;
    HiLinkaRemoteCursor *_cursor;
    CGPoint _pointer;
    CGPoint _touchStart;
    CGPoint _touchLast;
    NSTimeInterval _touchTime;
    BOOL _relative;
    BOOL _pressed;
    BOOL _moved;
    BOOL _touching;
    NSUInteger _touchGeneration;
    BOOL _cursorVisible;
    BOOL _viewOnly;
    CGFloat _zoom;
    CGPoint _offset;
    CGRect _keyboardFrame;
    CGSize _keyboardBaseSize;
    BOOL _keyboardVisible;
    CGFloat _pinchStart;
    NSInteger _twoFingerMode;
    UIPinchGestureRecognizer *_pinch;
    UIPanGestureRecognizer *_scroll;

}
- (instancetype)init {
    if ((self=[super initWithFrame:CGRectZero])) {
        self.backgroundColor=UIColor.blackColor;self.clipsToBounds=YES;self.multipleTouchEnabled=YES;_zoom=1;
        _pinch=[[UIPinchGestureRecognizer alloc]initWithTarget:self action:@selector(pinch:)];_pinch.delegate=self;[self addGestureRecognizer:_pinch];
        _scroll=[[UIPanGestureRecognizer alloc]initWithTarget:self action:@selector(scroll:)];_scroll.minimumNumberOfTouches=2;_scroll.maximumNumberOfTouches=2;_scroll.delegate=self;[self addGestureRecognizer:_scroll];
        [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillChangeFrameNotification object:nil];
        [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillHideNotification object:nil];
        _display=[AVSampleBufferDisplayLayer layer];_display.videoGravity=AVLayerVideoGravityResizeAspect;
        [self.layer addSublayer:_display];_waitingKeyframe=YES;
        _cursorVisible=YES;_pointer=CGPointMake(.5,.5);_cursor=[HiLinkaRemoteCursor new];_cursor.hidden=YES;[self addSubview:_cursor];
    }
    return self;
}
/// 解码层与光标使用同一有效视频区域，旋转后按当前尺寸重新布局。
- (void)layoutSubviews { [self releasePointer];[super layoutSubviews];[self updateCanvas]; }
- (void)dealloc { [[NSNotificationCenter defaultCenter]removeObserver:self];if(_format)CFRelease(_format); }
/// 视频层、光标和点击反变换严格共用同一画布矩形。
- (CGFloat)visibleHeight {
    if(!_keyboardVisible||!self.window)return self.bounds.size.height;
    CGRect window=[self.window convertRect:_keyboardFrame fromWindow:nil];CGRect local=[self convertRect:window fromView:self.window];
    CGRect overlap=CGRectIntersection(self.bounds,local);
    return CGRectIsNull(overlap)||overlap.size.width<self.bounds.size.width*.5?self.bounds.size.height:MAX(1,MIN(self.bounds.size.height,CGRectGetMinY(overlap)));
}
- (CGRect)canvasRect {
    if(!_format)return self.bounds;CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(_format);
    CGRect base=self.bounds;if(_keyboardVisible&&_keyboardBaseSize.width>0)base.size=_keyboardBaseSize;
    CGRect fit=AVMakeRectWithAspectRatioInsideRect(CGSizeMake(size.width,size.height),base);
    CGFloat width=fit.size.width*_zoom,height=fit.size.height*_zoom,visible=[self visibleHeight];
    CGFloat x=CGRectGetMidX(fit)-width/2+_offset.x,y=CGRectGetMidY(fit)-height/2+_offset.y;
    x=width<=self.bounds.size.width?(self.bounds.size.width-width)/2:MIN(0,MAX(self.bounds.size.width-width,x));
    y=height<=visible?(visible-height)/2:MIN(0,MAX(visible-height,y));
    return CGRectMake(x,y,width,height);
}
- (void)updateCanvas {CGRect rect=[self canvasRect];[CATransaction begin];[CATransaction setDisableActions:YES];_display.videoGravity=AVLayerVideoGravityResize;_display.frame=rect;_cursor.frame=rect;[CATransaction commit];}
- (void)keyboard:(NSNotification *)note {
    CGRect frame=[note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    BOOL showing=![note.name isEqual:UIKeyboardWillHideNotification]&&frame.origin.y<UIScreen.mainScreen.bounds.size.height;
    if(showing&&!_keyboardVisible)_keyboardBaseSize=self.bounds.size;
    _keyboardFrame=frame;_keyboardVisible=showing;[self followPointer];[self updateCanvas];
}
- (void)followPointer {
    if(!_keyboardVisible)return;CGRect rect=[self canvasRect];CGFloat visible=[self visibleHeight];
    CGFloat y=rect.origin.y+_pointer.y*rect.size.height,margin=MIN(36,visible/4);
    if(y>visible-margin)_offset.y-=y-visible+margin;else if(y<margin)_offset.y+=margin-y;
    [self updateCanvas];
}
- (void)remotePointer:(CGPoint)pointer {if(!isfinite(pointer.x)||!isfinite(pointer.y)||pointer.x<0||pointer.x>1||pointer.y<0||pointer.y>1)return;_pointer=pointer;_cursor.normalizedPosition=pointer;[self followPointer];}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)one shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {return YES;}
- (void)pinch:(UIPinchGestureRecognizer *)gesture {
    if(gesture.state==UIGestureRecognizerStateBegan){[self releasePointer];_pinchStart=_zoom;}
    if(gesture.state==UIGestureRecognizerStateChanged){
        if(_twoFingerMode==1)return;
        if(_twoFingerMode==0&&fabs(log(gesture.scale))<.04)return;
        _twoFingerMode=2;CGRect previous=[self canvasRect];CGPoint anchor=[gesture locationInView:self];
        CGFloat nx=(anchor.x-previous.origin.x)/MAX(1,previous.size.width),ny=(anchor.y-previous.origin.y)/MAX(1,previous.size.height);
        _zoom=MIN(4,MAX(1,_pinchStart*gesture.scale));CGRect next=[self canvasRect];
        _offset.x+=anchor.x-next.origin.x-nx*next.size.width;_offset.y+=anchor.y-next.origin.y-ny*next.size.height;[self updateCanvas];
    }
    if(gesture.state==UIGestureRecognizerStateEnded||gesture.state==UIGestureRecognizerStateCancelled)_twoFingerMode=0;
}
- (void)scroll:(UIPanGestureRecognizer *)gesture {
    if(gesture.state==UIGestureRecognizerStateBegan){[self releasePointer];_twoFingerMode=0;}
    CGPoint translation=[gesture translationInView:self];
    if(gesture.state==UIGestureRecognizerStateChanged&&!_viewOnly&&self.runtime){
        if(_twoFingerMode==2)return;
        if(_twoFingerMode==0&&hypot(translation.x,translation.y)<6)return;
        if(_pinch.state==UIGestureRecognizerStateChanged&&fabs(log(_pinch.scale))>=.04)return;
        _twoFingerMode=1;openuu_send_scroll_event(self.runtime,self.windowID,_pointer.x*_logicalWidth,_pointer.y*_logicalHeight,translation.x*2,-translation.y*2,true,0);[gesture setTranslation:CGPointZero inView:self];
    }
    if(gesture.state==UIGestureRecognizerStateEnded||gesture.state==UIGestureRecognizerStateCancelled)_twoFingerMode=0;
}
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags width:(uint16_t)width height:(uint16_t)height {
    // 首版协商 H.264，避免不同系统对 HEVC 配置单元支持不一致。
    if(codec!=1||packet.length>16*1024*1024)return;
    const uint8_t *bytes=(const uint8_t *)packet.bytes;
    std::vector<std::pair<size_t,size_t>> units;
    size_t start=0;bool found=false;
    for(size_t i=0;i+3<=packet.length;){
        size_t length=(i+4<=packet.length&&bytes[i]==0&&bytes[i+1]==0&&bytes[i+2]==0&&bytes[i+3]==1)?4:((bytes[i]==0&&bytes[i+1]==0&&bytes[i+2]==1)?3:0);
        if(length){if(found&&i>start)units.emplace_back(start,i-start);start=i+length;found=true;i+=length;}else i++;
    }
    if(found&&packet.length>start)units.emplace_back(start,packet.length-start);
    NSMutableData *sample=[NSMutableData data];BOOL keyframe=NO;BOOL changed=NO;
    for(auto unit:units){const uint8_t *nal=bytes+unit.first;size_t length=unit.second;uint8_t type=nal[0]&31;
        if(type==7){NSData *next=[NSData dataWithBytes:nal length:length];changed|=![_sps isEqualToData:next];_sps=next;}
        else if(type==8){NSData *next=[NSData dataWithBytes:nal length:length];changed|=![_pps isEqualToData:next];_pps=next;}
        else {keyframe|=type==5;uint32_t size=CFSwapInt32HostToBig((uint32_t)length);[sample appendBytes:&size length:4];[sample appendBytes:nal length:length];}
    }
    if(changed||!_format){
        if(!_sps||!_pps)return;
        const uint8_t *parameters[]={(const uint8_t *)_sps.bytes,(const uint8_t *)_pps.bytes};size_t sizes[]={_sps.length,_pps.length};
        CMVideoFormatDescriptionRef next=nullptr;
        if(CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,2,parameters,sizes,4,&next)!=noErr)return;
        if(_format)CFRelease(_format);_format=next;[_display flushAndRemoveImage];_waitingKeyframe=YES;
    }
    if(_display.status==AVQueuedSampleBufferRenderingStatusFailed){[_display flushAndRemoveImage];_waitingKeyframe=YES;[self requestKeyframe];}
    if(!sample.length||(_waitingKeyframe&&!keyframe))return;
    if(!_display.readyForMoreMediaData){_waitingKeyframe=YES;[self requestKeyframe];return;}
    CMBlockBufferRef block=nullptr;CMSampleBufferRef buffer=nullptr;
    if(CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,nullptr,sample.length,kCFAllocatorDefault,nullptr,0,sample.length,0,&block)!=noErr)return;
    CMBlockBufferReplaceDataBytes(sample.bytes,block,0,sample.length);size_t size=sample.length;
    if(CMSampleBufferCreateReady(kCFAllocatorDefault,block,_format,1,0,nullptr,1,&size,&buffer)==noErr){
        CFArrayRef attachments=CMSampleBufferGetSampleAttachmentsArray(buffer,YES);
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments,0),kCMSampleAttachmentKey_DisplayImmediately,kCFBooleanTrue);
        [_display enqueueSampleBuffer:buffer];CFRelease(buffer);_waitingKeyframe=NO;
        // 协议帧头固定为两倍逻辑尺寸，不能把它直接当作远端鼠标坐标范围。
        if(_logicalWidth!=width/2||_logicalHeight!=height/2){_logicalWidth=width/2;_logicalHeight=height/2;[self setNeedsLayout];}
        _cursor.hidden=!_cursorVisible;
    }
    CFRelease(block);
}
- (void)requestKeyframe {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(self.runtime&&now-_lastKeyframe>=1){_lastKeyframe=now;openuu_request_keyframe(self.runtime,self.windowID);}
}
/// 两种模式共享当前逻辑光标；相对移动抬起再落下不会跳到手指位置。
- (void)pointer:(NSSet<UITouch *> *)touches kind:(uint8_t)kind {
    if(_viewOnly||!self.runtime||!_format||!_logicalWidth||!_logicalHeight)return;
    CGPoint point=[touches.anyObject locationInView:self];
    CGRect rect=[self canvasRect];
    if(kind==1&&!_relative&&!CGRectContainsPoint(rect,point))return;
    if(rect.size.width<=0||rect.size.height<=0)return;
    if(kind==1){
        _touchStart=point;_touchLast=point;_touchTime=NSProcessInfo.processInfo.systemUptime;_moved=NO;_touching=YES;NSUInteger token=++_touchGeneration;
        if(_relative){__weak HiLinkaRemoteSurface *weak=self;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),dispatch_get_main_queue(),^{
            HiLinkaRemoteSurface *view=weak;if(view&&view->_touchGeneration==token&&view->_touching&&!view->_moved&&view.runtime){view->_pressed=YES;openuu_send_mouse_event(view.runtime,view.windowID,view->_pointer.x*view->_logicalWidth,view->_pointer.y*view->_logicalHeight,1,0,1,0);}
        });}
    }
    if(kind==3&&(fabs(point.x-_touchStart.x)>6||fabs(point.y-_touchStart.y)>6))_moved=YES;
    if(_relative){
        if(kind==3)_pointer=CGPointMake(fmin(1,fmax(0,_pointer.x+(point.x-_touchLast.x)/rect.size.width)),fmin(1,fmax(0,_pointer.y+(point.y-_touchLast.y)/rect.size.height)));
        if(kind==2){if(!_pressed&&!_moved&&NSProcessInfo.processInfo.systemUptime-_touchTime<.5)[self pointerAction:@"left_click"];[self releasePointer];return;}
        if(kind==1)return;
        kind=_pressed?3:0;
    }else{
        _pointer=CGPointMake(fmin(1,fmax(0,(point.x-rect.origin.x)/rect.size.width)),fmin(1,fmax(0,(point.y-rect.origin.y)/rect.size.height)));
        if(kind==1)_pressed=YES;if(kind==2)_pressed=NO;
    }
    _touchLast=point;_cursor.normalizedPosition=_pointer;[self followPointer];
    openuu_send_mouse_event(self.runtime,self.windowID,_pointer.x*_logicalWidth,_pointer.y*_logicalHeight,kind,0,1,0);
}
/// 配置和旋转、取消均释放可能按下的鼠标。
- (void)releasePointer {_touchGeneration++;_touching=NO;if(_pressed&&self.runtime)openuu_send_mouse_event(self.runtime,self.windowID,_pointer.x*_logicalWidth,_pointer.y*_logicalHeight,2,0,1,0);_pressed=NO;_moved=YES;}
/// 光标显隐不改变触控坐标和相对指针的位置。
- (void)configure:(NSDictionary *)settings {[self releasePointer];_relative=[settings[@"input_mode"] isEqual:@"pointer"];_viewOnly=[settings[@"view_only"] boolValue];_cursorVisible=[settings[@"cursor"] boolValue];_cursor.hidden=!_cursorVisible;}
/// 工具栏仅在已解码画面上执行固定操作，不接收外部传入的任意坐标。
- (void)pointerAction:(NSString *)operation {
    if(_viewOnly||!self.runtime||!_logicalWidth||!_logicalHeight)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"请等待远端画面就绪" userInfo:nil];
    float x=_pointer.x*_logicalWidth,y=_pointer.y*_logicalHeight;int result=0;
    if([operation isEqual:@"left_click"]||[operation isEqual:@"right_click"]){uint32_t button=[operation isEqual:@"right_click"]?1:0;int down=openuu_send_mouse_event(self.runtime,self.windowID,x,y,1,button,1,0);int up=openuu_send_mouse_event(self.runtime,self.windowID,x,y,2,button,1,0);result=down?down:up;}
    else if([operation isEqual:@"scroll_up"]||[operation isEqual:@"scroll_down"])result=openuu_send_scroll_event(self.runtime,self.windowID,x,y,0,[operation isEqual:@"scroll_up"]?120:-120,true,0);
    else @throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的鼠标操作" userInfo:nil];
    if(result!=0)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"鼠标指令发送失败" userInfo:nil];
}
/// 远端形状通知与已归一化的位置分别保存。
- (void)cursorKind:(NSString *)kind {[_cursor setKind:kind];}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {if(event.allTouches.count>1){[self releasePointer];return;}[self pointer:touches kind:1];}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {if(event.allTouches.count>1)return;[self pointer:touches kind:3];}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {if(!_touching)return;[self pointer:touches kind:2];}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self releasePointer];}
@end
