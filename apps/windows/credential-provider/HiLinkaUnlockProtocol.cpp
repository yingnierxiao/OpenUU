#include "HiLinkaUnlockProtocol.h"
#include "HiLinkaSecretGuard.h"
#include <aclapi.h>
#include <sddl.h>
#include <ntsecapi.h>
#include <wincred.h>
#include <vector>
#include <cstring>

const CLSID CLSID_HiLinkaCredentialProvider = {0xad00b7b7,0x62fc,0x42cd,{0xb4,0x11,0xed,0x5b,0x7d,0x55,0x39,0xb2}};
std::atomic<long> hilinka_module_references{0};

// 只信任 SYSTEM 创建的本机内核对象，不接受普通用户抢先创建的同名管道或事件。
static bool owned_by_system(HANDLE object) {
    PSID owner=nullptr; PSECURITY_DESCRIPTOR descriptor=nullptr;
    if(GetSecurityInfo(object,SE_KERNEL_OBJECT,OWNER_SECURITY_INFORMATION,&owner,nullptr,nullptr,nullptr,&descriptor)!=ERROR_SUCCESS)return false;
    BYTE sid[SECURITY_MAX_SID_SIZE];DWORD size=sizeof(sid);
    bool valid=CreateWellKnownSid(WinLocalSystemSid,nullptr,sid,&size)&&EqualSid(owner,sid);
    LocalFree(descriptor);return valid;
}

// 使用重叠读写限制等待时间，登录界面不能被不可用的宿主无限阻塞。
static bool transfer(HANDLE pipe,void* data,DWORD size,bool writing) {
    auto* position=static_cast<BYTE*>(data);
    while(size){
        OVERLAPPED operation{};operation.hEvent=CreateEventW(nullptr,TRUE,FALSE,nullptr);if(!operation.hEvent)return false;
        DWORD count=0;BOOL ok=writing?WriteFile(pipe,position,size,&count,&operation):ReadFile(pipe,position,size,&count,&operation);
        if(!ok&&GetLastError()==ERROR_IO_PENDING){
            if(WaitForSingleObject(operation.hEvent,2000)!=WAIT_OBJECT_0){CancelIoEx(pipe,&operation);GetOverlappedResult(pipe,&operation,&count,TRUE);CloseHandle(operation.hEvent);return false;}
            ok=GetOverlappedResult(pipe,&operation,&count,FALSE);
        }
        CloseHandle(operation.hEvent);if(!ok||count==0)return false;position+=count;size-=count;
    }
    return true;
}

