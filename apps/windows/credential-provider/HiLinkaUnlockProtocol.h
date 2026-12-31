#pragma once
#define SECURITY_WIN32
#include <windows.h>
#include <credentialprovider.h>
#include <atomic>
#include <string>
#include <thread>

extern const CLSID CLSID_HiLinkaCredentialProvider;
extern std::atomic<long> hilinka_module_references;

// 查询只返回单次请求和账户 SID，不读取密码。
bool hilinka_unlock_probe(std::string& nonce, std::wstring& sid);
// 凭据仅在 Winlogon 确定提交时消费一次。
bool hilinka_unlock_consume(const std::string& nonce, std::wstring& domain, std::wstring& user, std::wstring& password);
// 认证结果交还宿主，密码错误不自动再次尝试。
void hilinka_unlock_report(const std::string& nonce, LONG status, LONG substatus);
// 通过系统 Negotiate 包提交普通账户认证，不模拟键盘、不修改系统认证策略。
HRESULT hilinka_unlock_pack(CREDENTIAL_PROVIDER_USAGE_SCENARIO usage, const std::wstring& domain, const std::wstring& user,
    const std::wstring& password, CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* serialization);
// 本机会话事件只能由 SYSTEM 拥有，拒绝同名对象冒充。
HANDLE hilinka_unlock_event();
// 敏感宽字符串在释放前主动清零。
void hilinka_clear_secret(std::wstring& value);
