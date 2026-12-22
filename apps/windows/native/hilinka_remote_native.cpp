#include <windows.h>
#include <objbase.h>
#include <filesystem>
#include <mutex>
#include <string>
#include <vector>
#include <hostfxr.h>
#include <coreclr_delegates.h>
#include <nethost.h>

using CreateFn = void* (__cdecl*)(const char*, const char*);
using ActionFn = char* (__cdecl*)(void*, const char*);
using DestroyFn = void (__cdecl*)(void*);
static CreateFn managed_create = nullptr;
static ActionFn managed_action = nullptr;
static DestroyFn managed_destroy = nullptr;
static std::once_flag initialize_once;
static std::string initialize_error;

// 只加载同目录内的组件与官方 .NET host，不注册服务，不启动第二个客户端进程。
static void initialize_native() {
    HMODULE module = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
        reinterpret_cast<LPCWSTR>(&initialize_native), &module);
    std::vector<wchar_t> path(32768);
    auto length = GetModuleFileNameW(module, path.data(), static_cast<DWORD>(path.size()));
    if (!length || length >= path.size()) { initialize_error = "Cannot locate native component."; return; }
    const auto root = std::filesystem::path(path.data()).parent_path();
    const auto nethost = LoadLibraryExW((root / L"nethost.dll").c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!nethost) { initialize_error = "Cannot load bundled nethost.dll."; return; }
    const auto find_host = reinterpret_cast<decltype(&get_hostfxr_path)>(GetProcAddress(nethost, "get_hostfxr_path"));
    if (!find_host) { initialize_error = "Invalid .NET host library."; return; }
    size_t count = path.size();
    if (find_host(path.data(), &count, nullptr) != 0) { initialize_error = "Microsoft .NET Desktop Runtime 8 or later is required."; return; }
    const auto host = LoadLibraryExW(path.data(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!host) { initialize_error = "Cannot load .NET hostfxr."; return; }
    const auto init = reinterpret_cast<hostfxr_initialize_for_runtime_config_fn>(GetProcAddress(host, "hostfxr_initialize_for_runtime_config"));
    const auto delegate = reinterpret_cast<hostfxr_get_runtime_delegate_fn>(GetProcAddress(host, "hostfxr_get_runtime_delegate"));
    const auto close = reinterpret_cast<hostfxr_close_fn>(GetProcAddress(host, "hostfxr_close"));
    if (!init || !delegate || !close) { initialize_error = "Invalid hostfxr exports."; return; }
    hostfxr_handle context = nullptr;
    const auto result = init((root / L"OpenUU.runtimeconfig.json").c_str(), nullptr, &context);
    if (result < 0 || !context) { initialize_error = ".NET Desktop Runtime initialization failed: " + std::to_string(result); return; }
    load_assembly_and_get_function_pointer_fn load = nullptr;
    const auto loaded = delegate(context, hdt_load_assembly_and_get_function_pointer, reinterpret_cast<void**>(&load));
    close(context);
    if (loaded != 0 || !load) { initialize_error = "Cannot obtain managed component loader."; return; }
    const auto assembly = root / L"OpenUU.dll";
    const wchar_t* type = L"OpenUU.HiLinkaNative.HiLinkaNativeRuntime, OpenUU";
    if (load(assembly.c_str(), type, L"Create", UNMANAGEDCALLERSONLY_METHOD, nullptr, reinterpret_cast<void**>(&managed_create)) != 0 ||
        load(assembly.c_str(), type, L"Action", UNMANAGEDCALLERSONLY_METHOD, nullptr, reinterpret_cast<void**>(&managed_action)) != 0 ||
        load(assembly.c_str(), type, L"Destroy", UNMANAGEDCALLERSONLY_METHOD, nullptr, reinterpret_cast<void**>(&managed_destroy)) != 0) {
        managed_create = nullptr; initialize_error = "Cannot load HiLinka native managed entry points.";
    }
}

extern "C" __declspec(dllexport) void* __cdecl hilinka_desktop_create(const char* directory, const char* name) {
    try { std::call_once(initialize_once, initialize_native); return managed_create ? managed_create(directory, name) : nullptr; }
    catch (...) { return nullptr; }
}
extern "C" __declspec(dllexport) char* __cdecl hilinka_desktop_action(void* handle, const char* request) {
    return managed_action && handle ? managed_action(handle, request) : nullptr;
}
extern "C" __declspec(dllexport) void __cdecl hilinka_desktop_free_string(char* pointer) { CoTaskMemFree(pointer); }
extern "C" __declspec(dllexport) void __cdecl hilinka_desktop_destroy(void* handle) { if (managed_destroy && handle) managed_destroy(handle); }
