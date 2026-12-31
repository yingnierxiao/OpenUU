#include "HiLinkaCredentialProvider.h"
#include <new>

// 工厂只创建本产品凭据提供程序，不支持聚合或任意 COM 激活。
class HiLinkaCredentialFactory final:public IClassFactory {
    std::atomic<ULONG> references_{1};
public:
    // 引用期间保持 DLL 可用。
    HiLinkaCredentialFactory(){++hilinka_module_references;}
    // 工厂销毁后释放模块引用。
    ~HiLinkaCredentialFactory(){--hilinka_module_references;}
    // 只提供标准 COM 工厂接口。
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid,void** output) override{if(!output)return E_POINTER;*output=nullptr;if(iid!=IID_IUnknown&&iid!=IID_IClassFactory)return E_NOINTERFACE;*output=static_cast<IClassFactory*>(this);AddRef();return S_OK;}
    // 增加 COM 引用。
    ULONG STDMETHODCALLTYPE AddRef() override{return ++references_;}
    // 最后一次释放销毁工厂。
    ULONG STDMETHODCALLTYPE Release() override{ULONG value=--references_;if(!value)delete this;return value;}
    // 禁止 COM 聚合，构造失败也必须释放模块引用。
    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* outer,REFIID iid,void** output) override{if(outer)return CLASS_E_NOAGGREGATION;auto* provider=new(std::nothrow) HiLinkaCredentialProvider();if(!provider)return E_OUTOFMEMORY;HRESULT result=provider->QueryInterface(iid,output);provider->Release();return result;}
    // 系统可显式持有模块。
    HRESULT STDMETHODCALLTYPE LockServer(BOOL lock) override{if(lock)++hilinka_module_references;else --hilinka_module_references;return S_OK;}
};

// 系统只允许激活注册的固定 CLSID。
STDAPI DllGetClassObject(REFCLSID clsid,REFIID iid,void** output){if(clsid!=CLSID_HiLinkaCredentialProvider)return CLASS_E_CLASSNOTAVAILABLE;auto* factory=new(std::nothrow) HiLinkaCredentialFactory();if(!factory)return E_OUTOFMEMORY;HRESULT result=factory->QueryInterface(iid,output);factory->Release();return result;}
// 所有系统回调和监听线程结束后才能卸载。
STDAPI DllCanUnloadNow(){return hilinka_module_references.load()==0?S_OK:S_FALSE;}
