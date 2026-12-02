#pragma once

#include <dlfcn.h>
#include <stdlib.h>
#include <string>

// Where Ladybird's resources are: in LadybirdKit's own bundle, which the app and
// each of its extensions load from the same place.
inline std::string ladybird_ios_resource_root()
{
    Dl_info info {};
    if (!dladdr(reinterpret_cast<void const*>(&ladybird_ios_resource_root), &info) || !info.dli_fname)
        return {};
    std::string path { info.dli_fname };
    auto slash = path.rfind('/');
    if (slash == std::string::npos)
        return {};
    return path.substr(0, slash) + "/Lagom";
}

// WebView::platform_init() reads this, in the app and in each helper.
inline void ladybird_ios_use_bundled_resources()
{
    auto root = ladybird_ios_resource_root();
    if (!root.empty())
        setenv("LADYBIRD_RESOURCE_ROOT", root.c_str(), 1);
}
