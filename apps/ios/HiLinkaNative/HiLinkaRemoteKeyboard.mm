#import "HiLinkaRemoteKeyboard.h"
@implementation HiLinkaRemoteKeyboard {
    OpenUURuntime *_runtime;
    uint32_t _window;
    BOOL (^_valid)(void);
    BOOL _clearing;
}
- (instancetype)initWithRuntime:(OpenUURuntime *)runtime window:(uint32_t)window valid:(BOOL (^)(void))valid {
    if((self=[super initWithFrame:CGRectMake(0,0,1,1)])){
        _runtime=runtime;_window=window;_valid=[valid copy];self.delegate=self;
        self.autocorrectionType=UITextAutocorrectionTypeNo;self.autocapitalizationType=UITextAutocapitalizationTypeNone;
        self.spellCheckingType=UITextSpellCheckingTypeNo;self.smartQuotesType=UITextSmartQuotesTypeNo;self.smartDashesType=UITextSmartDashesTypeNo;
        self.backgroundColor=UIColor.clearColor;self.textColor=UIColor.clearColor;self.tintColor=UIColor.clearColor;
        self.accessibilityLabel=@"远端键盘输入";
        UIToolbar *bar=[[UIToolbar alloc]initWithFrame:CGRectMake(0,0,320,44)];
        bar.items=@[[[UIBarButtonItem alloc]initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],[[UIBarButtonItem alloc]initWithTitle:@"收起键盘" style:UIBarButtonItemStyleDone target:self action:@selector(hideKeyboard)]];self.inputAccessoryView=bar;
    }return self;
}
- (void)hideKeyboard {[self resignFirstResponder];}
- (void)textViewDidChange:(UITextView *)textView {
    if(_clearing||self.markedTextRange)return;
    NSString *text=self.text;
    if(_runtime&&_valid&&_valid()&&text.length&&[text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=16384){
        if([text isEqual:@"\n"]){openuu_send_key_event(_runtime,_window,36,true,false,0);openuu_send_key_event(_runtime,_window,36,false,false,0);}
        else openuu_send_text_commit(_runtime,_window,text.UTF8String);
    }
    _clearing=YES;self.text=@"";_clearing=NO;
}
- (void)deleteBackward {
    if(self.markedTextRange||self.text.length){[super deleteBackward];return;}
    if(_runtime&&_valid&&_valid()){openuu_send_key_event(_runtime,_window,51,true,false,0);openuu_send_key_event(_runtime,_window,51,false,false,0);}
}
- (void)close { _runtime=nullptr;_valid=nil;self.delegate=nil;[self resignFirstResponder];self.text=@"";[self removeFromSuperview]; }
@end
