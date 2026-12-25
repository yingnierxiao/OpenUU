#import "HiLinkaRemoteSurface.h"
#import "HiLinkaRemoteCursor.h"
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <vector>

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
}
- (instancetype)init {
    if ((self=[super initWithFrame:CGRectZero])) {
        self.backgroundColor=UIColor.blackColor;
        _display=[AVSampleBufferDisplayLayer layer];_display.videoGravity=AVLayerVideoGravityResizeAspect;
        [self.layer addSublayer:_display];_waitingKeyframe=YES;
        _cursorVisible=YES;_pointer=CGPointMake(.5,.5);_cursor=[HiLinkaRemoteCursor new];_cursor.hidden=YES;[self addSubview:_cursor];
    }
    return self;
}
/// 解码层与光标使用同一有效视频区域，旋转后按当前尺寸重新布局。
- (void)layoutSubviews { [self releasePointer];[super layoutSubviews];[CATransaction begin];[CATransaction setDisableActions:YES];_display.frame=self.bounds;if(_format){CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(_format);_cursor.frame=AVMakeRectWithAspectRatioInsideRect(CGSizeMake(size.width,size.height),self.bounds);}[CATransaction commit]; }
- (void)dealloc { if(_format)CFRelease(_format); }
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
    if(!self.runtime||!_format||!_logicalWidth||!_logicalHeight)return;
    CGPoint point=[touches.anyObject locationInView:self];CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(_format);
    CGRect rect=AVMakeRectWithAspectRatioInsideRect(CGSizeMake(size.width,size.height),self.bounds);
    if(kind==1&&!CGRectContainsPoint(rect,point))return;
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
    _touchLast=point;_cursor.normalizedPosition=_pointer;
    openuu_send_mouse_event(self.runtime,self.windowID,_pointer.x*_logicalWidth,_pointer.y*_logicalHeight,kind,0,1,0);
}
/// 配置和旋转、取消均释放可能按下的鼠标。
- (void)releasePointer {_touchGeneration++;_touching=NO;if(_pressed&&self.runtime)openuu_send_mouse_event(self.runtime,self.windowID,_pointer.x*_logicalWidth,_pointer.y*_logicalHeight,2,0,1,0);_pressed=NO;_moved=YES;}
/// 光标显隐不改变触控坐标和相对指针的位置。
- (void)configure:(NSDictionary *)settings {[self releasePointer];_relative=[settings[@"input_mode"] isEqual:@"pointer"];_cursorVisible=[settings[@"cursor"] boolValue];_cursor.hidden=!_cursorVisible;}
/// 工具栏仅在已解码画面上执行固定操作，不接收外部传入的任意坐标。
- (void)pointerAction:(NSString *)operation {
    if(!self.runtime||!_logicalWidth||!_logicalHeight)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"请等待远端画面就绪" userInfo:nil];
    float x=_pointer.x*_logicalWidth,y=_pointer.y*_logicalHeight;int result=0;
    if([operation isEqual:@"left_click"]||[operation isEqual:@"right_click"]){uint32_t button=[operation isEqual:@"right_click"]?1:0;int down=openuu_send_mouse_event(self.runtime,self.windowID,x,y,1,button,1,0);int up=openuu_send_mouse_event(self.runtime,self.windowID,x,y,2,button,1,0);result=down?down:up;}
    else if([operation isEqual:@"scroll_up"]||[operation isEqual:@"scroll_down"])result=openuu_send_scroll_event(self.runtime,self.windowID,x,y,0,[operation isEqual:@"scroll_up"]?120:-120,true,0);
    else @throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的鼠标操作" userInfo:nil];
    if(result!=0)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"鼠标指令发送失败" userInfo:nil];
}
/// 远端形状通知与已归一化的位置分别保存。
- (void)cursorKind:(NSString *)kind {[_cursor setKind:kind];}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:1];}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:3];}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:2];}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self releasePointer];}
@end
