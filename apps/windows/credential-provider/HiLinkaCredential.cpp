#include "HiLinkaCredential.h"
#include <shlwapi.h>

HRESULT HiLinkaCredential::QueryInterface(REFIID iid,void** out){if(!out)return E_POINTER;*out=nullptr;if(iid==IID_IUnknown||iid==IID_ICredentialProviderCredential||iid==IID_ICredentialProviderCredential2)*out=static_cast<ICredentialProviderCredential2*>(this);if(!*out)return E_NOINTERFACE;AddRef();return S_OK;}
HRESULT HiLinkaCredential::GetFieldState(DWORD field,CREDENTIAL_PROVIDER_FIELD_STATE* state,CREDENTIAL_PROVIDER_FIELD_INTERACTIVE_STATE* interactive){if(field||!state||!interactive)return E_INVALIDARG;*state=CPFS_DISPLAY_IN_SELECTED_TILE;*interactive=CPFIS_NONE;return S_OK;}
HRESULT HiLinkaCredential::GetStringValue(DWORD field,PWSTR* value){return field?E_INVALIDARG:SHStrDupW(L"HiLinka：已通过手机身份验证",value);}
HRESULT HiLinkaCredential::GetUserSid(PWSTR* sid){return SHStrDupW(sid_.c_str(),sid);}
HRESULT HiLinkaCredential::GetSerialization(CREDENTIAL_PROVIDER_GET_SERIALIZATION_RESPONSE* response,CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* serialization,PWSTR* text,CREDENTIAL_PROVIDER_STATUS_ICON* icon){
    if(!response||!serialization||!text||!icon)return E_POINTER;*response=CPGSR_NO_CREDENTIAL_NOT_FINISHED;*text=nullptr;*icon=CPSI_NONE;ZeroMemory(serialization,sizeof(*serialization));
    std::wstring domain,user,password;HRESULT result=E_FAIL;
    try { if(hilinka_unlock_consume(nonce_,domain,user,password))result=hilinka_unlock_pack(usage_,domain,user,password,serialization); }
    catch (...) { result=E_OUTOFMEMORY; }
    hilinka_clear_secret(password);
    if(SUCCEEDED(result))*response=CPGSR_RETURN_CREDENTIAL_FINISHED;
    else{try{hilinka_unlock_report(nonce_,static_cast<LONG>(0xc0000001),0);}catch(...){ }*icon=CPSI_ERROR;SHStrDupW(L"远程解锁授权已失效，请在手机重新验证。",text);}
    return S_OK;
}
HRESULT HiLinkaCredential::ReportResult(NTSTATUS status,NTSTATUS substatus,PWSTR* text,CREDENTIAL_PROVIDER_STATUS_ICON* icon){if(!text||!icon)return E_POINTER;*text=nullptr;*icon=CPSI_NONE;try{hilinka_unlock_report(nonce_,status,substatus);}catch(...){ }return S_OK;}
