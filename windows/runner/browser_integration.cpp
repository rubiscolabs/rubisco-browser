#include "browser_integration.h"

#include <shellapi.h>
#include <shlwapi.h>

#include <cstring>
#include <cwchar>

#include "utils.h"

namespace {

// What the registry knows the app by.
constexpr wchar_t kAppName[] = L"Rubisco Browser";
constexpr wchar_t kAppKey[] = L"RubiscoBrowser";
constexpr wchar_t kUrlProgId[] = L"RubiscoBrowserURL";
constexpr wchar_t kHtmlProgId[] = L"RubiscoBrowserHTML";
constexpr wchar_t kMainWindowProperty[] = L"RubiscoBrowserMainWindow";
constexpr wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr ULONG_PTR kLinksMessage = 0x5242304C;  // Says a WM_COPYDATA is links.
constexpr DWORD kMaxUrlLength = 2084;

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty())
    return {};
  int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0)
    return {};
  std::wstring wide(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        wide.data(), length);
  return wide;
}

bool StartsWithIgnoringCase(const std::string& text, const char* prefix) {
  size_t length = std::char_traits<char>::length(prefix);
  return text.size() >= length &&
         ::_strnicmp(text.c_str(), prefix, length) == 0;
}

std::wstring ExecutablePath() {
  wchar_t path[MAX_PATH * 4];
  DWORD length = ::GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  return std::wstring(path, length);
}

bool SetString(const std::wstring& key, const wchar_t* name,
               const std::wstring& value) {
  return ::RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), name, REG_SZ,
                           value.c_str(),
                           static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
}

// Registers what a kind of link or file is opened with: a program ID, and the
// command that runs.
void RegisterProgId(const wchar_t* prog_id, const wchar_t* description,
                    bool is_url, const std::wstring& executable) {
  std::wstring base = std::wstring(L"Software\\Classes\\") + prog_id;
  SetString(base, nullptr, description);
  if (is_url)
    SetString(base, L"URL Protocol", L"");
  SetString(base + L"\\DefaultIcon", nullptr, executable + L",0");
  SetString(base + L"\\shell\\open\\command", nullptr,
            L"\"" + executable + L"\" \"%1\"");
}

}  // namespace

std::vector<std::string> LinksFromArguments(
    const std::vector<std::string>& arguments) {
  std::vector<std::string> links;
  for (const auto& argument : arguments) {
    if (argument.empty() || argument[0] == '-')
      continue;
    if (StartsWithIgnoringCase(argument, "http://") ||
        StartsWithIgnoringCase(argument, "https://") ||
        StartsWithIgnoringCase(argument, "file:")) {
      links.push_back(argument);
      continue;
    }
    // A file the system opened with the app, which is given by path.
    std::wstring path = Utf16FromUtf8(argument);
    if (path.empty() || !::PathFileExistsW(path.c_str()))
      continue;
    wchar_t full[MAX_PATH * 4];
    DWORD length = ::GetFullPathNameW(path.c_str(), ARRAYSIZE(full), full, nullptr);
    if (length == 0 || length >= ARRAYSIZE(full))
      continue;
    wchar_t url[kMaxUrlLength];
    DWORD url_length = ARRAYSIZE(url);
    if (SUCCEEDED(::UrlCreateFromPathW(full, url, &url_length, 0)))
      links.push_back(Utf8FromUtf16(url));
  }
  return links;
}

bool WantsSingleInstance() {
  return ::GetEnvironmentVariableW(L"RUBISCO_NEW_INSTANCE", nullptr, 0) == 0;
}

void MarkAsMainWindow(HWND window) {
  ::SetPropW(window, kMainWindowProperty, reinterpret_cast<HANDLE>(1));
}

HWND FindRunningWindow() {
  struct Search {
    HWND found = nullptr;
  } search;
  ::EnumWindows(
      [](HWND window, LPARAM lparam) -> BOOL {
        wchar_t class_name[64];
        if (!::GetClassNameW(window, class_name, ARRAYSIZE(class_name)) ||
            ::wcscmp(class_name, kWindowClassName) != 0)
          return TRUE;
        if (!::GetPropW(window, kMainWindowProperty))
          return TRUE;
        reinterpret_cast<Search*>(lparam)->found = window;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&search));
  return search.found;
}

