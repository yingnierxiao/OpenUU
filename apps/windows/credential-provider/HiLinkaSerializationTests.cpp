#include "HiLinkaUnlockProtocol.h"
#include <ntsecapi.h>
#include <wincred.h>
#include <vector>
#include <cstdio>

// 验证交给 Winlogon 的真实序列化函数，不连接 LSA 登录、不使用任何真实账户密码。
int wmain(){
    const std::wstring sample=L" test-中文-密碼-123 ";
    for(auto scenario:{CPUS_LOGON,CPUS_UNLOCK_WORKSTATION}){
        CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION serialization{};
        if(FAILED(hilinka_unlock_pack(scenario,L"TESTDOMAIN",L"test-user",sample,&serialization)))return 1;
        auto* login=reinterpret_cast<KERB_INTERACTIVE_UNLOCK_LOGON*>(serialization.rgbSerialization);
        if(login->Logon.MessageType!=(scenario==CPUS_LOGON?KerbInteractiveLogon:KerbWorkstationUnlockLogon))return 2;
        auto read=[&](const UNICODE_STRING& field){auto offset=reinterpret_cast<size_t>(field.Buffer);if(offset+field.Length>serialization.cbSerialization)return std::wstring();return std::wstring(reinterpret_cast<wchar_t*>(serialization.rgbSerialization+offset),field.Length/sizeof(wchar_t));};
        if(read(login->Logon.LogonDomainName)!=L"TESTDOMAIN"||read(login->Logon.UserName)!=L"test-user")return 3;
        std::wstring protected_password=read(login->Logon.Password);if(protected_password.empty()||protected_password==sample)return 4;
        DWORD size=0;CredUnprotectW(FALSE,protected_password.data(),static_cast<DWORD>(protected_password.size()+1),nullptr,&size);
        if(!size)return 5;std::vector<wchar_t> plaintext(size);
        if(!CredUnprotectW(FALSE,protected_password.data(),static_cast<DWORD>(protected_password.size()+1),plaintext.data(),&size)||sample!=plaintext.data())return 6;
        SecureZeroMemory(plaintext.data(),plaintext.size()*sizeof(wchar_t));hilinka_clear_secret(protected_password);
        SecureZeroMemory(serialization.rgbSerialization,serialization.cbSerialization);CoTaskMemFree(serialization.rgbSerialization);
    }
    puts("PASS: Windows logon and unlock serialization preserve Unicode and spaces, and protect credentials");return 0;
}
