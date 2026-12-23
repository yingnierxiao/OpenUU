#import "HiLinkaRemoteSurface.h"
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
}
- (instancetype)init {
    if ((self=[super initWithFrame:CGRectZero])) {
        self.backgroundColor=UIColor.blackColor;
        _display=[AVSampleBufferDisplayLayer layer];_display.videoGravity=AVLayerVideoGravityResizeAspect;
        [self.layer addSublayer:_display];_waitingKeyframe=YES;
    }
    return self;
}
- (void)layoutSubviews { [super layoutSubviews];[CATransaction begin];[CATransaction setDisableActions:YES];_display.frame=self.bounds;[CATransaction commit]; }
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
        [_display enqueueSampleBuffer:buffer];CFRelease(buffer);_waitingKeyframe=NO;_logicalWidth=width;_logicalHeight=height;
    }
    CFRelease(block);
}
- (void)requestKeyframe {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(self.runtime&&now-_lastKeyframe>=1){_lastKeyframe=now;openuu_request_keyframe(self.runtime,self.windowID);}
}
- (void)pointer:(NSSet<UITouch *> *)touches kind:(uint8_t)kind {
    if(!self.runtime||!_format||!_logicalWidth||!_logicalHeight)return;
    CGPoint point=[touches.anyObject locationInView:self];CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(_format);
    CGRect rect=AVMakeRectWithAspectRatioInsideRect(CGSizeMake(size.width,size.height),self.bounds);
    if(kind==1&&!CGRectContainsPoint(rect,point))return;
    float x=fminf(_logicalWidth,fmaxf(0,(point.x-rect.origin.x)/rect.size.width*_logicalWidth));
    float y=fminf(_logicalHeight,fmaxf(0,(point.y-rect.origin.y)/rect.size.height*_logicalHeight));
    openuu_send_mouse_event(self.runtime,self.windowID,x,y,kind,0,1,0);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:1];}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:3];}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:2];}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {[self pointer:touches kind:2];}
@end
