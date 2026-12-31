#include "HiLinkaCredentialProvider.h"
#include <cstdio>

extern "C" HRESULT __stdcall DllGetClassObject(REFCLSID,REFIID,void**);
extern "C" HRESULT __stdcall DllCanUnloadNow();

// 直接测试真实 COM 工厂和无授权枚举，不注册 DLL，不创建或提交任何登录凭据。
int wmain(){
    if(FAILED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)))return 1;
    IClassFactory* factory=nullptr;
    if(FAILED(DllGetClassObject(CLSID_HiLinkaCredentialProvider,IID_IClassFactory,reinterpret_cast<void**>(&factory))))return 2;
    ICredentialProvider* provider=nullptr;
    HRESULT result=factory->CreateInstance(nullptr,IID_ICredentialProvider,reinterpret_cast<void**>(&provider));factory->Release();
    if(FAILED(result))return 3;
    if(provider->SetUsageScenario(CPUS_CREDUI,0)!=E_NOTIMPL)return 4;
    if(FAILED(provider->SetUsageScenario(CPUS_LOGON,0)))return 5;
    DWORD count=99,selected=99;BOOL automatic=TRUE;
    if(FAILED(provider->GetCredentialCount(&count,&selected,&automatic))||count!=0||selected!=CREDENTIAL_PROVIDER_NO_DEFAULT||automatic)return 6;
    if(provider->SetSerialization(nullptr)!=E_NOTIMPL)return 7;
    ICredentialProviderCredential* credential=nullptr;
    if(SUCCEEDED(provider->GetCredentialAt(0,&credential))||credential)return 8;
    provider->UnAdvise();provider->Release();
    if(DllCanUnloadNow()!=S_OK)return 9;
    CoUninitialize();puts("PASS: credential provider exposes no login tile without a pending authorized request, rejects external serialization and releases COM objects");return 0;
}