// 二进制协议只包含有界长度字符串，不引入登录进程中的 JSON 解析依赖。
static void append_string(std::vector<BYTE>& data,const std::string& value){DWORD size=static_cast<DWORD>(value.size());auto* raw=reinterpret_cast<BYTE*>(&size);data.insert(data.end(),raw,raw+4);data.insert(data.end(),value.begin(),value.end());}
// 解码前检查剩余长度，拒绝截断或超长字段。
static bool take_string(const std::vector<BYTE>& data,size_t& offset,std::string& value){
    if(offset+4>data.size())return false;DWORD size=0;memcpy(&size,data.data()+offset,4);offset+=4;
    if(size>4096||offset+size>data.size())return false;value.assign(reinterpret_cast<const char*>(data.data()+offset),size);offset+=size;return true;
}
// 严格转换 UTF-8，保留密码中的空格和非 ASCII 字符。
static bool wide(const std::string& source,std::wstring& result){
    if(source.empty()){result.clear();return true;}int count=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,source.data(),static_cast<int>(source.size()),nullptr,0);
    if(count<=0)return false;result.resize(count);return MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,source.data(),static_cast<int>(source.size()),result.data(),count)==count;
}
// 连接到同会话的凭据交付端；仅当对象属于 SYSTEM 时才开始交换。
static bool request(DWORD code,const std::string& nonce,LONG status,LONG substatus,std::vector<BYTE>& result){
    DWORD session=0;if(!ProcessIdToSessionId(GetCurrentProcessId(),&session))return false;
    std::wstring name=L"\\\\.\\pipe\\HiLinka.Unlock.v1."+std::to_wstring(session);
    HANDLE pipe=INVALID_HANDLE_VALUE;
    // 探测与消费是独立连接；等待上一连接释放并重新监听，不能把正常交接误判为授权失效。
    // 未运行服务时最多等待 100ms；已有繁忙实例时有界等待，避免拖住系统登录界面。
    for(int attempt=0;attempt<20;++attempt){
        pipe=CreateFileW(name.c_str(),GENERIC_READ|GENERIC_WRITE|READ_CONTROL,0,nullptr,OPEN_EXISTING,FILE_FLAG_OVERLAPPED,nullptr);
        if(pipe!=INVALID_HANDLE_VALUE)break;
        DWORD error=GetLastError();
        if(error==ERROR_PIPE_BUSY)WaitNamedPipeW(name.c_str(),50);
        else if(error==ERROR_FILE_NOT_FOUND)Sleep(5);
        else return false;
    }
    if(pipe==INVALID_HANDLE_VALUE)return false;
    if(!owned_by_system(pipe)){CloseHandle(pipe);return false;}
    try {
    std::vector<BYTE> body(4);memcpy(body.data(),&code,4);if(code!=1)append_string(body,nonce);
    if(code==3){auto* first=reinterpret_cast<BYTE*>(&status);body.insert(body.end(),first,first+4);first=reinterpret_cast<BYTE*>(&substatus);body.insert(body.end(),first,first+4);}
    DWORD length=static_cast<DWORD>(body.size());bool ok=transfer(pipe,&length,4,true)&&transfer(pipe,body.data(),length,true)&&transfer(pipe,&length,4,false)&&length>=4&&length<=8192;
    if(ok){result.resize(length);ok=transfer(pipe,result.data(),length,false);}CloseHandle(pipe);return ok;
    } catch (...) { CloseHandle(pipe); return false; }
}

bool hilinka_unlock_probe(std::string& nonce,std::wstring& sid){
    std::vector<BYTE> response;std::string user;size_t offset=4;
    bool ok=request(1,"",0,0,response)&&response[0]==1&&take_string(response,offset,nonce)&&take_string(response,offset,user)&&wide(user,sid)&&offset==response.size();
    return ok&&!nonce.empty()&&!sid.empty();
}
bool hilinka_unlock_consume(const std::string& nonce,std::wstring& domain,std::wstring& user,std::wstring& password){
    std::vector<BYTE> response;std::string d,u,p;size_t offset=4;
    HiLinkaSecretGuard<std::vector<BYTE>> response_guard(response);
    HiLinkaSecretGuard<std::string> password_guard(p);
    bool ok=request(2,nonce,0,0,response)&&response[0]==1&&take_string(response,offset,d)&&take_string(response,offset,u)&&take_string(response,offset,p)
        &&wide(d,domain)&&wide(u,user)&&wide(p,password)&&offset==response.size()&&!user.empty()&&!password.empty()&&p.size()<=1024;
    if(!p.empty())SecureZeroMemory(p.data(),p.size());if(!response.empty())SecureZeroMemory(response.data(),response.size());return ok;
}
void hilinka_unlock_report(const std::string& nonce,LONG status,LONG substatus){std::vector<BYTE> response;request(3,nonce,status,substatus,response);}
HANDLE hilinka_unlock_event(){
    PSECURITY_DESCRIPTOR descriptor=nullptr;
    if(!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:SYD:P(A;;GA;;;SY)",SDDL_REVISION_1,&descriptor,nullptr))return nullptr;
    SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES),descriptor,FALSE};
    HANDLE event=CreateEventW(&attributes,FALSE,FALSE,L"Local\\HiLinka.Unlock.Request.v1");LocalFree(descriptor);
    if(event&&!owned_by_system(event)){CloseHandle(event);return nullptr;}return event;
}
void hilinka_clear_secret(std::wstring& value){if(!value.empty())SecureZeroMemory(value.data(),value.size()*sizeof(wchar_t));value.clear();}

