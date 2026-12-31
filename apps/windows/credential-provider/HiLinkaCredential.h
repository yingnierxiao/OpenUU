#pragma once
#include "HiLinkaUnlockProtocol.h"

// 仅提供已通过手机验证的一次性凭据，不暴露密码编辑框或保存密码。
class HiLinkaCredential final:public ICredentialProviderCredential2 {
    std::atomic<ULONG> references_{1};
    std::string nonce_;
    std::wstring sid_;
    CREDENTIAL_PROVIDER_USAGE_SCENARIO usage_;
public:
    // 每个凭据对象绑定单次请求和已验证账户 SID。
    HiLinkaCredential(std::string nonce,std::wstring sid,CREDENTIAL_PROVIDER_USAGE_SCENARIO usage):nonce_(std::move(nonce)),sid_(std::move(sid)),usage_(usage){++hilinka_module_references;}
    // 对象销毁不保留任何可复用凭据。
    ~HiLinkaCredential(){--hilinka_module_references;}
    // 只暴露系统要求的两个凭据接口。
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid,void** out) override;
    // COM 引用计数管理。
    ULONG STDMETHODCALLTYPE AddRef() override{return ++references_;}
    // 最后一个系统引用释放后销毁对象。
    ULONG STDMETHODCALLTYPE Release() override{ULONG value=--references_;if(!value)delete this;return value;}
    // 界面不收集任何输入，无需保留事件接收器。
    HRESULT STDMETHODCALLTYPE Advise(ICredentialProviderCredentialEvents*) override{return S_OK;}
    // 撤销不保留界面回调。
    HRESULT STDMETHODCALLTYPE UnAdvise() override{return S_OK;}
    // 只有有效单次请求才会枚举此凭据，允许系统立即提交。
    HRESULT STDMETHODCALLTYPE SetSelected(BOOL* automatic) override{if(!automatic)return E_POINTER;*automatic=TRUE;return S_OK;}
    // 取消选择后不触发第二次提交。
    HRESULT STDMETHODCALLTYPE SetDeselected() override{return S_OK;}
    // 唯一静态说明字段只在当前磁贴内显示。
    HRESULT STDMETHODCALLTYPE GetFieldState(DWORD field,CREDENTIAL_PROVIDER_FIELD_STATE* state,CREDENTIAL_PROVIDER_FIELD_INTERACTIVE_STATE* interactive) override;
    // 显示通用说明，禁止显示密码和内部授权串。
    HRESULT STDMETHODCALLTYPE GetStringValue(DWORD field,PWSTR* value) override;
    // 本磁贴没有位图字段。
    HRESULT STDMETHODCALLTYPE GetBitmapValue(DWORD,HBITMAP*) override{return E_NOTIMPL;}
    // 本磁贴没有复选字段。
    HRESULT STDMETHODCALLTYPE GetCheckboxValue(DWORD,BOOL*,PWSTR*) override{return E_NOTIMPL;}
    // 自动认证无需自定义提交按钮。
    HRESULT STDMETHODCALLTYPE GetSubmitButtonValue(DWORD,DWORD*) override{return E_NOTIMPL;}
    // 本磁贴不提供账户切换下拉框。
    HRESULT STDMETHODCALLTYPE GetComboBoxValueCount(DWORD,DWORD*,DWORD*) override{return E_NOTIMPL;}
    // 本磁贴没有组合框文本。
    HRESULT STDMETHODCALLTYPE GetComboBoxValueAt(DWORD,DWORD,PWSTR*) override{return E_NOTIMPL;}
    // 不允许系统界面修改已绑定的凭据。
    HRESULT STDMETHODCALLTYPE SetStringValue(DWORD,PCWSTR) override{return E_NOTIMPL;}
    // 无复选框输入。
    HRESULT STDMETHODCALLTYPE SetCheckboxValue(DWORD,BOOL) override{return E_NOTIMPL;}
    // 无组合框输入。
    HRESULT STDMETHODCALLTYPE SetComboBoxSelectedValue(DWORD,DWORD) override{return E_NOTIMPL;}
    // 无命令链接。
    HRESULT STDMETHODCALLTYPE CommandLinkClicked(DWORD) override{return E_NOTIMPL;}
    // 单次消费后交给系统认证包；失败不回退为键盘粘贴。
    HRESULT STDMETHODCALLTYPE GetSerialization(CREDENTIAL_PROVIDER_GET_SERIALIZATION_RESPONSE*,CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION*,PWSTR*,CREDENTIAL_PROVIDER_STATUS_ICON*) override;
    // 系统认证失败回传到手机，由用户决定是否重新验证。
    HRESULT STDMETHODCALLTYPE ReportResult(NTSTATUS,NTSTATUS,PWSTR*,CREDENTIAL_PROVIDER_STATUS_ICON*) override;
    // 明确指定当前交互用户，不能将密码交给其他账户磁贴。
    HRESULT STDMETHODCALLTYPE GetUserSid(PWSTR* sid) override;
};
