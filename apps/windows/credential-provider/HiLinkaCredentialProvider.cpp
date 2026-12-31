#include "HiLinkaCredentialProvider.h"
#include "HiLinkaCredential.h"
#include <shlwapi.h>

HiLinkaCredentialProvider::~HiLinkaCredentialProvider(){UnAdvise();if(users_)users_->Release();--hilinka_module_references;}
HRESULT HiLinkaCredentialProvider::QueryInterface(REFIID iid,void** out){if(!out)return E_POINTER;*out=nullptr;if(iid==IID_IUnknown||iid==IID_ICredentialProvider)*out=static_cast<ICredentialProvider*>(this);else if(iid==IID_ICredentialProviderSetUserArray)*out=static_cast<ICredentialProviderSetUserArray*>(this);if(!*out)return E_NOINTERFACE;AddRef();return S_OK;}
HRESULT HiLinkaCredentialProvider::SetUsageScenario(CREDENTIAL_PROVIDER_USAGE_SCENARIO usage,DWORD){if(usage!=CPUS_LOGON&&usage!=CPUS_UNLOCK_WORKSTATION)return E_NOTIMPL;usage_=usage;return S_OK;}
HRESULT HiLinkaCredentialProvider::SetUserArray(ICredentialProviderUserArray* users){if(users)users->AddRef();if(users_)users_->Release();users_=users;return S_OK;}
HRESULT HiLinkaCredentialProvider::Advise(ICredentialProviderEvents* events,UINT_PTR context){
    UnAdvise();IStream* marshalled=nullptr;HRESULT result=CoMarshalInterThreadInterfaceInStream(IID_ICredentialProviderEvents,events,&marshalled);if(FAILED(result))return result;
    stop_=CreateEventW(nullptr,TRUE,FALSE,nullptr);if(!stop_){marshalled->Release();return HRESULT_FROM_WIN32(GetLastError());}
    try { listener_=std::thread([this,marshalled,context]{
        HRESULT initialized=CoInitializeEx(nullptr,COINIT_MULTITHREADED);ICredentialProviderEvents* sink=nullptr;
        if(SUCCEEDED(CoGetInterfaceAndReleaseStream(marshalled,IID_ICredentialProviderEvents,reinterpret_cast<void**>(&sink)))){
            HANDLE changed=hilinka_unlock_event();
            if(changed){HANDLE handles[]={stop_,changed};while(WaitForMultipleObjects(2,handles,FALSE,INFINITE)==WAIT_OBJECT_0+1)sink->CredentialsChanged(context);CloseHandle(changed);}
            sink->Release();
        }
        if(SUCCEEDED(initialized))CoUninitialize();
    }); } catch (...) { marshalled->Release();CloseHandle(stop_);stop_=nullptr;return E_OUTOFMEMORY; }return S_OK;
}
HRESULT HiLinkaCredentialProvider::UnAdvise(){
    if(stop_)SetEvent(stop_);
    // STA 解除订阅时仍需调度在途 COM 回调，直接 join 可能与 CredentialsChanged 相互等待。
    if(listener_.joinable()){HANDLE thread=listener_.native_handle();DWORD index=0;CoWaitForMultipleHandles(COWAIT_DISPATCH_CALLS,INFINITE,1,&thread,&index);listener_.join();}
    if(stop_)CloseHandle(stop_);stop_=nullptr;return S_OK;
}
HRESULT HiLinkaCredentialProvider::GetFieldDescriptorAt(DWORD field,CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR** descriptor){
    if(field||!descriptor)return E_INVALIDARG;*descriptor=static_cast<CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR*>(CoTaskMemAlloc(sizeof(**descriptor)));if(!*descriptor)return E_OUTOFMEMORY;
    ZeroMemory(*descriptor,sizeof(**descriptor));(*descriptor)->dwFieldID=0;(*descriptor)->cpft=CPFT_SMALL_TEXT;HRESULT result=SHStrDupW(L"HiLinka",&(*descriptor)->pszLabel);if(FAILED(result)){CoTaskMemFree(*descriptor);*descriptor=nullptr;}return result;
}
HRESULT HiLinkaCredentialProvider::GetCredentialCount(DWORD* count,DWORD* selected,BOOL* automatic){
    if(!count||!selected||!automatic)return E_POINTER;*count=0;*selected=CREDENTIAL_PROVIDER_NO_DEFAULT;*automatic=FALSE;nonce_.clear();sid_.clear();
    try {
    if(!hilinka_unlock_probe(nonce_,sid_))return S_OK;
    // 系统提供用户列表时，只允许精确 SID 命中；同名账户不能替代。
    if(users_){DWORD size=0;bool matched=false;if(SUCCEEDED(users_->GetCount(&size)))for(DWORD index=0;index<size;++index){ICredentialProviderUser* user=nullptr;PWSTR sid=nullptr;if(SUCCEEDED(users_->GetAt(index,&user))){if(SUCCEEDED(user->GetSid(&sid))&&sid)matched=sid_==sid;CoTaskMemFree(sid);user->Release();}if(matched)break;}if(!matched)return S_OK;}
    *count=1;*selected=0;*automatic=TRUE;return S_OK;
    } catch (...) { nonce_.clear();sid_.clear();return S_OK; }
}
HRESULT HiLinkaCredentialProvider::GetCredentialAt(DWORD index,ICredentialProviderCredential** credential){if(index||!credential||nonce_.empty()||sid_.empty())return E_INVALIDARG;*credential=nullptr;try{*credential=new(std::nothrow) HiLinkaCredential(nonce_,sid_,usage_);return *credential?S_OK:E_OUTOFMEMORY;}catch(...){return E_OUTOFMEMORY;}}