HRESULT hilinka_unlock_pack(CREDENTIAL_PROVIDER_USAGE_SCENARIO usage,const std::wstring& domain,const std::wstring& user,const std::wstring& password,CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* output){
    if(!output||domain.size()>256||user.size()>256||password.size()>1024)return E_INVALIDARG;
    DWORD protected_size=0;CRED_PROTECTION_TYPE protection=CredUnprotected;
    std::vector<wchar_t> plaintext(password.begin(),password.end());HiLinkaSecretGuard<std::vector<wchar_t>> plaintext_guard(plaintext);plaintext.push_back(0);
    CredProtectW(FALSE,plaintext.data(),static_cast<DWORD>(plaintext.size()),nullptr,&protected_size,&protection);
    if(GetLastError()!=ERROR_INSUFFICIENT_BUFFER||protected_size==0){SecureZeroMemory(plaintext.data(),plaintext.size()*sizeof(wchar_t));return E_FAIL;}
    std::vector<wchar_t> protected_password(protected_size);HiLinkaSecretGuard<std::vector<wchar_t>> protected_guard(protected_password);
    BOOL protected_ok=CredProtectW(FALSE,plaintext.data(),static_cast<DWORD>(plaintext.size()),protected_password.data(),&protected_size,&protection);
    SecureZeroMemory(plaintext.data(),plaintext.size()*sizeof(wchar_t));if(!protected_ok)return HRESULT_FROM_WIN32(GetLastError());
    size_t password_length=wcslen(protected_password.data());
    size_t bytes=sizeof(KERB_INTERACTIVE_UNLOCK_LOGON)+(domain.size()+user.size()+password_length)*sizeof(wchar_t);
    auto* packed=static_cast<KERB_INTERACTIVE_UNLOCK_LOGON*>(CoTaskMemAlloc(bytes));if(!packed){SecureZeroMemory(protected_password.data(),protected_password.size()*sizeof(wchar_t));return E_OUTOFMEMORY;}
    ZeroMemory(packed,bytes);packed->Logon.MessageType=usage==CPUS_UNLOCK_WORKSTATION?KerbWorkstationUnlockLogon:KerbInteractiveLogon;
    BYTE* cursor=reinterpret_cast<BYTE*>(packed)+sizeof(*packed);
    // 序列化缓冲采用相对偏移，交给 LSA 验证密码，不尝试自行验证或绕过凭据策略。
    auto pack=[&](UNICODE_STRING& target,const wchar_t* value,size_t count){target.Length=target.MaximumLength=static_cast<USHORT>(count*sizeof(wchar_t));memcpy(cursor,value,target.Length);target.Buffer=reinterpret_cast<PWSTR>(cursor-reinterpret_cast<BYTE*>(packed));cursor+=target.Length;};
    pack(packed->Logon.LogonDomainName,domain.data(),domain.size());pack(packed->Logon.UserName,user.data(),user.size());pack(packed->Logon.Password,protected_password.data(),password_length);
    SecureZeroMemory(protected_password.data(),protected_password.size()*sizeof(wchar_t));
    HANDLE lsa=nullptr;ULONG package=0;LSA_STRING negotiate{};char name[]="Negotiate";negotiate.Buffer=name;negotiate.Length=static_cast<USHORT>(strlen(name));negotiate.MaximumLength=sizeof(name);
    NTSTATUS status=LsaConnectUntrusted(&lsa);if(status>=0){status=LsaLookupAuthenticationPackage(lsa,&negotiate,&package);LsaDeregisterLogonProcess(lsa);}
    if(status<0){SecureZeroMemory(packed,bytes);CoTaskMemFree(packed);return HRESULT_FROM_WIN32(LsaNtStatusToWinError(status));}
    output->ulAuthenticationPackage=package;output->clsidCredentialProvider=CLSID_HiLinkaCredentialProvider;output->cbSerialization=static_cast<ULONG>(bytes);output->rgbSerialization=reinterpret_cast<BYTE*>(packed);return S_OK;
}