bool SendLinksToWindow(HWND window, const std::vector<std::string>& links) {
  std::string joined;
  for (const auto& link : links) {
    joined += link;
    joined += '\n';
  }

  // The running instance may be minimised, or behind others.
  if (::IsIconic(window))
    ::ShowWindow(window, SW_RESTORE);
  ::SetForegroundWindow(window);

  if (joined.empty())
    return true;
  COPYDATASTRUCT data = {};
  data.dwData = kLinksMessage;
  data.cbData = static_cast<DWORD>(joined.size());
  data.lpData = joined.data();
  DWORD_PTR result = 0;
  // Not SendMessage: it would wait for as long as the other process is busy.
  return ::SendMessageTimeoutW(window, WM_COPYDATA, 0,
                               reinterpret_cast<LPARAM>(&data),
                               SMTO_ABORTIFHUNG, 5000, &result) != 0;
}

bool IsLinksMessage(LPARAM lparam) {
  auto* data = reinterpret_cast<COPYDATASTRUCT*>(lparam);
  return data && data->dwData == kLinksMessage;
}

std::vector<std::string> LinksFromCopyData(LPARAM lparam) {
  std::vector<std::string> links;
  auto* data = reinterpret_cast<COPYDATASTRUCT*>(lparam);
  if (!data || data->dwData != kLinksMessage || !data->lpData)
    return links;
  std::string text(static_cast<const char*>(data->lpData), data->cbData);
  size_t start = 0;
  while (start < text.size()) {
    size_t end = text.find('\n', start);
    if (end == std::string::npos)
      end = text.size();
    if (end > start)
      links.push_back(text.substr(start, end - start));
    start = end + 1;
  }
  return links;
}

bool IsDefaultBrowser() {
  for (const wchar_t* scheme : {L"http", L"https"}) {
    std::wstring key =
        std::wstring(L"Software\\Microsoft\\Windows\\Shell\\Associations\\"
                     L"UrlAssociations\\") +
        scheme + L"\\UserChoice";
    wchar_t prog_id[256] = {};
    DWORD size = sizeof(prog_id);
    if (::RegGetValueW(HKEY_CURRENT_USER, key.c_str(), L"ProgId",
                       RRF_RT_REG_SZ, nullptr, prog_id, &size) != ERROR_SUCCESS)
      return false;
    if (::wcscmp(prog_id, kUrlProgId) != 0)
      return false;
  }
  return true;
}

void RequestDefaultBrowser() {
  std::wstring executable = ExecutablePath();
  if (executable.empty())
    return;

  RegisterProgId(kUrlProgId, L"Rubisco Browser URL", true, executable);
  RegisterProgId(kHtmlProgId, L"Rubisco Browser HTML Document", false,
                 executable);

  // What Windows lists as a browser the user may choose.
  std::wstring client =
      std::wstring(L"Software\\Clients\\StartMenuInternet\\") + kAppKey;
  std::wstring capabilities = client + L"\\Capabilities";
  SetString(client, nullptr, kAppName);
  SetString(client + L"\\DefaultIcon", nullptr, executable + L",0");
  SetString(client + L"\\shell\\open\\command", nullptr,
            L"\"" + executable + L"\"");
  SetString(capabilities, L"ApplicationName", kAppName);
  SetString(capabilities, L"ApplicationDescription",
            L"A web browser built on the Ladybird engine.");
  SetString(capabilities + L"\\URLAssociations", L"http", kUrlProgId);
  SetString(capabilities + L"\\URLAssociations", L"https", kUrlProgId);
  for (const wchar_t* extension : {L".htm", L".html", L".xhtml", L".shtml"}) {
    SetString(capabilities + L"\\FileAssociations", extension, kHtmlProgId);
  }
  SetString(L"Software\\RegisteredApplications", kAppName, capabilities);

  // Windows does not let a program choose itself: the user does, in the
  // settings, which are opened at the browsers.
  ::ShellExecuteW(nullptr, L"open", L"ms-settings:defaultapps", nullptr, nullptr,
                  SW_SHOWNORMAL);
}
