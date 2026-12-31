#pragma once
#include <windows.h>

// 对已有连续缓冲建立清零作用域，异常和提前返回同样清除已写入的秘密。
template<typename Container>
class HiLinkaSecretGuard final {
    Container& value_;
public:
    // 不复制受保护内容，也不拥有调用方缓冲的生命周期。
    explicit HiLinkaSecretGuard(Container& value) noexcept:value_(value){}
    // 标准容器析构前清除有效数据；不承诺清理运行库内部不可控的复制。
    ~HiLinkaSecretGuard(){if(!value_.empty())SecureZeroMemory(value_.data(),value_.size()*sizeof(typename Container::value_type));}
    HiLinkaSecretGuard(const HiLinkaSecretGuard&)=delete;
    HiLinkaSecretGuard& operator=(const HiLinkaSecretGuard&)=delete;
};
