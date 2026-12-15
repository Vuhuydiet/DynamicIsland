#include "include/capi/cef_app_capi.h"
#include "include/cef_sandbox_mac.h"

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <vector>

int main(int argc, char **argv) {
    uint32_t length = 0;
    if (_NSGetExecutablePath(nullptr, &length) != -1) return 1;
    std::vector<char> path(length);
    if (_NSGetExecutablePath(path.data(), &length) != 0) return 1;
    const auto framework = std::filesystem::path(path.data()).parent_path() /
        "../../../Chromium Embedded Framework.framework";

    // Load the sandbox before the framework, matching the CEF macOS helper
    // startup sequence. Failure to initialize the sandbox aborts the helper.
    auto *sandbox = dlopen((framework / "Libraries/libcef_sandbox.dylib").c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!sandbox) {
        std::fprintf(stderr, "Cannot load Chromium sandbox: %s\n", dlerror());
        return 1;
    }
    auto initialize = reinterpret_cast<decltype(&cef_sandbox_initialize)>(dlsym(sandbox, "cef_sandbox_initialize"));
    auto destroy = reinterpret_cast<decltype(&cef_sandbox_destroy)>(dlsym(sandbox, "cef_sandbox_destroy"));
    if (!initialize || !destroy) return 1;
    auto *scope = initialize(argc, argv);
    if (!scope) return 1;

    auto *library = dlopen((framework / "Chromium Embedded Framework").c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        std::fprintf(stderr, "Cannot load Chromium framework: %s\n", dlerror());
        destroy(scope);
        return 1;
    }
    auto apiHash = reinterpret_cast<decltype(&cef_api_hash)>(dlsym(library, "cef_api_hash"));
    auto execute = reinterpret_cast<decltype(&cef_execute_process)>(dlsym(library, "cef_execute_process"));
    const char *version = apiHash ? apiHash(CEF_API_VERSION, 0) : nullptr;
    int status = 1;
    if (execute && version && std::strcmp(version, CEF_API_HASH_PLATFORM) == 0) {
        cef_main_args_t arguments{argc, argv};
        status = execute(&arguments, nullptr, nullptr);
    }
    destroy(scope);
    return status;
}
