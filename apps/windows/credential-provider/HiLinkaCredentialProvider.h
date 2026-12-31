#pragma once
#include "HiLinkaUnlockProtocol.h"

// 已有系统登录方式保持可用；仅存在有效手机授权时才枚举一项远程解锁凭据。
class HiLinkaCredentialProvider final:public ICredentialProvider,public ICredentialProviderSetUserArray {
    std::atomic<ULONG> references_{1};
    CREDENTIAL_PROVIDER_USAGE_SCENARIO usage_=CPUS_INVALID;
    HANDLE stop_=nullptr;
    std::thread listener_;
    std::string nonce_;
    std::wstring sid_;
    ICredentialProviderUserArray* users_=nullptr;
public:
    // 模块引用保证监听线程运行时 DLL 不被卸载。
    HiLinkaCredentialProvider(){++hilinka_module_references;}
    // 先停止监听，再释放用户数组和模块引用。
    ~HiLinkaCredentialProvider();
    // 只提供系统凭据枚举和账户绑定接口。
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID,void**) override;
    // COM 引用计数。
    ULONG STDMETHODCALLTYPE AddRef() override{return ++references_;}
    // 系统释放最后一个引用时清理。
    ULONG STDMETHODCALLTYPE Release() override{ULONG value=--references_;if(!value)delete this;return value;}
    // Windows 10 以后锁屏也可能使用 CPUS_LOGON；真正的锁定条件由宿主逐次核验。
    HRESULT STDMETHODCALLTYPE SetUsageScenario(CREDENTIAL_PROVIDER_USAGE_SCENARIO usage,DWORD) override;
    // 拒绝外部传入凭据，唯一来源是受保护本机通道。
    HRESULT STDMETHODCALLTYPE SetSerialization(const CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION*) override{return E_NOTIMPL;}
    // 系统事件接口跨线程正式封送，不能把 STA 指针直接放到后台线程。
    HRESULT STDMETHODCALLTYPE Advise(ICredentialProviderEvents*,UINT_PTR) override;
    // 解除回调并等待监听线程退出。
    HRESULT STDMETHODCALLTYPE UnAdvise() override;
    // 唯一字段是通用文字说明。
    HRESULT STDMETHODCALLTYPE GetFieldDescriptorCount(DWORD* count) override{if(!count)return E_POINTER;*count=1;return S_OK;}
    // 不注册密码输入框。
    HRESULT STDMETHODCALLTYPE GetFieldDescriptorAt(DWORD,CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR**) override;
    // 无有效单次请求时返回零项，避免干扰正常登录。
    HRESULT STDMETHODCALLTYPE GetCredentialCount(DWORD*,DWORD*,BOOL*) override;
    // 凭据对象绑定本次请求，不缓存密码。
    HRESULT STDMETHODCALLTYPE GetCredentialAt(DWORD,ICredentialProviderCredential**) override;
    // 由系统提供当前可用用户列表，提交前核验目标 SID。
    HRESULT STDMETHODCALLTYPE SetUserArray(ICredentialProviderUserArray*) override;
};
