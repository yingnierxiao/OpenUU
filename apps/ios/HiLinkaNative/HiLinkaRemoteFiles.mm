#import "HiLinkaRemoteFiles.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
static const uint64_t maxFile=512ULL*1024*1024;
@implementation HiLinkaRemoteFiles {
    OpenUURuntime *_runtime;
    BOOL (^_valid)(void);
    void (^_closed)(void);
    NSArray<NSDictionary *> *_entries;
    NSString *_root,*_path,*_parent,*_transfer;
    NSURL *_temporary;
    uint64_t _request;
    BOOL _stopped;
    BOOL _upload;
}
- (instancetype)initWithRuntime:(OpenUURuntime *)runtime valid:(BOOL (^)(void))valid closed:(void (^)(void))closed {
    if((self=[super initWithStyle:UITableViewStylePlain])){_runtime=runtime;_valid=[valid copy];_closed=[closed copy];_entries=@[];_path=@"";_root=@"";_transfer=@"";self.title=@"文件传输 · 专用目录";}return self;
}
- (BOOL)live {return !_stopped&&_runtime&&_valid&&_valid();}
- (void)viewDidLoad {
    [super viewDidLoad];self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc]initWithTitle:@"关闭" style:UIBarButtonItemStyleDone target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItems=@[[[UIBarButtonItem alloc]initWithTitle:@"上传" style:UIBarButtonItemStylePlain target:self action:@selector(upload)],[[UIBarButtonItem alloc]initWithTitle:@"上一级" style:UIBarButtonItemStylePlain target:self action:@selector(up)]];
    [self send:@"get_roots" path:@""];
}
- (void)send:(NSString *)operation path:(NSString *)path {
    if(![self live])return;
    NSDictionary *input=@{@"op":operation,@"path":path,@"req_id":@(++_request)};
    NSData *data=[NSJSONSerialization dataWithJSONObject:input options:0 error:nil];NSString *json=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];
    if(openuu_fs_request_json(_runtime,json.UTF8String)!=0)[self message:@"文件请求发送失败"];
}
- (void)control:(NSDictionary *)event {
    if(![self live])return;
    if([event[@"type"] isEqual:@"fs_response"]&&[event[@"req_id"] unsignedLongLongValue]==_request){
        if(![event[@"ok"] boolValue]){[self message:@"远端拒绝文件操作"];return;}
        NSDictionary *result=event[@"result_json"];if(![result isKindOfClass:NSDictionary.class])return;
        if([event[@"result_kind"] isEqual:@"roots"]){_root=[result[@"home_path"] isKindOfClass:NSString.class]?result[@"home_path"]:@"";[self send:@"list_dir" path:_root];}
        else if([event[@"result_kind"] isEqual:@"list_dir"]){
            _path=result[@"path"]?:@"";_parent=result[@"parent_path"]?:@"";
            NSArray *entries=result[@"entries"];_entries=[entries isKindOfClass:NSArray.class]?[entries subarrayWithRange:NSMakeRange(0,MIN(entries.count,1000))]:@[];[self.tableView reloadData];
        }
    }else if([event[@"type"] isEqual:@"fs_transfer_progress"]&&[event[@"transfer_id"] isEqual:_transfer]){
        if([event[@"total_bytes"] unsignedLongLongValue]>maxFile||[event[@"transferred_bytes"] unsignedLongLongValue]>maxFile){openuu_fs_cancel_transfer(_runtime,_transfer.UTF8String);[self clearTransfer];[self message:@"单个文件上限为 512 MiB"];return;}
        NSInteger state=[event[@"state"] integerValue];
        if(state==0){
            if(!_upload&&_temporary){
                UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]initForExportingURLs:@[_temporary] asCopy:YES];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];
            }else{[self clearTransfer];[self send:@"list_dir" path:_path];}
        }else if(state==3||state==4){[self clearTransfer];[self message:state==4?@"传输已取消":@"文件传输失败"];}
        else self.title=@"文件传输中…";
    }
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section{return _entries.count;}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"file"]?:[[UITableViewCell alloc]initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"file"];
    NSDictionary *entry=_entries[indexPath.row];cell.textLabel.text=entry[@"name"];cell.accessoryType=[entry[@"is_dir"] boolValue]?UITableViewCellAccessoryDisclosureIndicator:UITableViewCellAccessoryNone;cell.detailTextLabel.text=[entry[@"is_dir"] boolValue]?@"文件夹":@"轻点下载";return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if(![self live])return;NSDictionary *entry=_entries[indexPath.row];
    if([entry[@"is_dir"] boolValue]){[self send:@"list_dir" path:entry[@"path"]];return;}
    if(_transfer.length){[self message:@"请先完成当前传输"];return;}
    if([entry[@"size"] unsignedLongLongValue]>maxFile){[self message:@"单个文件上限为 512 MiB"];return;}
    _transfer=NSUUID.UUID.UUIDString;_upload=NO;
    NSURL *folder=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:_transfer] isDirectory:YES];
    [[NSFileManager defaultManager]createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil];
    NSString *name=[entry[@"name"] lastPathComponent];if(!name.length||[name isEqual:@"."]||[name isEqual:@".."])name=@"download.bin";
    _temporary=[folder URLByAppendingPathComponent:name];
    if(openuu_fs_download_file(_runtime,++_request,_transfer.UTF8String,[entry[@"path"] UTF8String],_temporary.path.UTF8String,0)!=0){[self clearTransfer];[self message:@"下载请求发送失败"];}
}
- (void)up {if([self live])[self send:@"list_dir" path:_path.length&&![_path isEqual:_root]&&_parent.length?_parent:_path];}
- (void)upload {
    if(![self live]||_transfer.length){[self message:@"请先完成当前传输"];return;}
    _upload=YES;UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]initForOpeningContentTypes:@[UTTypeData] asCopy:YES];picker.delegate=self;picker.allowsMultipleSelection=NO;[self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if(![self live]){[self clearTransfer];return;}
    if(!_upload){[self clearTransfer];[self send:@"list_dir" path:_path];return;}
    NSURL *source=urls.firstObject;if(!source)return;BOOL access=[source startAccessingSecurityScopedResource];
    NSNumber *size=nil;[source getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    if(!size||size.unsignedLongLongValue>maxFile){if(access)[source stopAccessingSecurityScopedResource];[self message:@"文件不可读或超过 512 MiB"];return;}
    _transfer=NSUUID.UUID.UUIDString;
    NSURL *folder=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:_transfer] isDirectory:YES];
    [[NSFileManager defaultManager]createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil];
    _temporary=[folder URLByAppendingPathComponent:source.lastPathComponent];
    // 文档选择器已产生本机副本；大文件复制交给后台，禁止阻塞远控画面。
    NSString *transfer=_transfer,*path=_path;NSURL *destination=_temporary;__weak HiLinkaRemoteFiles *weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        BOOL copied=[[NSFileManager defaultManager]copyItemAtURL:source toURL:destination error:nil];if(access)[source stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(),^{HiLinkaRemoteFiles *owner=weak;
            if(!owner||![owner live]||![owner->_transfer isEqual:transfer]){[[NSFileManager defaultManager]removeItemAtURL:destination.URLByDeletingLastPathComponent error:nil];return;}
            NSString *separator=[path containsString:@"\\"]?@"\\":@"/";NSString *remote=[path stringByAppendingFormat:@"%@%@",[path hasSuffix:separator]?@"":separator,source.lastPathComponent];
            if(!copied||openuu_fs_upload_file(owner->_runtime,transfer.UTF8String,destination.path.UTF8String,remote.UTF8String,0)!=0){[owner clearTransfer];[owner message:@"上传请求失败"];}
        });
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {if(!_upload)[self clearTransfer];}
- (void)message:(NSString *)text {if([self live]){self.title=text;}}
- (void)clearTransfer {if(_temporary)[[NSFileManager defaultManager]removeItemAtURL:_temporary.URLByDeletingLastPathComponent error:nil];_temporary=nil;_transfer=@"";self.title=@"文件传输 · 专用目录";}
- (void)close {
    if(_stopped)return;_stopped=YES;if(_runtime&&_transfer.length)openuu_fs_cancel_transfer(_runtime,_transfer.UTF8String);[self clearTransfer];_runtime=nullptr;_valid=nil;
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];void(^closed)(void)=_closed;_closed=nil;if(closed)closed();
}
@end
