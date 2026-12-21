#include "engine.h"
#include "LibWebView/Application.h"
#include <map>
#include <cstdio>
#include <atomic>
#include <ctime>
#include <chrono>
#include <cstdlib>
#include <cerrno>
#include <memory>
#include <mutex>
#include <thread>
#include <stdint.h>
#include <stdlib.h>
#include <string>
#include <string.h>

// Platform-specific backend header.  All __APPLE__ ifdefs live here and
// in the on_ready_to_paint lambda — nowhere else in this file.
#ifdef __APPLE__
#include "platform/macos_view_backend.h"
#if defined(AK_OS_IOS)
#include "../ios/native/resource_root.h"
#endif
#include <IOSurface/IOSurfaceRef.h>
#elif defined(_WIN32)
#include "platform/windows_view_backend.h"
#else
#include "platform/linux_view_backend.h"
#endif

#ifdef __ANDROID__
#include <LibCore/EventLoopImplementationUnix.h>
#include <android/hardware_buffer.h>
#include <android/log.h>
#include <android/looper.h>
#include <unistd.h>
#endif

#ifdef __APPLE__
// For opening downloaded files with their default handler / revealing them in
// Finder (see open_download / show_download_in_folder).
#include <crt_externs.h>
#include <spawn.h>
#endif

#include <AK/Base64.h>
#include <AK/BitCast.h>
#include <AK/Error.h>
#include <AK/HashMap.h>
#include <AK/JsonArray.h>
#include <AK/JsonObject.h>
#include <AK/LexicalPath.h>
#include <AK/OwnPtr.h>
#include <AK/StringView.h>
#include <AK/Time.h>
#include <LibCore/Environment.h>
#include <LibCompositing/PictureInPictureControls.h>
#include <LibCore/EventLoop.h>
#include <LibCore/GeolocationProvider.h>
#include <LibCore/Promise.h>
#include <LibCore/ResourceImplementation.h>
#include <LibCore/ResourceImplementationFile.h>
#include <LibCore/System.h>
#include <LibCore/ThreadEventQueue.h>
#include <LibGfx/Bitmap.h>
#include <LibGfx/SharedImageBuffer.h>
#include <LibGfx/SystemTheme.h>
#include <LibMain/Main.h>
#include <LibURL/Parser.h>
#include <LibURL/URL.h>
#include <LibWebCommon/CSS/PreferredColorScheme.h>
#include <LibWebCommon/HTML/ActivateTab.h>
#include <LibWebCommon/HTML/VisibilityState.h>
#include <LibWebCommon/HTML/WebViewHints.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibWebCommon/Page/ViewportIsFullscreen.h>
#include <LibWebCommon/PixelUnits.h>
#include <LibWebCommon/WebView/Utilities.h>
#include <LibDatabase/Database.h>
#include <LibGfx/ImageFormats/PNGWriter.h>
#include <LibWebCommon/Clipboard/SystemClipboard.h>
#include <LibWebView/Application.h>
#include <LibWebView/BrowsingSession.h>
#include <LibWebView/CanonicalTraversable.h>
#include <LibWebView/ContextMenuRequest.h>
#include <LibWebView/Extension.h>
#include <LibWebView/ExtensionActions.h>
#include <LibWebView/ExtensionMenus.h>
#include <LibWebView/ExtensionPopup.h>
#include <LibWebView/ExtensionRegistry.h>
#include <LibWebView/ExtensionSidebar.h>
#include <LibWebView/ExtensionTabs.h>
#include <LibWebView/ExtensionToolbarIcons.h>
#include <LibWebView/FaviconStore.h>
#include <LibWebView/FileDownloader.h>
#include <LibWebView/HistoryDebug.h>
#include <LibWebView/AuthenticatorManager.h>
#include <LibWebView/PasskeyPrompts.h>
#include <LibWebView/HistoryStore.h>
#include <LibWebView/Options.h>
#include <LibWebView/PictureInPictureManager.h>
#include <LibWebView/PictureInPictureWindow.h>
#if defined(AK_OS_MACOS)
#include <LibWebView/NotificationBackendMacOS.h>
#endif
#include <LibWebView/SearchEngine.h>
#include <LibWebView/Settings.h>
#include <LibWebView/URL.h>
#include <LibWebView/Autocomplete.h>
#include <LibWebView/AutocompleteService.h>
#include <LibWebView/TabIndicators.h>
#include <LibWebView/Utilities.h>
#include <LibHTTP/HeaderList.h>
#include <LibRequests/Request.h>
#include <LibRequests/RequestClient.h>
#include <LibWebCommon/Loader/UserAgent.h>
#include <LibWebView/ViewImplementation.h>
#include <LibWebView/WebContentPage.h>
#include <LibWebView/WebUI.h>
#include <LibWebView/WebUI/ApplicationWebUI.h>
#if !defined(__APPLE__) && !defined(_WIN32)
#include <unistd.h>
#endif

#ifdef __ANDROID__
// How many frame buffers the plugin is drawing from. A buffer the compositor was
// told it may paint into again is not one it can be drawing from, so the
// release of one waits until none is (see FlutterViewImpl::release_backing_store).
static int s_frames_in_use = 0;
#endif

namespace WebView {
// The resource root the engine resolves `res/` out of; declared in
// LibWebCommon/WebView/Utilities.h.
}

int g_next_view_id = 1;
int g_active_view_id = -1;
// False until init_ladybird() has a fully initialized WebView::Application;
// every entry point that touches the engine checks it, so a failed or absent
// initialization degrades to no-ops instead of a null-application crash.
static bool g_engine_ready = false;

// Upstream 2026-11 moved the history and favicon stores out of LibWebView and
// into the browser's UI, which now owns them and records visits, titles and
// favicons itself. The engine is that UI for FlutterBird, so it owns the same
// stores here; the autocomplete ABI and the bookmark store (in bird_core, which
// reads these stores through the favicon lookup below) use them.
static AK::OwnPtr<WebView::FaviconStore> g_favicon_store;
static AK::OwnPtr<WebView::HistoryStore> g_history_store;
// Whether the History database was opened, and so has a folder for the
// omnibox to read it from on a thread of its own.
static bool g_history_is_persistent = false;

static void create_engine_stores() {
  auto const &paths = WebView::Application::profile().paths();

  if (WebView::Application::browser_options().disable_sql_database !=
      WebView::DisableSQLDatabase::No) {
    g_favicon_store = WebView::FaviconStore::create();
    g_history_store = WebView::HistoryStore::create_disabled();
    return;
  }

  // The History database is shared by the favicon and history stores, so
  // preflight both before applying either migration: a database written by a
  // newer build must be left untouched, as the Qt frontend does.
  auto created = [&]() -> ErrorOr<bool> {
    auto database = TRY(Database::Database::create(paths.data, "History"sv));
    auto favicons_outcome = TRY(WebView::FaviconStore::migrate_schema(
        database, Database::MigrationMode::CheckOnly));
    auto history_outcome = TRY(WebView::HistoryStore::migrate_schema(
        database, Database::MigrationMode::CheckOnly));
    if (favicons_outcome != Database::MigrationOutcome::Success ||
        history_outcome != Database::MigrationOutcome::Success)
      return false;
    if (TRY(WebView::FaviconStore::migrate_schema(database)) !=
        Database::MigrationOutcome::Success)
      return false;
    if (TRY(WebView::HistoryStore::migrate_schema(database)) !=
        Database::MigrationOutcome::Success)
      return false;

    g_favicon_store = TRY(WebView::FaviconStore::create(database));
    g_history_store = TRY(WebView::HistoryStore::create(database));
    g_history_is_persistent = true;
    return true;
  }();

  if (created.is_error() || !created.value()) {
    if (created.is_error())
      std::fprintf(stderr,
                   "[Ladybird] Unable to open the History database: %d\n",
                   created.error().code());
    g_favicon_store = WebView::FaviconStore::create();
    g_history_store = WebView::HistoryStore::create(*g_favicon_store);
  }
}

// ---------------------------------------------------------------------------
// about:history
//
// The page itself ships with Ladybird, but it has no data of its own: it asks
// its frontend for entries over the WebUI message channel and shows "Loading
// history..." until they arrive. Qt answers from UI/Qt/HistoryPage.cpp, going
// through the Hub; FlutterBird has no Hub, so the engine answers here, in
// process, from the same history store (see create_engine_stores()).
// ---------------------------------------------------------------------------
static constexpr size_t DEFAULT_HISTORY_PAGE_SIZE = 50;
static constexpr size_t MAX_HISTORY_PAGE_SIZE = 100;

// The open about:history pages, and whether each belongs to a private view.
static HashMap<u64, WebView::IsPrivate> g_history_pages;

static Optional<String>
history_site_key_for_entry(WebView::HistoryEntry const &entry) {
  auto parsed_url = URL::Parser::basic_parse(entry.url);
  if (!parsed_url.has_value())
    return {};

  if (!parsed_url->host().has_value() || parsed_url->host()->is_empty_host())
    return {};

  if (auto registrable_domain = parsed_url->host()->registrable_domain();
      registrable_domain.has_value())
    return registrable_domain.release_value();

  return MUST(String::from_utf8(parsed_url->serialized_host()));
}

static JsonObject serialize_history_entry(WebView::HistoryEntry const &entry) {
  String favicon_base64_png;
  if (entry.favicon_png.has_value()) {
    if (auto encoded = encode_base64(entry.favicon_png->bytes());
        !encoded.is_error())
      favicon_base64_png = encoded.release_value();
  }

  JsonObject serialized;
  serialized.set("url"sv, entry.url);
  serialized.set("title"sv, entry.title.value_or(String{}));
  serialized.set("faviconBase64Png"sv, move(favicon_base64_png));
  serialized.set("visitCount"sv, entry.visit_count);
  serialized.set("lastVisitedTime"sv,
                 entry.last_visited_time.milliseconds_since_epoch());
  serialized.set("siteKey"sv,
                 history_site_key_for_entry(entry).value_or(String{}));
  return serialized;
}

static void load_history_entries(u64 web_ui_id, WebView::IsPrivate is_private,
                                 JsonValue const &data) {
  if (!data.is_object())
    return;

  auto const &object = data.as_object();

  auto offset = object.get_integer<size_t>("offset"sv).value_or(0);
  auto limit = object.get_integer<size_t>("limit"sv);
  auto request_id = object.get_integer<i64>("requestId"sv).value_or(0);
  auto query = object.get_string("query"sv).value_or(String{});

  if (limit.has_value())
    limit = min(*limit, MAX_HISTORY_PAGE_SIZE);
  else
    limit = DEFAULT_HISTORY_PAGE_SIZE;

  // A private view keeps no history, so its page shows none of the normal
  // views' history either.
  Vector<WebView::HistoryEntry> entries;
  if (is_private == WebView::IsPrivate::No && g_history_store)
    entries = g_history_store->list_entries(query, offset, *limit + 1);
  auto has_more = entries.size() > *limit;
  if (has_more)
    entries.resize(*limit);

  JsonArray serialized_entries;
  serialized_entries.ensure_capacity(entries.size());
  for (auto const &entry : entries)
    serialized_entries.must_append(serialize_history_entry(entry));

  JsonObject result;
  result.set("requestId"sv, request_id);
  result.set("query"sv, query);
  result.set("offset"sv, offset);
  result.set("hasMore"sv, has_more);
  result.set("entries"sv, move(serialized_entries));

  if (auto *web_ui = WebView::ApplicationWebUI::find(web_ui_id))
    web_ui->send_to_page("loadHistoryEntries"_string, move(result));
}

static Optional<URL::URL> history_url_from_message(JsonValue const &data) {
  if (!data.is_object())
    return {};
  auto url = data.as_object().get_string("url"sv);
  if (!url.has_value())
    return {};
  return URL::Parser::basic_parse(*url);
}

static void handle_history_page_message(u64 web_ui_id, String const &name,
                                        JsonValue const &data) {
  auto page = g_history_pages.get(web_ui_id);
  if (!page.has_value())
    return;

  if (name == "loadHistoryEntries"sv) {
    load_history_entries(web_ui_id, *page, data);
    return;
  }

  if (*page == WebView::IsPrivate::Yes || !g_history_store)
    return;

  if (name == "removeHistoryEntry"sv) {
    if (auto url = history_url_from_message(data); url.has_value())
      g_history_store->remove_entry_for_url(
          *url, WebView::RemoveHistoryEntryEngagements::Yes);
  } else if (name == "forgetHistorySite"sv) {
    if (auto url = history_url_from_message(data); url.has_value())
      g_history_store->remove_entries_for_same_site(*url);
  }
}

// Makes about:history a page this process answers. Without the callbacks, the
// page opens and its messages go nowhere.
static void register_history_page() {
  WebView::WebUI::add_application_page("history"_string, "History"_string);

  WebView::ApplicationWebUI::set_callbacks({
      .on_open =
          [](u64 id, String const &host, WebView::IsPrivate is_private) {
            if (host == "history"sv)
              g_history_pages.set(id, is_private);
          },
      .on_message =
          [](u64 id, String name, JsonValue data) {
            handle_history_page_message(id, name, data);
          },
      .on_close = [](u64 id) { g_history_pages.remove(id); },
  });
}

AskUserForDownloadPathCallback g_ask_user_for_download_path_callback = nullptr;
DisplayDownloadConfirmationDialogCallback
    g_display_download_confirmation_dialog_callback = nullptr;
DisplayErrorDialogCallback g_display_error_dialog_callback = nullptr;
GetClipboardTextCallback g_get_clipboard_text_callback = nullptr;
SetClipboardTextCallback g_set_clipboard_text_callback = nullptr;
ReadClipboardCallback g_read_clipboard_callback = nullptr;
// Reads of the system clipboard that the app has not answered yet.
static std::map<uint64_t, Function<void(Web::Clipboard::SystemClipboardItem)>>
    g_clipboard_reads;
static uint64_t g_next_clipboard_read_id = 1;

static Web::Clipboard::SystemClipboardItem plain_text_item(ByteString text) {
  return Web::Clipboard::SystemClipboardItem{{
      {
          .name = MUST(String::from_utf8("text/plain"sv)),
          .data = move(text),
      },
  }};
}
DownloadUpdateCallback g_download_update_callback = nullptr;
DownloadRemovedCallback g_download_removed_callback = nullptr;

#ifdef __ANDROID__
struct AndroidRuntimeConfig {
  ByteString resource_root;
  ByteString user_dir;
  ByteString native_library_dir;
  ByteString certificates_path;
  ByteString downloads_dir;

  bool is_valid() const {
    return !resource_root.is_empty() && !user_dir.is_empty();
  }
};

// Android discards a native process's stdout and stderr, and the engine reports
// most of what goes wrong through them (a frame that cannot be exported, a
// failed allocation), so a failure would leave no trace in logcat. Forward both
// to logcat under the tag "LadybirdStd". The helper processes inherit these
// descriptors, so what they print arrives here too.
static void forward_stdio_to_logcat() {
  static std::once_flag once;
  std::call_once(once, [] {
    int descriptors[2];
    if (pipe(descriptors) != 0)
      return;

    setvbuf(stdout, nullptr, _IOLBF, 0);
    setvbuf(stderr, nullptr, _IONBF, 0);
    if (dup2(descriptors[1], STDOUT_FILENO) < 0 ||
        dup2(descriptors[1], STDERR_FILENO) < 0) {
      close(descriptors[0]);
      close(descriptors[1]);
      return;
    }
    close(descriptors[1]);

    int read_descriptor = descriptors[0];
    std::thread([read_descriptor] {
      char buffer[1024];
      std::string pending;
      ssize_t count;
      while ((count = read(read_descriptor, buffer, sizeof(buffer))) > 0 ||
             (count < 0 && errno == EINTR)) {
        if (count < 0)
          continue;
        pending.append(buffer, static_cast<size_t>(count));
        size_t newline;
        while ((newline = pending.find('\n')) != std::string::npos) {
          pending[newline] = '\0';
          __android_log_write(ANDROID_LOG_INFO, "LadybirdStd", pending.c_str());
          pending.erase(0, newline + 1);
        }
        if (pending.size() > 4096) {
          __android_log_write(ANDROID_LOG_INFO, "LadybirdStd", pending.c_str());
          pending.clear();
        }
      }
    }).detach();
  });
}

static std::mutex g_android_runtime_mutex;
static AndroidRuntimeConfig g_android_runtime_config;

static AndroidRuntimeConfig snapshot_android_runtime_config() {
  std::lock_guard lock(g_android_runtime_mutex);
  return g_android_runtime_config;
}

extern "C" void configure_android_runtime(const char *resource_root,
                                          const char *user_dir,
                                          const char *native_library_dir,
                                          const char *certificates_path,
                                          const char *downloads_dir) {
  forward_stdio_to_logcat();
  std::lock_guard lock(g_android_runtime_mutex);
  g_android_runtime_config.resource_root =
      resource_root ? ByteString(resource_root) : ByteString{};
  g_android_runtime_config.user_dir =
      user_dir ? ByteString(user_dir) : ByteString{};
  g_android_runtime_config.native_library_dir =
      native_library_dir ? ByteString(native_library_dir) : ByteString{};
  g_android_runtime_config.certificates_path =
      certificates_path ? ByteString(certificates_path) : ByteString{};
  g_android_runtime_config.downloads_dir =
      downloads_dir ? ByteString(downloads_dir) : ByteString{};
}

static void apply_android_runtime_config(AndroidRuntimeConfig const &config) {
  auto const config_dir = ByteString::formatted("{}/config", config.user_dir);
  auto const data_dir = ByteString::formatted("{}/userdata", config.user_dir);
  auto const runtime_dir = ByteString::formatted("{}/runtime", config.user_dir);
  auto const cache_dir = ByteString::formatted("{}/cache", config.user_dir);

  MUST(Core::Environment::set("LADYBIRD_RESOURCE_ROOT"sv, config.resource_root,
                              Core::Environment::Overwrite::Yes));
  MUST(Core::Environment::set("HOME"sv, config.user_dir,
                              Core::Environment::Overwrite::Yes));
  MUST(Core::Environment::set("XDG_CONFIG_HOME"sv, config_dir,
                              Core::Environment::Overwrite::Yes));
  MUST(Core::Environment::set("XDG_DATA_HOME"sv, data_dir,
                              Core::Environment::Overwrite::Yes));
  MUST(Core::Environment::set("XDG_RUNTIME_DIR"sv, runtime_dir,
                              Core::Environment::Overwrite::Yes));
  MUST(Core::Environment::set("TMPDIR"sv, cache_dir,
                              Core::Environment::Overwrite::Yes));

  if (!config.downloads_dir.is_empty()) {
    MUST(Core::Environment::set("XDG_DOWNLOAD_DIR"sv, config.downloads_dir,
                                Core::Environment::Overwrite::Yes));
  }

  if (!config.certificates_path.is_empty()) {
    MUST(Core::Environment::set("SSL_CERT_FILE"sv, config.certificates_path,
                                Core::Environment::Overwrite::Yes));
  }

  if (!config.native_library_dir.is_empty()) {
    if (auto existing_library_path =
            Core::Environment::get("LD_LIBRARY_PATH"sv);
        existing_library_path.has_value()) {
      MUST(Core::Environment::set(
          "LD_LIBRARY_PATH"sv,
          ByteString::formatted("{}:{}", config.native_library_dir,
                                *existing_library_path),
          Core::Environment::Overwrite::Yes));
    } else {
      MUST(Core::Environment::set("LD_LIBRARY_PATH"sv,
                                  config.native_library_dir,
                                  Core::Environment::Overwrite::Yes));
    }
  }

  WebView::s_ladybird_resource_root = config.resource_root;
  Core::ResourceImplementation::install(make<Core::ResourceImplementationFile>(
      MUST(String::from_byte_string(config.resource_root))));
}
#else
extern "C" void configure_android_runtime(const char *, const char *,
                                          const char *, const char *,
                                          const char *) {}
#endif

// ---------------------------------------------------------------------------
// Platform backend factory
// ---------------------------------------------------------------------------

static std::unique_ptr<ViewBackend> create_view_backend() {
#ifdef __APPLE__
  return std::make_unique<MacOSViewBackend>();
#elif defined(_WIN32)
  return std::make_unique<WindowsViewBackend>();
#else
  return std::make_unique<LinuxViewBackend>();
#endif
}

#ifdef __ANDROID__
// The fastest the screen refreshes, as the plugin reports it.
static double s_android_refresh_rate = 0.0;

// An AHardwareBuffer the plugin owns and refills with each presented frame,
// replaced whenever the frame size changes.
class AndroidFrameBuffer {
public:
  AndroidFrameBuffer(AHardwareBuffer *buffer, Gfx::IntSize size)
      : m_buffer(buffer), m_size(size) {}
  ~AndroidFrameBuffer() {
    if (m_buffer)
      AHardwareBuffer_release(m_buffer);
  }
  AK_MAKE_NONCOPYABLE(AndroidFrameBuffer);
  AK_MAKE_NONMOVABLE(AndroidFrameBuffer);
  AK_ALLOC_WITH_KMALLOC;

public:
  AHardwareBuffer *buffer() const { return m_buffer; }
  Gfx::IntSize size() const { return m_size; }

private:
  AHardwareBuffer *m_buffer{nullptr};
  Gfx::IntSize m_size;
};
#endif

// ---------------------------------------------------------------------------
// Location
// ---------------------------------------------------------------------------

static GeolocationWantedCallback g_geolocation_wanted_callback = nullptr;

#ifdef __ANDROID__
// The engine has no location source of its own on Android. So this one says
// when positions are wanted, and is handed them as the app gets them.
class AndroidGeolocationProvider;
static AndroidGeolocationProvider *g_geolocation_provider = nullptr;

class AndroidGeolocationProvider final : public Core::GeolocationProvider {
public:
  AK_ALLOC_WITH_KMALLOC;

  AndroidGeolocationProvider() { g_geolocation_provider = this; }
  virtual ~AndroidGeolocationProvider() override {
    if (g_geolocation_provider == this)
      g_geolocation_provider = nullptr;
  }

  virtual ErrorOr<RequestId, Core::GeolocationError>
  request_current_position(SuccessCallback on_success,
                           ErrorCallback on_error) override {
    if (!g_geolocation_wanted_callback)
      return no_host();
    auto id = m_next_id++;
    m_requests.set(id, make_listener(move(on_success), move(on_error)));
    g_geolocation_wanted_callback(true);
    return id;
  }

  virtual void cancel_current_position_request(RequestId id) override {
    if (m_requests.remove(id))
      stop_if_idle();
  }

  virtual ErrorOr<WatchId, Core::GeolocationError>
  start_watching_position(SuccessCallback on_success,
                          ErrorCallback on_error) override {
    if (!g_geolocation_wanted_callback)
      return no_host();
    auto id = m_next_id++;
    m_watches.set(id, make_listener(move(on_success), move(on_error)));
    g_geolocation_wanted_callback(true);
    return id;
  }

  virtual void stop_watching_position(WatchId id) override {
    if (m_watches.remove(id))
      stop_if_idle();
  }

  void did_get_position(Core::GeolocationCoordinates const &coordinates) {
    auto requests = move(m_requests);
    // A listener may stop a watch, this one or another, as it is told.
    auto watch_ids = m_watches.keys();
    for (auto &request : requests)
      request.value->on_success(coordinates);
    for (auto id : watch_ids) {
      if (auto watch = m_watches.get(id); watch.has_value()) {
        NonnullRefPtr<Listener> listener = **watch;
        listener->on_success(coordinates);
      }
    }
    stop_if_idle();
  }

  void did_fail(Core::GeolocationError const &error) {
    auto requests = move(m_requests);
    auto watch_ids = m_watches.keys();
    for (auto &request : requests)
      request.value->on_error(error);
    for (auto id : watch_ids) {
      if (auto watch = m_watches.get(id); watch.has_value()) {
        NonnullRefPtr<Listener> listener = **watch;
        // A refusal ends a watch. Anything else it may get past.
        if (error.type == Core::GeolocationError::Type::PermissionDenied)
          m_watches.remove(id);
        listener->on_error(error);
      }
    }
    stop_if_idle();
  }

private:
  struct Listener : public RefCounted<Listener> {
    SuccessCallback on_success;
    ErrorCallback on_error;
  };

  static NonnullRefPtr<Listener> make_listener(SuccessCallback on_success,
                                               ErrorCallback on_error) {
    auto listener = adopt_ref(*new Listener);
    listener->on_success = move(on_success);
    listener->on_error = move(on_error);
    return listener;
  }

  static Core::GeolocationError no_host() {
    return {Core::GeolocationError::Type::PositionUnavailable,
            "The app is not providing locations"_string};
  }

  void stop_if_idle() {
    if (m_requests.is_empty() && m_watches.is_empty() &&
        g_geolocation_wanted_callback)
      g_geolocation_wanted_callback(false);
  }

  u64 m_next_id{1};
  HashMap<u64, NonnullRefPtr<Listener>> m_requests;
  HashMap<u64, NonnullRefPtr<Listener>> m_watches;
};

// Has to be in place before the application is made, which refuses sites their
// requests for good if it finds nowhere to get a location from.
static void install_android_geolocation_provider() {
  Core::GeolocationProvider::set_provider_functions(
      []() -> ErrorOr<NonnullOwnPtr<Core::GeolocationProvider>> {
        return make<AndroidGeolocationProvider>();
      },
      []() { return true; });
}
#endif

// ---------------------------------------------------------------------------
// Permission prompts
// ---------------------------------------------------------------------------

// A prompt Flutter has been asked to show and has not answered yet.
struct PendingFlutterPrompt {
  int view_id;
  WebView::PermissionPromptRequest request;
  WebView::PermissionPromptCallback on_outcome;
};

static PictureInPictureAvailabilityCallback
    g_picture_in_picture_availability_callback = nullptr;
static FindInPageCallback g_find_in_page_callback = nullptr;
static DevToolsInspectCallback g_devtools_inspect_callback = nullptr;
// The port the DevTools server listens on, while it is on.
static int g_devtools_port = 0;

static HashMap<u64, PendingFlutterPrompt> g_pending_prompts;
static u64 g_next_prompt_id = 1;
static PermissionPromptRequestCallback g_permission_request_callback = nullptr;
static PermissionPromptCancelCallback g_permission_cancel_callback = nullptr;

static void ask_for_permission(int view_id,
                               WebView::PermissionPromptRequest const &request,
                               WebView::PermissionPromptCallback on_outcome) {
  if (!g_permission_request_callback) {
    on_outcome(Web::Permissions::PromptOutcome::Cancelled);
    return;
  }

  JsonObject description;
  description.set("name"sv, MUST(String::from_utf8(Web::Permissions::to_string(request.name))));
  description.set("origin"sv, request.top_level_origin.serialize());
  description.set("isFile"sv, request.is_file);
  description.set("showOsHint"sv, request.show_os_hint);
  description.set("systemDenied"sv, request.kind == WebView::PermissionPromptKind::SystemDeniedNotice);
  auto json = description.serialized().to_byte_string();

  auto prompt_id = g_next_prompt_id++;
  g_pending_prompts.set(prompt_id, PendingFlutterPrompt{view_id, request, move(on_outcome)});
  g_permission_request_callback(view_id, prompt_id, strdup(json.characters()));
}

// The engine answers for a prompt it withdraws, so ours is only forgotten.
static void withdraw_permission_prompt(int view_id,
                                       WebView::PermissionPromptRequest const &request) {
  Vector<u64> withdrawn;
  for (auto const &entry : g_pending_prompts) {
    if (entry.value.view_id == view_id && entry.value.request.is_same_request_as(request))
      withdrawn.append(entry.key);
  }
  for (auto prompt_id : withdrawn) {
    g_pending_prompts.remove(prompt_id);
    if (g_permission_cancel_callback)
      g_permission_cancel_callback(view_id, prompt_id);
  }
}

// ---------------------------------------------------------------------------
// FlutterViewImpl
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Passkeys
// ---------------------------------------------------------------------------

namespace {

PasskeyPromptCallback g_passkey_prompt_callback = nullptr;
PasskeyRequestCallback g_passkey_request_callback = nullptr;
uint64_t g_next_passkey_id = 1;

// The questions that are open, by the id the app answers them with.
struct OpenPasskeyPrompt {
  int view_id;
  Function<void(JsonObject const &)> answer;
};
std::map<uint64_t, OpenPasskeyPrompt> g_passkey_prompts;
std::map<uint64_t, Function<void(Optional<JsonObject> const &, StringView)>>
    g_passkey_requests;

void show_passkey_prompt(int view_id, JsonObject const &prompt,
                         Function<void(JsonObject const &)> answer = {}) {
  if (!g_passkey_prompt_callback)
    return;
  auto id = g_next_passkey_id++;
  if (answer)
    g_passkey_prompts[id] = {view_id, move(answer)};
  g_passkey_prompt_callback(
      id, view_id, strdup(prompt.serialized().to_byte_string().characters()));
}

// A question that is taken back is left without an answer.
void dismiss_passkey_prompts(int view_id) {
  for (auto it = g_passkey_prompts.begin(); it != g_passkey_prompts.end();) {
    if (it->second.view_id == view_id)
      it = g_passkey_prompts.erase(it);
    else
      ++it;
  }
}

String base64url(ReadonlyBytes bytes) {
  return MUST(encode_base64url(bytes, AK::OmitPadding::Yes));
}

Optional<ByteBuffer> bytes_of(JsonObject const &object, StringView key) {
  auto text = object.get_string(key);
  if (!text.has_value())
    return {};
  auto decoded = decode_base64url(text->bytes_as_string_view());
  if (decoded.is_error())
    return {};
  return decoded.release_value();
}

StringView name_of(Web::WebAuthentication::UserVerificationRequirement value) {
  using Requirement = Web::WebAuthentication::UserVerificationRequirement;
  if (value == Requirement::Required)
    return "required"sv;
  return value == Requirement::Discouraged ? "discouraged"sv : "preferred"sv;
}

JsonArray credential_descriptors(Vector<ByteBuffer> const &ids) {
  JsonArray descriptors;
  for (auto const &id : ids) {
    JsonObject descriptor;
    descriptor.set("type"sv, "public-key"sv);
    descriptor.set("id"sv, base64url(id));
    descriptors.must_append(move(descriptor));
  }
  return descriptors;
}

// PublicKeyCredentialCreationOptionsJSON.
JsonObject
creation_options(Web::WebAuthentication::MakeCredentialRequest const &request) {
  using Attachment = Web::WebAuthentication::AuthenticatorAttachment;
  using ResidentKey = Web::WebAuthentication::ResidentKeyRequirement;

  JsonObject relying_party;
  relying_party.set("id"sv, request.rp_id);
  relying_party.set("name"sv, request.rp_name.to_utf8());
  JsonObject user;
  user.set("id"sv, base64url(request.user_id));
  user.set("name"sv, request.user_name.to_utf8());
  user.set("displayName"sv, request.user_display_name.to_utf8());
  JsonArray parameters;
  for (auto algorithm : request.public_key_algorithms) {
    JsonObject parameter;
    parameter.set("type"sv, "public-key"sv);
    parameter.set("alg"sv, algorithm);
    parameters.must_append(move(parameter));
  }
  JsonObject selection;
  if (request.authenticator_attachment.has_value())
    selection.set("authenticatorAttachment"sv,
                  *request.authenticator_attachment == Attachment::Platform
                      ? "platform"sv
                      : "cross-platform"sv);
  selection.set("residentKey"sv,
                request.resident_key == ResidentKey::Required ? "required"sv
                : request.resident_key == ResidentKey::Preferred
                    ? "preferred"sv
                    : "discouraged"sv);
  selection.set("requireResidentKey"sv,
                request.resident_key == ResidentKey::Required);
  selection.set("userVerification"sv, name_of(request.user_verification));

  JsonObject options;
  options.set("rp"sv, move(relying_party));
  options.set("user"sv, move(user));
  options.set("challenge"sv, base64url(request.challenge));
  options.set("pubKeyCredParams"sv, move(parameters));
  options.set("excludeCredentials"sv,
              credential_descriptors(request.exclude_credential_ids));
  options.set("authenticatorSelection"sv, move(selection));
  options.set("attestation"sv, "none"sv);
  if (request.timeout.has_value())
    options.set("timeout"sv, *request.timeout);
  return options;
}

// PublicKeyCredentialRequestOptionsJSON.
JsonObject
assertion_options(Web::WebAuthentication::GetAssertionRequest const &request) {
  JsonObject options;
  options.set("challenge"sv, base64url(request.challenge));
  options.set("rpId"sv, request.rp_id);
  options.set("allowCredentials"sv,
              credential_descriptors(request.allow_credential_ids));
  options.set("userVerification"sv, name_of(request.user_verification));
  if (request.timeout.has_value())
    options.set("timeout"sv, *request.timeout);
  return options;
}

// The authenticator data inside an attestation object, which is CBOR: the byte
// string that follows the key "authData".
Optional<ByteBuffer> authenticator_data_of(ReadonlyBytes attestation) {
  static constexpr u8 key[] = {0x68, 'a', 'u', 't', 'h', 'D', 'a', 't', 'a'};
  for (size_t at = 0; at + sizeof(key) < attestation.size(); ++at) {
    if (memcmp(attestation.data() + at, key, sizeof(key)) != 0)
      continue;
    size_t offset = at + sizeof(key);
    u8 const head = attestation[offset++];
    if ((head >> 5) != 2)
      continue;
    size_t length = head & 0x1f;
    if (length >= 24) {
      if (length > 26)
        return {};
      size_t const length_bytes = 1u << (length - 24);
      if (offset + length_bytes > attestation.size())
        return {};
      length = 0;
      for (size_t i = 0; i < length_bytes; ++i)
        length = (length << 8) | attestation[offset++];
    }
    if (length > attestation.size() - offset)
      return {};
    auto copy = ByteBuffer::copy(attestation.slice(offset, length));
    if (copy.is_error())
      return {};
    return copy.release_value();
  }
  return {};
}

Web::WebAuthentication::AuthenticatorAttachment
attachment_of(JsonObject const &credential) {
  return credential.get_string("authenticatorAttachment"sv).value_or({}) ==
                 "cross-platform"sv
             ? Web::WebAuthentication::AuthenticatorAttachment::CrossPlatform
             : Web::WebAuthentication::AuthenticatorAttachment::Platform;
}

Web::WebAuthentication::AuthenticatorError
passkey_error(StringView name) {
  using Error = Web::WebAuthentication::AuthenticatorError;
  if (name == "InvalidStateError"sv)
    return Error::InvalidState;
  if (name == "SecurityError"sv)
    return Error::Security;
  if (name == "NotSupportedError"sv)
    return Error::NotSupported;
  if (name == "ConstraintError"sv)
    return Error::Constraint;
  return Error::NotAllowed;
}

Web::WebAuthentication::MakeCredentialResult
new_credential_from(JsonObject const &credential, ByteBuffer client_data,
                    bool is_resident_key) {
  auto const response = credential.get_object("response"sv);
  auto id = bytes_of(credential, "rawId"sv);
  if (!response.has_value() || !id.has_value())
    return Web::WebAuthentication::AuthenticatorError::NotAllowed;
  auto attestation = bytes_of(*response, "attestationObject"sv);
  if (!attestation.has_value())
    return Web::WebAuthentication::AuthenticatorError::NotAllowed;
  auto data = bytes_of(*response, "authenticatorData"sv);
  if (!data.has_value())
    data = authenticator_data_of(*attestation);
  if (!data.has_value())
    return Web::WebAuthentication::AuthenticatorError::NotAllowed;

  Web::WebAuthentication::MakeCredentialResponse made;
  // The hash of this is what the platform signed.
  made.client_data_json = move(client_data);
  made.credential_id = id.release_value();
  made.attestation_object = attestation.release_value();
  made.authenticator_data = data.release_value();
  made.public_key = bytes_of(*response, "publicKey"sv);
  made.public_key_algorithm =
      response->get_i32("publicKeyAlgorithm"sv).value_or(-7);
  if (auto transports = response->get_array("transports"sv);
      transports.has_value()) {
    transports->for_each([&](JsonValue const &transport) {
      if (transport.is_string())
        made.transports.append(transport.as_string());
    });
  }
  made.authenticator_attachment = attachment_of(credential);
  made.is_resident_key = is_resident_key;
  return made;
}

Web::WebAuthentication::GetAssertionResult
assertion_from(JsonObject const &credential, ByteBuffer client_data) {
  auto const response = credential.get_object("response"sv);
  auto id = bytes_of(credential, "rawId"sv);
  if (!response.has_value() || !id.has_value())
    return Web::WebAuthentication::AuthenticatorError::NotAllowed;
  auto data = bytes_of(*response, "authenticatorData"sv);
  auto signature = bytes_of(*response, "signature"sv);
  if (!data.has_value() || !signature.has_value())
    return Web::WebAuthentication::AuthenticatorError::NotAllowed;

  Web::WebAuthentication::GetAssertionResponse assertion;
  assertion.client_data_json = move(client_data);
  assertion.credential_id = id.release_value();
  assertion.authenticator_data = data.release_value();
  assertion.signature = signature.release_value();
  assertion.user_handle = bytes_of(*response, "userHandle"sv);
  assertion.authenticator_attachment = attachment_of(credential);
  return assertion;
}

void send_passkey_request(StringView type, URL::Origin const &origin,
                          ByteBuffer const &client_data, JsonObject options,
                          Function<void(Optional<JsonObject> const &,
                                        StringView)>
                              answer) {
  if (!g_passkey_request_callback) {
    answer({}, "NotAllowedError"sv);
    return;
  }
  JsonObject request;
  request.set("origin"sv, origin.serialize());
  request.set("clientDataJson"sv, base64url(client_data));
  request.set("request"sv, move(options));
  auto id = g_next_passkey_id++;
  g_passkey_requests[id] = move(answer);
  g_passkey_request_callback(
      id, strdup(ByteString(type).characters()),
      strdup(request.serialized().to_byte_string().characters()));
}

void use_platform_passkeys() {
  WebView::AuthenticatorManager::SystemAuthenticator system;
  system.make_credential =
      [](WebView::AuthenticatorManager::Caller const &caller,
         Web::WebAuthentication::MakeCredentialRequest const &request,
         ByteBuffer client_data,
         Function<void(Web::WebAuthentication::MakeCredentialResult)> done) {
        bool const is_resident_key =
            request.resident_key !=
            Web::WebAuthentication::ResidentKeyRequirement::Discouraged;
        send_passkey_request(
            "create"sv, caller.origin, client_data, creation_options(request),
            [client_data, is_resident_key, done = move(done)](
                Optional<JsonObject> const &credential, StringView error) {
              if (!credential.has_value())
                done(passkey_error(error));
              else
                done(new_credential_from(
                    *credential, MUST(ByteBuffer::copy(client_data)),
                    is_resident_key));
            });
      };
  system.get_assertion =
      [](WebView::AuthenticatorManager::Caller const &caller,
         Web::WebAuthentication::GetAssertionRequest const &request,
         ByteBuffer client_data,
         Function<void(Web::WebAuthentication::GetAssertionResult)> done) {
        send_passkey_request(
            "get"sv, caller.origin, client_data, assertion_options(request),
            [client_data, done = move(done)](
                Optional<JsonObject> const &credential, StringView error) {
              if (!credential.has_value())
                done(passkey_error(error));
              else
                done(assertion_from(*credential,
                                    MUST(ByteBuffer::copy(client_data))));
            });
      };
  WebView::AuthenticatorManager::the().set_system_authenticator(move(system));
}

StringView name_of(WebView::PasskeyChoiceKind kind) {
  switch (kind) {
  case WebView::PasskeyChoiceKind::Account:
    return "account"sv;
  case WebView::PasskeyChoiceKind::AccountOrSecurityKey:
    return "accountOrSecurityKey"sv;
  case WebView::PasskeyChoiceKind::AccountForFormControl:
    return "accountForFormControl"sv;
  case WebView::PasskeyChoiceKind::Authenticator:
    return "authenticator"sv;
  case WebView::PasskeyChoiceKind::OtherWaysToSignIn:
    return "otherWaysToSignIn"sv;
  case WebView::PasskeyChoiceKind::OtherWaysToCreate:
    return "otherWaysToCreate"sv;
  case WebView::PasskeyChoiceKind::PasskeysNotRead:
    return "passkeysNotRead"sv;
  }
  return "account"sv;
}

StringView name_of(WebView::PhonePromptState state) {
  switch (state) {
  case WebView::PhonePromptState::ShowsQRCode:
    return "showsQRCode"sv;
  case WebView::PhonePromptState::BluetoothIsOff:
    return "bluetoothIsOff"sv;
  case WebView::PhonePromptState::BluetoothIsNotAllowed:
    return "bluetoothIsNotAllowed"sv;
  case WebView::PhonePromptState::NoBluetooth:
    return "noBluetooth"sv;
  case WebView::PhonePromptState::Connecting:
    return "connecting"sv;
  case WebView::PhonePromptState::WaitingForUser:
    return "waitingForUser"sv;
  }
  return "showsQRCode"sv;
}

StringView name_of(WebView::PinPromptReason reason) {
  switch (reason) {
  case WebView::PinPromptReason::SecurityKeyRequired:
    return "securityKeyRequired"sv;
  case WebView::PinPromptReason::SecurityKeyWrong:
    return "securityKeyWrong"sv;
  case WebView::PinPromptReason::NewBrowserPin:
    return "newBrowserPin"sv;
  case WebView::PinPromptReason::BrowserPinRequired:
    return "browserPinRequired"sv;
  case WebView::PinPromptReason::BrowserPinWrong:
    return "browserPinWrong"sv;
  }
  return "securityKeyRequired"sv;
}

StringView name_of(WebView::PasskeyMessage message) {
  switch (message) {
  case WebView::PasskeyMessage::SecurityKeyHasNoPasskey:
    return "securityKeyHasNoPasskey"sv;
  case WebView::PasskeyMessage::SecurityKeyAlreadyHasPasskey:
    return "securityKeyAlreadyHasPasskey"sv;
  case WebView::PasskeyMessage::SecurityKeyPinBlocked:
    return "securityKeyPinBlocked"sv;
  case WebView::PasskeyMessage::SecurityKeyNotSupported:
    return "securityKeyNotSupported"sv;
  case WebView::PasskeyMessage::PhoneHasNoPasskey:
    return "phoneHasNoPasskey"sv;
  case WebView::PasskeyMessage::PhoneAlreadyHasPasskey:
    return "phoneAlreadyHasPasskey"sv;
  case WebView::PasskeyMessage::PhoneNotSupported:
    return "phoneNotSupported"sv;
  }
  return "securityKeyNotSupported"sv;
}

// ---------------------------------------------------------------------------
// Page prompts
//
// What a page asks of the user outside of its own contents: the dialogs of
// alert(), confirm() and prompt(), leaving the page, picking files, a colour or
// a date, the options of a <select>, and what a form says is wrong with a
// field. Each goes to the app as a JSON object with a "kind", and waits for the
// answer the kind asks for. A page whose question nobody can answer is given
// the answer a user who walked away would, so that it is never left waiting.
// ---------------------------------------------------------------------------

PagePromptCallback g_page_prompt_callback = nullptr;
uint64_t g_next_page_prompt_id = 1;

struct OpenPagePrompt {
  int view_id;
  // Whether the answer settles the question: a colour picker answers as the
  // user moves about in it, and the question stays open until the last.
  Function<bool(JsonObject const &)> answer;
};
std::map<uint64_t, OpenPagePrompt> g_page_prompts;

uint64_t show_page_prompt(int view_id, JsonObject prompt,
                      Function<bool(JsonObject const &)> answer = {}) {
  if (!g_page_prompt_callback)
    return 0;
  auto id = g_next_page_prompt_id++;
  if (answer)
    g_page_prompts[id] = {view_id, move(answer)};
  g_page_prompt_callback(
      id, view_id, strdup(prompt.serialized().to_byte_string().characters()));
  return id;
}

// Takes back one question, as when what asked it goes away.
void withdraw_page_prompt(int view_id, uint64_t id) {
  if (!id || !g_page_prompts.erase(id) || !g_page_prompt_callback)
    return;
  JsonObject prompt;
  prompt.set("kind"sv, "withdraw"sv);
  prompt.set("prompt"sv, id);
  show_page_prompt(view_id, move(prompt));
}

// Takes back what a view asked of the user, as the view goes.
void dismiss_page_prompts(int view_id) {
  bool had_any = false;
  for (auto it = g_page_prompts.begin(); it != g_page_prompts.end();) {
    if (it->second.view_id == view_id) {
      it = g_page_prompts.erase(it);
      had_any = true;
    } else {
      ++it;
    }
  }
  if (!had_any || !g_page_prompt_callback)
    return;
  JsonObject prompt;
  prompt.set("kind"sv, "dismiss"sv);
  show_page_prompt(view_id, move(prompt));
}

JsonObject select_option_json(Web::HTML::SelectItemOption const &option) {
  JsonObject object;
  object.set("type"sv, "option"sv);
  object.set("id"sv, option.id);
  object.set("label"sv, option.label.to_utf8());
  object.set("selected"sv, option.selected);
  object.set("disabled"sv, option.disabled);
  return object;
}

JsonArray select_items_json(Vector<Web::HTML::SelectItem> const &items) {
  JsonArray result;
  for (auto const &item : items) {
    item.visit(
        [&](Web::HTML::SelectItemOption const &option) {
          result.must_append(select_option_json(option));
        },
        [&](Web::HTML::SelectItemOptionGroup const &group) {
          JsonObject object;
          object.set("type"sv, "group"sv);
          object.set("label"sv, group.label.to_utf8());
          JsonArray options;
          for (auto const &option : group.items)
            options.must_append(select_option_json(option));
          object.set("items"sv, move(options));
          result.must_append(move(object));
        },
        [&](Web::HTML::SelectItemSeparator const &) {
          JsonObject object;
          object.set("type"sv, "separator"sv);
          result.must_append(move(object));
        },
        // A <datalist> suggestion belongs to the suggestions of an input, which
        // this dropdown is not; the app does not offer them yet.
        [&](Web::HTML::DataListSuggestion const &) {});
  }
  return result;
}

// What an <input type=file> accepts, as the MIME types and extensions of its
// accept attribute: "image/*" and ".pdf".
JsonArray file_filter_json(Web::HTML::FileFilter const &filter) {
  JsonArray accept;
  for (auto const &entry : filter.filters) {
    entry.visit(
        [&](Web::HTML::FileFilter::FileType type) {
          switch (type) {
          case Web::HTML::FileFilter::FileType::Audio:
            accept.must_append(MUST(String::from_utf8("audio/*"sv)));
            break;
          case Web::HTML::FileFilter::FileType::Image:
            accept.must_append(MUST(String::from_utf8("image/*"sv)));
            break;
          case Web::HTML::FileFilter::FileType::Video:
            accept.must_append(MUST(String::from_utf8("video/*"sv)));
            break;
          }
        },
        [&](Web::HTML::FileFilter::MimeType const &mime) {
          accept.must_append(mime.value.to_utf8());
        },
        [&](Web::HTML::FileFilter::Extension const &extension) {
          auto value = extension.value.to_utf8();
          if (value.is_empty())
            return;
          accept.must_append(value.bytes_as_string_view().starts_with('.')
                                 ? value
                                 : MUST(String::formatted(".{}", value)));
        });
  }
  return accept;
}

// ---------------------------------------------------------------------------
// Search suggestions
//
// WebView::Autocomplete asks the search engine what to suggest, and the
// application it is in has to say how a request is made and where the history
// is. Qt has the Hub make the request, and so does everything the UI asks of
// the network; here the engine is the UI, and asks the request server itself.
// ---------------------------------------------------------------------------

AutocompleteResultCallback g_autocomplete_callback = nullptr;
AK::OwnPtr<WebView::AutocompleteService> g_autocomplete_service;

class EngineAutocompleteHost final : public WebView::AutocompleteHost {
  AK_ALLOC_WITH_KMALLOC;

public:
  virtual WebView::AutocompleteService &autocomplete_service() override {
    return *g_autocomplete_service;
  }

  virtual WebView::Settings &autocomplete_settings() override {
    return WebView::Application::settings();
  }

  virtual void resolve_external_url_handler(
      URL::URL const &url,
      WebView::ExternalURLHandlerCallback callback) const override {
    WebView::Application::the().resolve_external_url_handler(
        url, move(callback));
  }

  virtual Function<void()> fetch_remote_suggestions(
      WebView::SearchEngine const &engine, String const &query,
      WebView::IsPrivate is_private,
      Function<void(RemoteResponse)> on_response) override {
    auto finish = std::make_shared<Function<void(RemoteResponse)>>(
        move(on_response));
    auto cancelled = std::make_shared<bool>(false);

    // The answer never comes before this returns, so the caller has the means
    // to cancel it by then.
    auto fail = [finish, cancelled] {
      Core::deferred_invoke([finish, cancelled] {
        if (!*cancelled)
          (*finish)({.had_network_error = true});
      });
      return Function<void()>([cancelled] { *cancelled = true; });
    };

    auto url = engine.suggestions_url_for_query(query);
    if (!url.has_value())
      return fail();

    auto headers = HTTP::HeaderList::create();
    headers->set({"User-Agent"sv, Web::default_user_agent});

    RefPtr<Requests::Request> request;
    if (auto client = WebView::Application::request_server_client(is_private);
        !client.is_error())
      request = client.value()->start_request(
          "GET"sv, *url, HTTP::Cookie::SameSiteContext::same_site(), *headers,
          {}, HTTP::CacheMode::Default,
          HTTP::Cookie::IncludeCredentials::Yes);
    if (!request)
      return fail();

    auto id = m_next_request_id++;
    request->set_buffered_request_finished_callback(
        [this, id, finish, cancelled](
            u64, Requests::RequestTimingInfo const &,
            Optional<Requests::NetworkError> const &network_error,
            NonnullRefPtr<HTTP::HeaderList> response_headers,
            Optional<u32> response_code, Optional<String> const &,
            Requests::CacheState, Core::ImmutableBytes payload) {
          if (!*cancelled)
            (*finish)({
                .had_network_error = network_error.has_value(),
                .response_code = response_code,
                .content_type = response_headers->get("Content-Type"sv),
                .body = MUST(ByteBuffer::copy(payload.bytes())),
            });
          // A request cannot be destroyed from inside its own callback.
          Core::deferred_invoke([this, id] { m_requests.erase(id); });
        });
    m_requests.insert({id, request.release_nonnull()});

    return [this, id, cancelled] {
      *cancelled = true;
      auto it = m_requests.find(id);
      if (it == m_requests.end())
        return;
      auto request = it->second;
      m_requests.erase(it);
      request->stop();
    };
  }

private:
  std::map<uint64_t, NonnullRefPtr<Requests::Request>> m_requests;
  uint64_t m_next_request_id = 1;
};

AK::OwnPtr<EngineAutocompleteHost> g_autocomplete_host;
// One for each view that has asked, as each omnibox has its own.
std::map<int, AK::OwnPtr<WebView::Autocomplete>> g_autocompletes;

StringView name_of(WebView::AutocompleteSuggestionSource source) {
  switch (source) {
  case WebView::AutocompleteSuggestionSource::LiteralURL:
    return "literalUrl"sv;
  case WebView::AutocompleteSuggestionSource::WebUI:
    return "webUi"sv;
  case WebView::AutocompleteSuggestionSource::History:
    return "history"sv;
  case WebView::AutocompleteSuggestionSource::Bookmark:
    return "bookmark"sv;
  case WebView::AutocompleteSuggestionSource::Adaptive:
    return "adaptive"sv;
  case WebView::AutocompleteSuggestionSource::Search:
    return "search"sv;
  case WebView::AutocompleteSuggestionSource::RemoteURL:
    return "remoteUrl"sv;
  case WebView::AutocompleteSuggestionSource::ChooseSearchEngine:
    return "chooseSearchEngine"sv;
  }
  return "search"sv;
}

JsonObject suggestion_json(WebView::AutocompleteSuggestion const &suggestion) {
  JsonObject object;
  object.set("source"sv, name_of(suggestion.source));
  object.set("text"sv, suggestion.text);
  object.set("display"sv,
             WebView::autocomplete_suggestion_display_text(suggestion));
  if (suggestion.title.has_value())
    object.set("title"sv, *suggestion.title);
  if (suggestion.subtitle.has_value())
    object.set("subtitle"sv, *suggestion.subtitle);
  object.set("isVerbatim"sv, suggestion.is_verbatim);
  object.set("relevance"sv, suggestion.relevance);
  return object;
}

} // namespace

// The omnibox reads the history on a thread of its own, with a connection of
// its own, and so is given the folder the database is in.
static void create_engine_autocomplete() {
  Optional<ByteString> history_directory;
  if (g_history_is_persistent)
    history_directory = WebView::Application::profile().paths().data;
  g_autocomplete_service = make<WebView::AutocompleteService>(
      Core::EventLoop::current(), move(history_directory));
  g_autocomplete_host = make<EngineAutocompleteHost>();
}

class FlutterViewImpl final : public WebView::ViewImplementation {
  AK_ALLOC_WITH_KMALLOC;

public:
  static constexpr double kDefaultRefreshRate = 60.0;

  enum class MacFrameSource {
    Unknown,
    IOSurface,
    BitmapFallback,
  };

  static ErrorOr<NonnullOwnPtr<FlutterViewImpl>> create(int view_id) {
    return adopt_nonnull_own_or_enomem(new (std::nothrow)
                                           FlutterViewImpl(view_id));
  }

  int m_view_id;
  double m_zoom{1.0};
  bool m_desktop_site{false};

  // The hash the engine's stores know the current page's favicon by. Guarded by
  // m_info_mutex because the C ABI reads it from Flutter's thread.
  Optional<String> m_favicon_hash;

  // The link the page is making to the selected text, for the context menu's
  // "Copy Link to Highlight".
  Optional<URL::URL> m_link_to_highlight;

  Optional<String> favicon_hash() {
    std::lock_guard lock(m_info_mutex);
    return m_favicon_hash;
  }

  // Viewport dimensions — updated by resize() so viewport_size() always
  // returns the currently-requested render size, not the last painted size.
  int m_viewport_width{800};
  int m_viewport_height{600};

  // Platform rendering backend (LinuxViewBackend / MacOSViewBackend).
  std::unique_ptr<ViewBackend> m_backend;
  uint64_t m_debug_paint_event_count{0};
#ifdef __ANDROID__
  uint64_t m_android_paint_notifications{0};
#endif
  Optional<u64> m_display_id;
  double m_display_refresh_rate{kDefaultRefreshRate};
  Gfx::IntSize m_screen_size;
  static inline Gfx::IntSize s_last_screen_size;

#ifdef __APPLE__
  MacFrameSource m_last_mac_frame_source{MacFrameSource::Unknown};
#endif

  // Mutex for the non-frame callbacks (URL, title, favicon, loading state).
  std::mutex m_info_mutex;

  UrlChangeCallback m_url_change_callback = nullptr;
  TitleChangeCallback m_title_change_callback = nullptr;
  FaviconChangeCallback m_favicon_change_callback = nullptr;
  CrossSiteNavigationCallback m_cross_site_navigation_callback = nullptr;
  LoadingStateChangeCallback m_loading_state_change_callback = nullptr;
  CursorChangeCallback m_cursor_change_callback = nullptr;
  ContextMenuRequestCallback m_context_menu_request_callback = nullptr;
  NewWebViewCallback m_new_web_view_callback = nullptr;
  CloseViewCallback m_close_view_callback = nullptr;
  bool m_closed_by_page = false;
  InputCaretRectChangeCallback m_input_caret_rect_change_callback = nullptr;
  FullscreenChangeCallback m_fullscreen_change_callback = nullptr;
  CrashStateCallback m_crash_state_callback = nullptr;
  TabIndicatorCallback m_tab_indicator_callback = nullptr;
  UnhandledKeyCallback m_unhandled_key_callback = nullptr;
  PointerLockCallback m_pointer_lock_callback = nullptr;
  // Where the pointer last was, and while it is locked where it was taken and
  // where the mouse has since wandered to: events keep happening where it was
  // taken, and how the mouse wanders is what the page reads as movement.
  Web::DevicePixelPoint m_last_pointer_position{};
  bool m_pointer_locked = false;
  Web::DevicePixelPoint m_locked_position{};
  double m_locked_wander_x = 0;
  double m_locked_wander_y = 0;
  TouchResultCallback m_touch_result_callback = nullptr;
  NavigationHistoryChangeCallback m_navigation_history_change_callback =
      nullptr;

  std::mutex m_context_menu_mutex;

  // What one context menu item does; the token Flutter hands back names it.
  struct ContextMenuAction {
    bool enabled { true };
    Function<void()> activate;
  };

  HashMap<int, ContextMenuAction> m_context_menu_actions;
  int m_next_context_menu_action_token{1};

  static int to_cursor_type_for_flutter(Gfx::Cursor const &cursor) {
    return cursor.visit(
        [](Gfx::StandardCursor standard) { return static_cast<int>(standard); },
        [](Gfx::ImageCursor const &) {
          // Flutter cannot consume custom pixel cursors via this API, so use
          // a standard fallback.
          return static_cast<int>(Gfx::StandardCursor::Arrow);
        });
  }

  // Called with m_context_menu_mutex held.
  int register_context_menu_action(ContextMenuAction action) {
    int token = m_next_context_menu_action_token++;
    m_context_menu_actions.set(token, move(action));
    return token;
  }

  // Android hands the current frame to the platform as an AHardwareBuffer, which
  // the Java side wraps in a Bitmap and blits into the Flutter texture's Surface.
  //
  // Normally that is the very buffer the compositor rendered into, exported from
  // its Vulkan image (USE_VULKAN_AHB_IMAGES, the Android counterpart of the Linux
  // dma-buf path): zero copies per frame. Only when the engine has no hardware
  // buffer for the frame does the plugin fall back to owning one and copying the
  // presented bitmap into it (refresh_android_hardware_buffer).
  void *front_ahb() {
#ifdef __ANDROID__
    // The presented frame lives in the backing stores now; present its own
    // hardware buffer when the compositor exported one.
    if (auto frame = backing_stores().displayed_frame();
        frame.has_value() && frame->shared_image_buffer) {
      if (auto *engine_buffer = frame->shared_image_buffer->native_buffer())
        return engine_buffer;
    }
    if (!m_android_frame_buffer)
      return nullptr;
    return m_android_frame_buffer->buffer();
#else
    return nullptr;
#endif
  }

#ifdef __ANDROID__
  void refresh_android_hardware_buffer() {
    auto frame = backing_stores().displayed_frame();
    if (!frame.has_value() || !frame->shared_image_buffer)
      return;

    auto const &bitmap = frame->shared_image_buffer->bitmap();
    auto const bitmap_size = frame->size;

    // AHardwareBuffer only offers R8G8B8A8; an engine BGRA bitmap has to be
    // swizzled on the way in. Anything else has no representable layout.
    auto const bitmap_format = bitmap->format();
    bool needs_swizzle = false;
    if (bitmap_format == Gfx::BitmapFormat::RGBA8888) {
      needs_swizzle = false;
    } else if (bitmap_format == Gfx::BitmapFormat::BGRA8888) {
      needs_swizzle = true;
    } else {
      if (!m_logged_unsupported_ahb_format) {
        m_logged_unsupported_ahb_format = true;
        std::fprintf(stderr,
                     "[Ladybird][Android] Unsupported frame format %s; "
                     "hardware-buffer frame export disabled\n",
                     Gfx::bitmap_format_name(bitmap_format)
                         .to_byte_string()
                         .characters());
      }
      return;
    }

    if (!m_android_frame_buffer ||
        m_android_frame_buffer->size() != bitmap_size) {
      m_android_frame_buffer = nullptr;

      AHardwareBuffer_Desc description {};
      description.width = static_cast<uint32_t>(bitmap_size.width());
      description.height = static_cast<uint32_t>(bitmap_size.height());
      description.layers = 1;
      description.format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
      description.usage = AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                          AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE;

      AHardwareBuffer *buffer = nullptr;
      if (AHardwareBuffer_allocate(&description, &buffer) != 0 || !buffer) {
        if (!m_logged_unsupported_ahb_format) {
          m_logged_unsupported_ahb_format = true;
          std::fprintf(stderr,
                       "[Ladybird][Android] AHardwareBuffer_allocate failed "
                       "for %dx%d\n",
                       bitmap_size.width(), bitmap_size.height());
        }
        return;
      }
      m_android_frame_buffer =
          adopt_own_if_nonnull(new (std::nothrow)
                                   AndroidFrameBuffer(buffer, bitmap_size));
      if (!m_android_frame_buffer) {
        AHardwareBuffer_release(buffer);
        return;
      }
      // Once per view: a resize can swap the buffer on nearly every frame for a
      // moment, when the compositor's backing stores briefly differ in size.
      if (!m_logged_android_copy_fallback) {
        m_logged_android_copy_fallback = true;
        std::fprintf(stderr,
                     "[Ladybird][Android] view %d: frames are not exported as "
                     "hardware buffers; copying %dx%d frames instead\n",
                     m_view_id, bitmap_size.width(), bitmap_size.height());
      }
    }

    auto *buffer = m_android_frame_buffer->buffer();
    void *pixels = nullptr;
    int32_t row_stride = 0;
    if (AHardwareBuffer_lock(buffer, AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN, -1,
                             nullptr, &pixels) != 0 ||
        !pixels)
      return;

    AHardwareBuffer_Desc locked_description {};
    AHardwareBuffer_describe(buffer, &locked_description);
    row_stride = static_cast<int32_t>(locked_description.stride) * 4;

    auto const *source = bitmap->scanline_u8(0);
    auto const source_stride = bitmap->pitch();
    auto const width = static_cast<size_t>(bitmap_size.width());
    auto const height = static_cast<size_t>(bitmap_size.height());

    for (size_t y = 0; y < height; ++y) {
      auto *destination_row =
          static_cast<uint8_t *>(pixels) + (y * static_cast<size_t>(row_stride));
      auto const *source_row = source + (y * static_cast<size_t>(source_stride));
      if (!needs_swizzle) {
        memcpy(destination_row, source_row, width * 4);
        continue;
      }
      for (size_t x = 0; x < width; ++x) {
        auto const *source_pixel = source_row + (x * 4);
        auto *destination_pixel = destination_row + (x * 4);
        destination_pixel[0] = source_pixel[2];
        destination_pixel[1] = source_pixel[1];
        destination_pixel[2] = source_pixel[0];
        destination_pixel[3] = source_pixel[3];
      }
    }

    AHardwareBuffer_unlock(buffer, nullptr);
  }

#endif

  // Upstream moved the action and menu classes, and the building of context
  // menus, into the browser's UI: a view now only says what the menu is about.
  // FlutterBird is a UI of its own, so the engine builds the menu here and
  // hands Flutter the same JSON it always has: every action item carries a
  // token the engine maps back to the work the item does.
  // Called with m_context_menu_mutex held.
  void add_action(JsonArray &items, StringView text, Function<void()> activate,
                  bool enabled = true) {
    JsonObject item;
    item.set("kind"sv, "action"sv);
    item.set("token"sv, register_context_menu_action({ enabled, move(activate) }));
    item.set("text"sv, text);
    item.set("enabled"sv, enabled);
    item.set("checkable"sv, false);
    items.must_append(move(item));
  }

  // Called with m_context_menu_mutex held.
  void add_checkable_action(JsonArray &items, StringView text, bool checked,
                            Function<void()> activate, bool enabled = true) {
    JsonObject item;
    item.set("kind"sv, "action"sv);
    item.set("token"sv, register_context_menu_action({ enabled, move(activate) }));
    item.set("text"sv, text);
    item.set("enabled"sv, enabled);
    item.set("checkable"sv, true);
    item.set("checked"sv, checked);
    items.must_append(move(item));
  }

  static void add_separator(JsonArray &items) {
    JsonObject item;
    item.set("kind"sv, "separator"sv);
    items.must_append(move(item));
  }

  static void copy_text_to_clipboard(ByteString const &text) {
    if (!text.is_empty())
      WebView::Application::the().set_clipboard_text(
          MUST(String::from_byte_string(text)));
  }

  void add_copy_url_action(JsonArray &items, StringView text,
                           URL::URL const &url) {
    add_action(items, text, [url] {
      copy_text_to_clipboard(WebView::url_text_to_copy(url));
    });
  }

  void add_open_in_new_tab_action(
      JsonArray &items, StringView text, URL::URL const &url,
      Optional<Web::HTML::PreparedNavigationDescriptor> const &navigation) {
    add_action(items, text, [this, url, navigation] {
      if (navigation.has_value())
        open_navigation_in_new_tab(*navigation, Web::HTML::ActivateTab::No);
      else
        open_url_in_new_tab(url, Web::HTML::ActivateTab::No);
    });
  }

  void add_open_url_actions(
      JsonArray &items, URL::URL const &url,
      Optional<Web::HTML::PreparedNavigationDescriptor> const &navigation) {
    add_open_in_new_tab_action(items, "Open Link in New Tab"sv, url,
                               navigation);

    if (is_private() != WebView::IsPrivate::No)
      return;

    add_action(items, "Open Link in New Window"sv, [this, url, navigation] {
      if (navigation.has_value())
        open_navigation_in_new_window(*navigation, WebView::IsPrivate::No);
      else
        open_url_in_new_window(url, WebView::IsPrivate::No);
    });

    if (!WebView::Application::the().supports_private_browsing_windows())
      return;

    add_action(
        items, "Open Link in Private Window"sv, [this, url, navigation] {
          if (!navigation.has_value()) {
            open_url_in_new_window(url, WebView::IsPrivate::Yes);
            return;
          }
          auto private_navigation = *navigation;
          private_navigation.referrer_policy =
              Web::ReferrerPolicy::ReferrerPolicy::NoReferrer;
          open_navigation_in_new_window(move(private_navigation),
                                        WebView::IsPrivate::Yes);
        });
  }

  void add_link_actions(
      JsonArray &items,
      Web::HTML::PreparedNavigationDescriptor const &navigation) {
    auto url = navigation.url;

    StringView copy_url_text = "Copy Link"sv;
    switch (WebView::url_type(url)) {
    case WebView::URLType::Email:
      copy_url_text = "Copy Email Address"sv;
      break;
    case WebView::URLType::Telephone:
      copy_url_text = "Copy Phone Number"sv;
      break;
    case WebView::URLType::Other:
      break;
    }

    add_open_url_actions(items, url, navigation);
    add_separator(items);
    add_copy_url_action(items, copy_url_text, url);
    add_action(items, "Download Linked File"sv,
               [this, url] { download_url(url, PromptForPath::No); });
    add_action(items, "Save Link As…"sv,
               [this, url] { download_url(url, PromptForPath::Yes); });
  }

  // Text can be edited only in a field, and copied only where there is some.
  void add_text_edit_actions(JsonArray &items, bool is_editable,
                             bool has_selected_text) {
    if (is_editable) {
      // The page cuts, and writes the clipboard through the application.
      add_action(items, "Cut"sv, [this] { cut_selection(); });
    }
    if (is_editable || has_selected_text) {
      add_action(items, "Copy"sv, [this] {
        selected_text()->when_resolved(
            [](ByteString text) { copy_text_to_clipboard(text); });
      });
    }
    if (is_editable) {
      add_action(items, "Paste"sv, [this] {
        paste_from_clipboard(Web::Clipboard::PasteMode::AllMimeTypes);
      });
      add_action(items, "Paste and Match Style"sv, [this] {
        paste_from_clipboard(Web::Clipboard::PasteMode::PlainTextOnly);
      });
      add_action(items, "Select All"sv, [this] { select_all(); });
    }
  }

  void add_look_up_action(JsonArray &items,
                          WebView::ContextMenuRequest const &request) {
    if (!request.dictionary_lookup.has_value())
      return;

    add_action(items, "Look Up"sv,
               [this, lookup = *request.dictionary_lookup,
                position = request.dictionary_lookup_position] {
                 if (on_request_dictionary_lookup)
                   on_request_dictionary_lookup(lookup, position);
               });
  }

  void add_search_action(JsonArray &items,
                         Optional<String> const &selected_text) {
    auto const &search_engine =
        WebView::Application::settings().search_engine_settings().engine;
    if (!search_engine.has_value() || !selected_text.has_value())
      return;

    auto url = URL::Parser::basic_parse(
        search_engine->format_search_query_for_navigation(*selected_text));
    if (!url.has_value())
      return;

    add_action(items,
               search_engine->format_search_query_for_display(*selected_text),
               [this, url = url.release_value()] {
                 open_url_in_new_tab(url, Web::HTML::ActivateTab::Yes);
               });
  }

  void add_spelling_actions(JsonArray &items,
                            WebView::ContextMenuRequest const &request) {
    if (!request.misspelled_word.has_value())
      return;

    for (auto const &guess : request.spelling_guesses) {
      add_action(items, MUST(guess.utf16_view().to_utf8()),
                 [this, guess] {
                   replace_context_menu_misspelling(guess);
                 });
    }
    if (request.spelling_guesses.is_empty())
      add_action(items, "No Guesses Found"sv, [] {}, false);

    add_separator(items);
    add_action(items, "Ignore Spelling"sv, [this, word = *request.misspelled_word] {
      ignore_misspelling(word);
    });
    add_action(items, "Learn Spelling"sv, [this, word = *request.misspelled_word] {
      learn_misspelling(word);
    });
  }

  void add_copy_link_to_highlight_action(
      JsonArray &items, WebView::ContextMenuRequest const &request) {
    if (!request.makes_link_to_highlight)
      return;

    add_action(items, "Copy Link to Highlight"sv, [this] {
      if (m_link_to_highlight.has_value())
        copy_text_to_clipboard(WebView::url_text_to_copy(*m_link_to_highlight));
    }, m_link_to_highlight.has_value());
  }

  // The element is the one under the cursor when the context menu opened, so a
  // page that changes while the menu is open still inspects the right element.
  // The view only looks for it while developer tools are listening; otherwise
  // the embedder is asked to open them and then to inspect this position.
  void add_inspect_element_action(JsonArray &items,
                                  WebView::ContextMenuRequest const &request) {
    bool const is_listening = request.can_inspect_element;
    if (!is_listening && !g_devtools_inspect_callback)
      return;
    add_separator(items);
    add_action(items, "Inspect"sv,
               [this, is_listening, position = request.widget_position] {
                 if (is_listening)
                   inspect_context_menu_element();
                 else if (g_devtools_inspect_callback)
                   g_devtools_inspect_callback(m_view_id, position.x(),
                                               position.y());
               });
  }

  JsonArray create_page_context_menu(WebView::ContextMenuRequest const &request) {
    // The page's own items are left out where the menu is about the text.
    auto is_about_page = !request.is_editable && !request.selected_text.has_value();

    JsonArray items;
    add_spelling_actions(items, request);
    add_separator(items);
    add_look_up_action(items, request);
    if (is_about_page) {
      add_action(items, "Back"sv, [this] { traverse_the_history_by_delta(-1); },
                 can_navigate_back());
      add_action(items, "Forward"sv,
                 [this] { traverse_the_history_by_delta(1); },
                 can_navigate_forward());
      add_action(items, "Reload"sv, [this] { reload(); });
    }
    add_separator(items);
    add_text_edit_actions(items, request.is_editable,
                          request.selected_text.has_value());
    add_separator(items);
    add_search_action(items, request.selected_text);
    add_copy_link_to_highlight_action(items, request);
    add_separator(items);
    if (is_about_page)
      add_action(items, "View Page Source"sv, [this] { get_source(); },
                 can_view_source());
    add_action(items, "Report Website Issue…"sv,
               [this] { report_website_issue(); },
               can_report_website_issue());
    add_separator(items);
    if (is_about_page) {
      add_action(items, "Take Screenshot..."sv, [this] {
        if (on_request_screenshot)
          on_request_screenshot();
      });
    }
    add_inspect_element_action(items, request);
    return items;
  }

  JsonArray create_selected_text_link_context_menu(
      WebView::ContextMenuRequest const &request, URL::URL const &url) {
    JsonArray items;
    add_look_up_action(items, request);
    add_open_url_actions(items, url, {});
    add_separator(items);
    add_text_edit_actions(items, request.is_editable, true);
    add_separator(items);
    add_search_action(items, request.selected_text);
    add_copy_link_to_highlight_action(items, request);
    add_inspect_element_action(items, request);
    return items;
  }

  JsonArray create_link_context_menu(WebView::ContextMenuRequest const &request) {
    JsonArray items;
    add_link_actions(items, *request.link_navigation);
    add_copy_link_to_highlight_action(items, request);
    add_inspect_element_action(items, request);
    return items;
  }

  JsonArray create_image_context_menu(WebView::ContextMenuRequest const &request) {
    auto const &navigation = *request.navigation;
    auto url = navigation.url;

    JsonArray items;
    if (request.link_navigation.has_value()) {
      add_link_actions(items, *request.link_navigation);
      add_separator(items);
    }
    add_open_in_new_tab_action(items, "Open Image in New Tab"sv, url, navigation);
    add_action(items, "Open Image"sv, [this, navigation] { load(navigation); });
    add_separator(items);
    add_action(
        items, "Copy Image"sv,
        [this] { copy_context_menu_image(); }, request.image_can_be_copied);
    add_copy_url_action(items, "Copy Image Address"sv, url);
    add_action(items, "Save Image As…"sv,
               [this, url, image_mime_type = request.image_mime_type] {
                 download_url(url, PromptForPath::Yes, image_mime_type);
               });
    add_inspect_element_action(items, request);
    return items;
  }

  JsonArray create_media_context_menu(WebView::ContextMenuRequest const &request) {
    auto const &media = *request.media;

    auto send = [this](WebView::ContextMenuMediaAction action) {
      return [this, action] { do_context_menu_media_action(action); };
    };

    JsonArray items;
    if (media.is_playing)
      add_action(items, "Pause"sv, send(WebView::ContextMenuMediaAction::TogglePlay));
    else
      add_action(items, "Play"sv, send(WebView::ContextMenuMediaAction::TogglePlay));
    if (media.is_muted)
      add_action(items, "Unmute"sv, send(WebView::ContextMenuMediaAction::ToggleMute));
    else
      add_action(items, "Mute"sv, send(WebView::ContextMenuMediaAction::ToggleMute));
    if (media.has_user_agent_controls)
      add_action(items, "Hide Controls"sv, send(WebView::ContextMenuMediaAction::ToggleControls));
    else
      add_action(items, "Show Controls"sv, send(WebView::ContextMenuMediaAction::ToggleControls));
    add_checkable_action(items, "Loop"sv, media.is_looping,
                         send(WebView::ContextMenuMediaAction::ToggleLoop));
    add_separator(items);
    if (media.is_picture_in_picture)
      add_action(items, "Exit Picture in Picture"sv,
                 send(WebView::ContextMenuMediaAction::TogglePictureInPicture));
    else if (media.can_enter_picture_in_picture)
      add_action(items, "Picture in Picture"sv,
                 send(WebView::ContextMenuMediaAction::TogglePictureInPicture));
    if (media.is_video && media.is_fullscreen)
      add_action(items, "Exit Full Screen"sv,
                 send(WebView::ContextMenuMediaAction::ToggleFullscreen));
    else if (media.is_video)
      add_action(items, "Full Screen"sv,
                 send(WebView::ContextMenuMediaAction::ToggleFullscreen));
    add_separator(items);
    if (media.media_url.has_value()) {
      auto url = *media.media_url;
      add_open_in_new_tab_action(
          items, media.is_video ? "Open Video in New Tab"sv
                                : "Open Audio in New Tab"sv,
          url, request.navigation);
      if (request.navigation.has_value())
        add_action(items, media.is_video ? "Open Video"sv : "Open Audio"sv,
                   [this, navigation = *request.navigation] { load(navigation); });
      add_copy_url_action(
          items, media.is_video ? "Copy Video Address"sv : "Copy Audio Address"sv,
          url);
    }
    add_inspect_element_action(items, request);
    return items;
  }

  // What extensions add to the menu: their items, after the browser's. An item
  // under another shows after it as "Parent > Item", as the menu has no
  // submenus.
  void add_extension_items(JsonArray &items,
                           WebView::ContextMenuRequest const &request) {
    auto const many_extensions = request.extension_menus.size() > 1;
    for (auto const &menu : request.extension_menus) {
      if (menu.items.is_empty())
        continue;
      add_separator(items);
      struct Entry {
        String title;
        Optional<u64> parent;
      };
      HashMap<u64, Entry> by_id;
      for (auto const &entry : menu.items)
        by_id.set(entry.id, {entry.title, entry.parent_id});
      for (auto const &entry : menu.items) {
        if (entry.type == "separator"sv) {
          add_separator(items);
          continue;
        }
        String title = entry.title;
        auto parent = entry.parent_id;
        // The chain is as long as the items are many, however it is built.
        for (size_t depth = 0; parent.has_value() && depth < menu.items.size();
             ++depth) {
          auto found = by_id.get(*parent);
          if (!found.has_value())
            break;
          title = MUST(String::formatted("{} > {}", found->title, title));
          parent = found->parent;
        }
        if (many_extensions)
          title = MUST(String::formatted("{}: {}", menu.extension_name, title));
        auto item_id = entry.id;
        auto activate = [this, item_id] {
          WebView::ExtensionMenus::click(*this, item_id, 0);
        };
        if (entry.type == "checkbox"sv || entry.type == "radio"sv)
          add_checkable_action(items, title.bytes_as_string_view(),
                               entry.checked, move(activate), entry.enabled);
        else
          add_action(items, title.bytes_as_string_view(), move(activate),
                     entry.enabled);
      }
    }
  }

  JsonArray create_context_menu(WebView::ContextMenuRequest const &request) {
    switch (request.kind) {
    case WebView::ContextMenuKind::Page:
      if (request.selected_text.has_value()) {
        if (auto url = WebView::url_from_text(*request.selected_text);
            url.has_value())
          return create_selected_text_link_context_menu(request, *url);
      }
      return create_page_context_menu(request);
    case WebView::ContextMenuKind::Link:
      if (request.link_navigation.has_value())
        return create_link_context_menu(request);
      break;
    case WebView::ContextMenuKind::Image:
      if (request.navigation.has_value())
        return create_image_context_menu(request);
      break;
    case WebView::ContextMenuKind::Media:
      if (request.media.has_value())
        return create_media_context_menu(request);
      break;
    }
    return create_page_context_menu(request);
  }

  static StringView context_menu_type(WebView::ContextMenuRequest const &request) {
    switch (request.kind) {
    case WebView::ContextMenuKind::Page:
      if (request.selected_text.has_value() &&
          WebView::url_from_text(*request.selected_text).has_value())
        return "link"sv;
      return "page"sv;
    case WebView::ContextMenuKind::Link:
      return "link"sv;
    case WebView::ContextMenuKind::Image:
      return "image"sv;
    case WebView::ContextMenuKind::Media:
      return "media"sv;
    }
    return "page"sv;
  }

  // What the menu is about, for a UI that shows it beside the menu: a phone's
  // long-press menu heads it with the address.
  static void describe_context_menu_target(
      JsonObject &menu, WebView::ContextMenuRequest const &request) {
    if (request.link_navigation.has_value())
      menu.set("linkURL"sv, request.link_navigation->url.serialize());

    if (request.kind == WebView::ContextMenuKind::Image &&
        request.navigation.has_value())
      menu.set("mediaURL"sv, request.navigation->url.serialize());
    else if (request.media.has_value() && request.media->media_url.has_value())
      menu.set("mediaURL"sv, request.media->media_url->serialize());
  }

  // The view says what the user asked a menu for; the engine, as the UI, makes
  // the menu for it and hands Flutter its JSON.
  virtual void did_request_context_menu(WebView::ContextMenuRequest request) override {
    ContextMenuRequestCallback callback = nullptr;
    char *payload = nullptr;

    {
      std::lock_guard lock(m_context_menu_mutex);
      m_context_menu_actions.clear();

      JsonObject menu;
      menu.set("type"sv, context_menu_type(request));
      menu.set("x"sv, request.widget_position.x());
      menu.set("y"sv, request.widget_position.y());
      auto menu_items = create_context_menu(request);
      add_extension_items(menu_items, request);
      menu.set("items"sv, JsonValue(move(menu_items)));
      describe_context_menu_target(menu, request);

      auto serialized = JsonValue(move(menu)).serialized();
      auto bytes = serialized.to_byte_string();
      payload = strdup(bytes.characters());
      callback = m_context_menu_request_callback;
    }

    if (!payload)
      return;

    if (callback)
      callback(m_view_id, payload);
    else
      free(payload);
  }

  String create_child_web_view_handle(WebView::CanonicalTraversable &traversable,
                                      int &new_view_id);

  void set_context_menu_request_callback(ContextMenuRequestCallback callback) {
    std::lock_guard lock(m_context_menu_mutex);
    m_context_menu_request_callback = callback;
    if (!callback)
      m_context_menu_actions.clear();
  }

  bool activate_context_menu_action(int action_token) {
    ContextMenuAction action;

    {
      std::lock_guard lock(m_context_menu_mutex);
      auto it = m_context_menu_actions.find(action_token);
      if (it == m_context_menu_actions.end())
        return false;
      action = move(it->value);
      m_context_menu_actions.clear();
    }

    if (!action.enabled || !action.activate)
      return false;

    // The actions a context menu carries are application-wide (Copy, Paste,
    // View Source, ...), and their callbacks ask the application for the active
    // view. This embedder only ever set that when a view was created, so it
    // would stay on the first tab forever and every such action would act on
    // the wrong page. A context menu is the plugin's proof of which view the
    // user is acting on, so mark that one active before the action runs.
    g_active_view_id = m_view_id;

    action.activate();
    return true;
  }

  // These can be asked at any moment, including while the page is changing
  // processes or has crashed, when page() would assert that there is one.
  void ask_for_picture_in_picture_availability() {
    if (auto shown = traversable().display_page(); shown && shown->is_open())
      shown->async_request_picture_in_picture_availability();
  }
  void toggle_page_picture_in_picture() {
    if (auto shown = traversable().display_page(); shown && shown->is_open())
      shown->async_toggle_picture_in_picture_from_browser();
  }

  // As above, a search can be asked for while there is no page to hear it.
  void find_text(Utf16String const &query) {
    if (auto shown = traversable().display_page(); shown && shown->is_open())
      shown->async_find_in_page(query, CaseSensitivity::CaseInsensitive);
  }
  void find_adjacent_match(bool forwards) {
    if (auto shown = traversable().display_page(); shown && shown->is_open()) {
      if (forwards)
        shown->async_find_in_page_next_match();
      else
        shown->async_find_in_page_previous_match();
    }
  }
  void end_find() {
    if (auto shown = traversable().display_page(); shown && shown->is_open())
      shown->async_find_in_page_end();
  }

  // Turns this view, already prepared for a traversable, into the one a
  // Picture-in-Picture window shows.
  void prepare_for_picture_in_picture(WebView::CanonicalTraversable &traversable,
                                      Gfx::IntSize size) {
    MUST(initialize_tab(Web::HTML::VisibilityState::Visible, traversable));
    attach_signals();
    m_viewport_width = size.width();
    m_viewport_height = size.height();
    push_viewport();
    enable_picture_in_picture_controls();
  }

  // Pushes the engine's viewport/window geometry for the currently-requested
  // render size. Ladybird 2026-10 moved viewport pushes behind
  // ViewImplementation::handle_resize()/set_window_size(); the device pixel
  // ratio still comes from Flutter, which is what libbird's set_zoom() sets.
  void push_viewport() {
    // Unlike the viewport, the window is sized in the screen's logical pixels:
    // pages get it as it is, as outerWidth and outerHeight.
    auto const ratio = m_device_pixel_ratio > 0 ? m_device_pixel_ratio : 1.0;
    set_window_size(Gfx::IntSize{AK::round_to<int>(m_viewport_width / ratio),
                                 AK::round_to<int>(m_viewport_height / ratio)});
    handle_resize();
  }

  // A desktop site is laid out at least as wide as phone browsers lay one out,
  // and drawn smaller to fit.
  void sync_device_pixel_ratio() {
    static constexpr double kDesktopSiteWidth = 980.0;
    m_device_pixel_ratio =
        m_desktop_site ? AK::min(m_zoom, m_viewport_width / kDesktopSiteWidth)
                       : m_zoom;
  }

  void set_desktop_site(bool desktop_site) {
    if (m_desktop_site == desktop_site)
      return;
    m_desktop_site = desktop_site;

    // The user agent a desktop browser of this engine sends.
#ifdef AK_OS_IOS
#define DESKTOP_PLATFORM_STRING "Macintosh; Intel Mac OS X 10_15_7"
#else
#define DESKTOP_PLATFORM_STRING "X11; Linux x86_64"
#endif
    Optional<String> user_agent;
    if (desktop_site)
      user_agent = "Mozilla/5.0 (" DESKTOP_PLATFORM_STRING ") " BROWSER_NAME
                   "/" BROWSER_VERSION " " SAD_COMPATIBILITY_HACK ""_string;
#undef DESKTOP_PLATFORM_STRING
    set_user_agent_override(move(user_agent));

    sync_device_pixel_ratio();
    push_viewport();
    // The server answered the other kind of browser.
    if (has_traversable())
      reload();
  }

  void set_display_metadata(Optional<u64> display_id, double refresh_rate,
                            double maximum_frames_per_second) {
#ifdef __ANDROID__
    // Flutter reports the rate the screen is at, which falls while nothing
    // moves, so what the plugin read is used, for the frame rate too.
    if (!display_id.has_value() && s_android_refresh_rate > 0.0) {
      refresh_rate = s_android_refresh_rate;
      maximum_frames_per_second = s_android_refresh_rate;
    }
#endif
    auto const sanitized_refresh_rate =
        refresh_rate > 0.0 ? refresh_rate : kDefaultRefreshRate;
    auto const sanitized_maximum_frames_per_second =
        maximum_frames_per_second > 0.0 ? maximum_frames_per_second
                                        : sanitized_refresh_rate;

    m_display_id = display_id;
    m_display_refresh_rate = sanitized_refresh_rate;
    m_maximum_frames_per_second = sanitized_maximum_frames_per_second;

    if (has_traversable())
      // The frames shown through Flutter have no headroom above SDR white.
      ViewImplementation::set_display_metadata(
          m_display_id, m_maximum_frames_per_second, {});
  }

  // Whether the view's page is on screen. A hidden page is told it is, and no
  // frames are made for it.
  void set_shown(bool shown) {
    if (shown == m_is_shown)
      return;
    m_is_shown = shown;
    if (has_traversable())
      set_system_visibility_state(shown_visibility_state());
  }

  Web::HTML::VisibilityState shown_visibility_state() const {
    return m_is_shown ? Web::HTML::VisibilityState::Visible
                      : Web::HTML::VisibilityState::Hidden;
  }

  void set_screen_size(Gfx::IntSize size) {
    s_last_screen_size = size;
    if (size == m_screen_size)
      return;
    m_screen_size = size;
    if (has_traversable())
      update_screen_rects();
  }

  // The engine asks this when a page starts hosting the tab, which is as soon
  // as a view is created, before the embedder can have said which screen that
  // view is on. The embedder gives the size alone, so the screen is placed at
  // the origin, and none of it is counted as taken by a menu bar or a dock.
  virtual Optional<ScreenRects> screen_rects() const override {
    auto size = m_screen_size.is_empty() ? s_last_screen_size : m_screen_size;
    if (size.is_empty())
      return {};

    auto screen = Gfx::IntRect{{}, size}.to_type<Web::DevicePixels>();
    ScreenRects screens;
    screens.rects.append(screen);
    screens.available_rects.append(screen);
    return screens;
  }

  // The engine asks for the system theme when a page starts hosting the tab.
  // FlutterBird has no native theme plumbing, so serve Ladybird's default
  // theme out of res/themes/Default.ini.
  virtual Core::AnonymousBuffer system_theme() override {
    if (!m_system_theme_buffer.is_valid()) {
      auto theme_path = LexicalPath::join(WebView::s_ladybird_resource_root,
                                          "themes"sv, "Default.ini"sv);
      if (auto theme = Gfx::load_system_theme(theme_path.string());
          !theme.is_error())
        m_system_theme_buffer = theme.release_value();
    }
    return m_system_theme_buffer;
  }

  // Starts a tab: creates a page for it on the engine side, then attaches the
  // signals. Mirrors what the Qt frontend's Tab does with initialize_tab(),
  // which is how Ladybird 2026-10 set up views (replacing the old
  // initialize_client()).
  // The view of an extension's popup: part of the tab it was opened from, as a
  // Picture-in-Picture window is, and sized to fit its page.
  void start_extension_popup_tab(WebView::ViewImplementation &owner) {
    m_is_extension_popup = true;
    set_owner_view(owner);
    MUST(initialize_tab(Web::HTML::VisibilityState::Visible));
    attach_signals();
  }

  void start_tab() {
    // With no traversable to adopt, initialize_tab() asks the application for a
    // page of its own, which launches WebContent for it (or reuses a spare one).
    MUST(initialize_tab(Web::HTML::VisibilityState::Visible));
    attach_signals();
  }

  void attach_signals() {
    push_viewport();
    set_system_visibility_state(shown_visibility_state());

    on_request_permission = [this](WebView::PermissionPromptRequest const &request,
                                   WebView::PermissionPromptCallback on_outcome) {
      ask_for_permission(m_view_id, request, move(on_outcome));
    };
    on_cancel_permission_prompts = [this](ReadonlySpan<WebView::PermissionPromptRequest> requests) {
      for (auto const &request : requests)
        withdraw_permission_prompt(m_view_id, request);
    };
    on_find_in_page = [this](size_t current, Optional<size_t> const &total) {
      if (g_find_in_page_callback)
        g_find_in_page_callback(m_view_id, static_cast<int>(current),
                                total.has_value() ? static_cast<int>(*total) : -1);
    };
    on_picture_in_picture_availability = [this](bool available, bool active) {
      if (g_picture_in_picture_availability_callback)
        g_picture_in_picture_availability_callback(m_view_id, available, active);
    };

    // -----------------------------------------------------------------------
    // on_ready_to_paint — modelled after Qt's WebContentView pattern.
    //
    // Linux path consumes bitmap/dmabuf. macOS first tries IOSurface for the
    // zero-copy external-texture path, then falls back to bitmap conversion.
    // -----------------------------------------------------------------------
    on_ready_to_paint = [this]() {
      // Upstream moved the presented frame into PageBackingStores: the frame to
      // show is the one in the front backing store, or the kept backup until
      // that has one.
      auto frame = backing_stores().displayed_frame();
#ifdef __ANDROID__
      // Say what the first few presented frames look like, and then now and
      // then, so that a view that never shows anything can be told from one
      // whose frames cannot be exported.
      if (m_android_paint_notifications < 5 ||
          m_android_paint_notifications % 300 == 0) {
        std::fprintf(
            stderr,
            "[Ladybird][Android] view %d ready_to_paint #%llu: frame=%s "
            "shared_image_buffer=%s native_buffer=%s size=%dx%d\n",
            m_view_id,
            static_cast<unsigned long long>(m_android_paint_notifications),
            frame.has_value() ? "yes" : "no",
            frame.has_value() && frame->shared_image_buffer ? "yes" : "no",
            frame.has_value() && frame->shared_image_buffer &&
                    frame->shared_image_buffer->native_buffer()
                ? "yes"
                : "no",
            frame.has_value() ? frame->size.width() : 0,
            frame.has_value() ? frame->size.height() : 0);
      }
      ++m_android_paint_notifications;
#endif
      if (!frame.has_value() || !frame->shared_image_buffer)
        return;

      ++m_debug_paint_event_count;

      auto *shared_image_buffer = frame->shared_image_buffer;

      // A hardware buffer the compositor rendered into is presented as-is; the
      // plugin reads it through get_android_hardware_buffer.
      //
      // NB: Only the frame itself says whether it has one. front_ahb() also
      // returns the copy this plugin keeps for frames without one, so asking it
      // would take every frame after the first for an exported buffer, and the
      // copy would never be refreshed: the view would show its first frame for
      // good.
#ifdef __ANDROID__
      bool const has_exported_buffer =
          shared_image_buffer->native_buffer() != nullptr;
#else
      bool const has_exported_buffer = false;
#endif
      if (has_exported_buffer) {
#ifdef __ANDROID__
        m_android_frame_buffer = nullptr;
#endif
        m_backend->on_hardware_frame_ready(frame->size.width(),
                                           frame->size.height());
        return;
      }

#ifdef __ANDROID__
      // Copy the frame into the buffer the plugin presents before announcing
      // it, so that a reader that sees the new generation sees its pixels too.
      refresh_android_hardware_buffer();
#endif

#if defined(_WIN32) && defined(USE_DIRECTX)
      // The compositor draws into Direct3D textures it shares by handle. The
      // plugin opens the handle on the device Flutter draws with, so a frame is
      // shown without a copy through the CPU. (Qt opens the same handle the same
      // way, in UI/Qt/WebContentViewWindows.cpp.)
      if (auto const *d3d = shared_image_buffer->windows_d3d_handle()) {
        auto *windows_backend =
            static_cast<WindowsViewBackend *>(m_backend.get());
        if (windows_backend->on_d3d_frame_ready(
                d3d->shared_handle.native(), d3d->size.width(),
                d3d->size.height(),
                reinterpret_cast<uint64_t>(shared_image_buffer)))
          return;
      }
#endif

#ifndef __APPLE__
#ifdef USE_VULKAN_DMABUF_IMAGES
      auto *linux_backend = static_cast<LinuxViewBackend *>(m_backend.get());
      // The plugin imports a single plane at the start of a single object, so
      // any other layout is left to the bitmap path.
      auto const *dmabuf = shared_image_buffer->linux_dmabuf_handle();
      if (dmabuf && dmabuf->objects.size() == 1 && dmabuf->planes.size() == 1 &&
          dmabuf->planes.first().offset == 0) {
        // Shared image buffers always have premultiplied alpha.
        linux_backend->set_linux_dmabuf_frame(
            dmabuf->objects.first().fd(), dmabuf->size.width(),
            dmabuf->size.height(),
            static_cast<int>(dmabuf->planes.first().pitch), dmabuf->drm_format,
            dmabuf->modifier, true);
      } else {
        linux_backend->clear_linux_dmabuf_frame();
      }
#endif
#else
      auto *mac_backend = static_cast<MacOSViewBackend *>(m_backend.get());
      auto *surface = static_cast<IOSurfaceRef>(
          shared_image_buffer->iosurface_handle().core_foundation_pointer());
      if (surface) {
        auto surface_width = static_cast<int>(IOSurfaceGetWidth(surface));
        auto surface_height = static_cast<int>(IOSurfaceGetHeight(surface));
        if (surface_width <= 0 || surface_height <= 0) {
          surface_width = frame->size.width();
          surface_height = frame->size.height();
        }

        if (mac_backend->on_iosurface_ready(surface, surface_width,
                                            surface_height)) {
          if (m_last_mac_frame_source != MacFrameSource::IOSurface) {
            std::fprintf(
                stderr,
                "[Ladybird][macOS] View %d rendering source: IOSurface\n",
                m_view_id);
            m_last_mac_frame_source = MacFrameSource::IOSurface;
          }
          return;
        }
      }
#endif

      auto bitmap = AK::RefPtr<Gfx::Bitmap const>(
          shared_image_buffer->bitmap_if_present());
      if (!bitmap) {
        // A buffer in a tiled layout can only be read by the GPU.
        m_backend->on_hardware_frame_ready(frame->size.width(),
                                           frame->size.height());
        return;
      }
      m_backend->on_bitmap_ready(bitmap);
#ifdef __APPLE__
      if (m_last_mac_frame_source != MacFrameSource::BitmapFallback) {
        std::fprintf(
            stderr,
            "[Ladybird][macOS] View %d rendering source: Bitmap fallback\n",
            m_view_id);
        m_last_mac_frame_source = MacFrameSource::BitmapFallback;
      }
#endif
    };

    on_web_content_process_change_for_cross_site_navigation = [this]() {
      std::fprintf(stderr,
                   "WebContent process changed for cross site navigation.\n");
      // The engine re-pushes the viewport to the new page itself when it moves
      // the display page, so only FlutterBird's own bookkeeping happens here.
      std::lock_guard lock(m_info_mutex);
      if (m_cross_site_navigation_callback)
        m_cross_site_navigation_callback(m_view_id);
    };

    on_web_content_crashed = [this](WebContentCrashReason reason) {
      std::fprintf(stderr, "WebContent process crashed (reason %d).\n",
                   static_cast<int>(reason));
      notify_loading_state(false);
    };

    // What follows a crash: the engine has a new process ready, and says here
    // that a crash screen belongs in the page's place, and later that it no
    // longer does.
    on_crash_overlay_state_change = [this](bool) { report_crash_state(); };

    on_pointer_lock_change = [this](bool locked, String const &) {
      m_pointer_locked = locked;
      if (locked) {
        m_locked_position = m_last_pointer_position;
        m_locked_wander_x = m_locked_position.x().value();
        m_locked_wander_y = m_locked_position.y().value();
      }
      PointerLockCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_pointer_lock_callback;
      }
      if (callback)
        callback(m_view_id, locked);
      // The view asks the UI to take the pointer before the page has it. The
      // embedder takes it on the callback, and gives it back through
      // exit_pointer_lock() if it cannot.
      if (locked)
        did_capture_pointer();
    };

    set_up_passkey_prompts();
    set_up_page_prompts();
    set_up_tab_indicators();

    // The keys the page had no use for come back, for the browser's shortcuts.
    on_finish_handling_key_event = [this](Web::KeyEvent const &event) {
      UnhandledKeyCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_unhandled_key_callback;
      }
      if (callback)
        callback(m_view_id, static_cast<int>(event.type),
                 static_cast<int>(event.key),
                 static_cast<int>(event.modifiers), event.repeat);
    };

    // The engine funnels every load start/finish into this one signal, so it is
    // the only loading state FlutterBird has to follow.
    on_loading_state_change = [this](bool is_loading) {
      notify_loading_state(is_loading);
    };

    on_url_change = [this](URL::URL const &url) {
      std::lock_guard lock(m_info_mutex);
      if (m_url_change_callback) {
        auto url_string = url.to_string().to_byte_string();
        m_url_change_callback(strdup(url_string.characters()));
      }
    };

    on_title_change = [this](Utf16String const &title) {
      std::lock_guard lock(m_info_mutex);
      if (m_title_change_callback) {
        auto title_string = title.to_utf8().to_byte_string();
        m_title_change_callback(strdup(title_string.characters()));
      }
    };

    on_navigation_history_change = [this]() {
      NavigationHistoryChangeCallback callback = nullptr;
      char *payload = nullptr;

      {
        std::lock_guard lock(m_info_mutex);
        callback = m_navigation_history_change_callback;
        if (callback) {
          auto json = WebView::history_json_entries(
                          traversable().session_history())
                          .serialized()
                          .to_byte_string();
          payload = strdup(json.characters());
        }
      }

      if (callback && payload)
        callback(m_view_id, payload);
    };

    on_favicon_change = [this](Optional<Gfx::Bitmap const &> favicon,
                               Optional<URL::URL const &>) {
      // The view no longer hashes favicons itself, so the engine does it here:
      // the history store is keyed by that hash, and the embedder asks for it to
      // attach a favicon to a bookmark.
      Optional<String> favicon_hash;
      if (favicon.has_value() && g_favicon_store) {
        if (auto favicon_png = Gfx::PNGWriter::encode(*favicon);
            !favicon_png.is_error())
          favicon_hash =
              g_favicon_store->add_favicon(favicon_png.release_value());
      }

      {
        std::lock_guard lock(m_info_mutex);
        m_favicon_hash = favicon_hash;
      }

      if (favicon_hash.has_value() && g_history_store)
        g_history_store->update_favicon(url(), *favicon_hash);

      if (!favicon.has_value())
        return;

      std::lock_guard lock(m_info_mutex);
      if (m_favicon_change_callback) {
        auto const &bitmap = *favicon;
        size_t length = bitmap.width() * bitmap.height() * 4;
        uint8_t *buffer = (uint8_t *)malloc(length);
        memcpy(buffer, reinterpret_cast<const uint8_t *>(bitmap.begin()),
               length);
        m_favicon_change_callback(buffer, bitmap.width(), bitmap.height());
      }
    };

    on_finish_handling_touch_event = [this](Web::MouseEvent const &event,
                                            Web::EventResult result) {
      report_touch_result(event, result);
    };

    on_cursor_change = [this](Gfx::Cursor const &cursor) {
      std::lock_guard lock(m_info_mutex);
      if (m_cursor_change_callback)
        m_cursor_change_callback(to_cursor_type_for_flutter(cursor));
    };

    on_input_method_state_change = [this]() {
      std::lock_guard lock(m_info_mutex);
      if (!m_input_caret_rect_change_callback)
        return;
      auto const &rect = input_method_state().caret_rect;
      if (rect.has_value()) {
        m_input_caret_rect_change_callback(m_view_id, true, rect->x().value(),
                                           rect->y().value(),
                                           rect->width().value(),
                                           rect->height().value());
      } else {
        m_input_caret_rect_change_callback(m_view_id, false, 0, 0, 0, 0);
      }
    };

    // A page opened a tab or a popup window: create a Flutter view bound to the
    // traversable the engine already prepared for it, and hand back its handle
    // so the engine can name the new tab.
    on_new_web_view = [this](Web::HTML::ActivateTab activate_tab,
                             Web::HTML::WebViewHints hints,
                             WebView::CanonicalTraversable &traversable)
        -> String {
      int new_view_id = -1;
      auto handle = create_child_web_view_handle(traversable, new_view_id);
      if (handle.is_empty())
        return {};

      NewWebViewCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_new_web_view_callback;
      }

      if (callback) {
        int features = hints.popup ? LADYBIRD_WINDOW_POPUP : 0;
        int x = 0, y = 0, width = 0, height = 0;
        if (hints.screen_x.has_value()) {
          features |= LADYBIRD_WINDOW_HAS_X;
          x = hints.screen_x->value();
        }
        if (hints.screen_y.has_value()) {
          features |= LADYBIRD_WINDOW_HAS_Y;
          y = hints.screen_y->value();
        }
        if (hints.width.has_value()) {
          features |= LADYBIRD_WINDOW_HAS_WIDTH;
          width = hints.width->value();
        }
        if (hints.height.has_value()) {
          features |= LADYBIRD_WINDOW_HAS_HEIGHT;
          height = hints.height->value();
        }
        callback(new_view_id, activate_tab == Web::HTML::ActivateTab::Yes,
                 features, x, y, width, height);
      }

      return handle;
    };

    // The page closed itself (window.close(), which is how a sign-in popup
    // goes away once it is done). The view cannot be destroyed from inside
    // this call, so Flutter is told and destroys it afterwards.
    on_close = [this]() {
      std::lock_guard lock(m_info_mutex);
      m_closed_by_page = true;
      if (m_close_view_callback)
        m_close_view_callback(m_view_id);
    };

    // The page requested fullscreen (element.requestFullscreen() or a
    // <video>'s native fullscreen control). We deliberately do NOT call
    // set_is_fullscreen() here: that would confirm the transition to the
    // engine before Flutter has actually performed it, racing against the
    // viewport updates Flutter's own window-resize handling sends as a side
    // effect of that transition — whichever arrives at WebContent last wins,
    // and losing that race is what silently and permanently got fullscreen
    // stuck. Instead we just notify Flutter; it calls confirm_fullscreen_state()
    // once its own transition has actually settled (mirrors how Ladybird's
    // Qt frontend only calls set_is_fullscreen() from its
    // QEvent::WindowStateChange handler, not eagerly).
    on_fullscreen_window = [this]() {
      std::fprintf(stderr,
                   "[Fullscreen] on_fullscreen_window view=%d "
                   "viewport_size=%dx%d\n",
                   m_view_id, m_viewport_width, m_viewport_height);

      FullscreenChangeCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_fullscreen_change_callback;
      }
      if (callback)
        callback(m_view_id, true);
    };

    // The page (or the user, via Escape) exited fullscreen. See above for
    // why set_is_fullscreen() isn't called eagerly here either.
    on_exit_fullscreen_window = [this]() {
      std::fprintf(stderr,
                   "[Fullscreen] on_exit_fullscreen_window view=%d\n",
                   m_view_id);

      FullscreenChangeCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_fullscreen_change_callback;
      }
      if (callback)
        callback(m_view_id, false);
    };
  }

  // Drops every function pointer the embedder gave this view, so nothing the
  // view does afterwards calls out of the engine.
  void forget_embedder_callbacks() {
    {
      std::lock_guard lock(m_info_mutex);
      m_url_change_callback = nullptr;
      m_title_change_callback = nullptr;
      m_favicon_change_callback = nullptr;
      m_cross_site_navigation_callback = nullptr;
      m_loading_state_change_callback = nullptr;
      m_cursor_change_callback = nullptr;
      m_new_web_view_callback = nullptr;
      m_close_view_callback = nullptr;
      m_input_caret_rect_change_callback = nullptr;
      m_fullscreen_change_callback = nullptr;
      m_crash_state_callback = nullptr;
      m_tab_indicator_callback = nullptr;
      m_unhandled_key_callback = nullptr;
      m_pointer_lock_callback = nullptr;
      m_navigation_history_change_callback = nullptr;
    }
    set_context_menu_request_callback(nullptr);

    std::lock_guard lock(m_backend->callback_mutex);
    m_backend->frame_callback = nullptr;
    m_backend->frame_callback_context = nullptr;
    m_backend->resize_callback = nullptr;
  }

  void report_crash_state() {
    CrashStateCallback callback = nullptr;
    {
      std::lock_guard lock(m_info_mutex);
      callback = m_crash_state_callback;
    }
    if (!callback)
      return;
    char *crashed_url = nullptr;
    if (crash_overlay_active())
      crashed_url =
          strdup(crash_overlay_failed_url().to_byte_string().characters());
    callback(m_view_id, crashed_url, crash_overlay_is_for_memory_limit());
  }

  void notify_loading_state(bool is_loading) {
    LoadingStateChangeCallback callback = nullptr;
    {
      std::lock_guard lock(m_info_mutex);
      callback = m_loading_state_change_callback;
    }
    if (callback)
      callback(is_loading);
  }

  void resize(int width, int height) {
    m_viewport_width = width;
    m_viewport_height = height;
    sync_device_pixel_ratio();
    push_viewport();
  }

  void update_zoom_scale() {
    sync_device_pixel_ratio();
    push_viewport();
  }

  // Maps FlutterBird's own ABI event type onto the engine's. Returns nullopt
  // for a value the ABI does not define.
  static Optional<Web::MouseEvent::Type> to_engine_mouse_event_type(int type) {
    switch (type) {
    case LADYBIRD_MOUSE_DOWN:
      return Web::MouseEvent::Type::MouseDown;
    case LADYBIRD_MOUSE_UP:
      return Web::MouseEvent::Type::MouseUp;
    case LADYBIRD_MOUSE_MOVE:
      return Web::MouseEvent::Type::MouseMove;
    case LADYBIRD_MOUSE_LEAVE:
      return Web::MouseEvent::Type::MouseLeave;
    case LADYBIRD_MOUSE_WHEEL:
      return Web::MouseEvent::Type::MouseWheel;
    }
    return {};
  }

  static Web::WheelDeltaPrecision
  to_engine_wheel_delta_precision(int precision) {
    return precision == LADYBIRD_WHEEL_PRECISE
               ? Web::WheelDeltaPrecision::Precise
               : Web::WheelDeltaPrecision::Discrete;
  }

  static Web::ScrollGesturePhase
  to_engine_scroll_gesture_phase(int phase) {
    switch (phase) {
    case LADYBIRD_SCROLL_PHASE_ONGOING:
      return Web::ScrollGesturePhase::Ongoing;
    case LADYBIRD_SCROLL_PHASE_MOMENTUM:
      return Web::ScrollGesturePhase::Momentum;
    case LADYBIRD_SCROLL_PHASE_ENDED:
      return Web::ScrollGesturePhase::Ended;
    }
    return Web::ScrollGesturePhase::None;
  }

  // Shows the element at a position in the developer tools that are listening.
  void inspect_element_at(int x, int y) {
    prepare_inspect_element({x, y});
    inspect_context_menu_element();
  }

  // While developer tools are picking an element, the pointer names elements
  // instead of using the page: moving highlights, a click picks, and a click
  // with Control or Command previews. Scrolling still scrolls.
  bool handle_node_picker_mouse_event(Web::MouseEvent::Type type,
                                      Web::DevicePixelPoint position,
                                      int button, int modifiers) {
    if (!is_node_picker_active() || type == Web::MouseEvent::Type::MouseWheel)
      return false;
    if (type == Web::MouseEvent::Type::MouseMove) {
      node_picker_hover(position);
    } else if (type == Web::MouseEvent::Type::MouseLeave) {
      clear_node_picker();
    } else if (type == Web::MouseEvent::Type::MouseUp &&
               static_cast<Web::UIEvents::MouseButton>(button) ==
                   Web::UIEvents::MouseButton::Primary) {
      if (modifiers &
          (Web::UIEvents::Mod_Ctrl | Web::UIEvents::Mod_Super))
        node_picker_preview(position);
      else
        node_picker_pick(position);
    }
    return true;
  }

  void dispatch_mouse_event(int abi_type, int x, int y, int button, int buttons,
                            int modifiers, double wheel_delta_x,
                            double wheel_delta_y, int abi_precision,
                            int abi_phase) {
    auto type = to_engine_mouse_event_type(abi_type);
    if (!type.has_value()) {
      std::fprintf(stderr,
                   "dispatch_mouse_event: unknown event type %d\n", abi_type);
      return;
    }

    Web::DevicePixelPoint position = {x, y};
    Web::DevicePixelPoint screen_position = {x, y};
    if (m_pointer_locked) {
      position = m_locked_position;
      screen_position = {static_cast<int>(m_locked_wander_x),
                         static_cast<int>(m_locked_wander_y)};
    } else {
      m_last_pointer_position = position;
    }

    if (handle_node_picker_mouse_event(*type, position, button, modifiers))
      return;

    // Flutter says which of its input produced the deltas and where they sit in
    // their gesture (see window.dart: a touchpad's pan steps against a mouse
    // wheel's notches, and the framework's own momentum steps), so the engine
    // gets the same picture Ladybird's Qt frontend gives it: precise phased
    // steps for a trackpad, discrete phase-less ones for a wheel.
    auto wheel_delta_precision = to_engine_wheel_delta_precision(abi_precision);
    auto scroll_gesture_phase = to_engine_scroll_gesture_phase(abi_phase);
    auto wheel_tick_120ths_x =
        Web::wheel_tick_120ths_from_pixel_delta(wheel_delta_x,
                                                wheel_delta_precision);
    auto wheel_tick_120ths_y =
        Web::wheel_tick_120ths_from_pixel_delta(wheel_delta_y,
                                                wheel_delta_precision);

    if (*type == Web::MouseEvent::Type::MouseWheel)
      m_probe_wheel_input_ns.store(probe_now_ns(), std::memory_order_relaxed);

    enqueue_input_event(
        Web::MouseEvent{*type,
                        position,
                        screen_position,
                        static_cast<Web::UIEvents::MouseButton>(button),
                        static_cast<Web::UIEvents::MouseButton>(buttons),
                        static_cast<Web::UIEvents::KeyModifier>(modifiers),
                        wheel_delta_x,
                        wheel_delta_y,
                        wheel_tick_120ths_x,
                        wheel_tick_120ths_y,
                        wheel_delta_precision,
                        scroll_gesture_phase,
                        click_count_for(*type, button, position),
                        nullptr});
  }

#ifdef __ANDROID__
  // The plugin draws the displayed frame from the buffer the compositor painted
  // it into, and the compositor must not paint into it again until that is done.
  // The frame that replaces it is still taken in at once.
  void release_backing_store(i32 bitmap_id) override {
    if (s_frames_in_use > 0) {
      m_deferred_backing_store_releases.append(bitmap_id);
      return;
    }
    WebView::ViewImplementation::release_backing_store(bitmap_id);
  }

  void release_deferred_backing_stores() {
    auto bitmap_ids = move(m_deferred_backing_store_releases);
    m_deferred_backing_store_releases.clear();
    for (auto bitmap_id : bitmap_ids)
      WebView::ViewImplementation::release_backing_store(bitmap_id);
  }

  AK::Vector<i32> m_deferred_backing_store_releases;
#endif

  // How many presses in a row this one is, which the page uses to select a
  // word (two) or a paragraph (three). The embedder is what counts them, as
  // Ladybird's own frontends do: a press near the last one, soon enough after
  // it, adds to the run; any other starts a new one. A release has its press's
  // count.
  int click_count_for(Web::MouseEvent::Type type, int button,
                      Web::DevicePixelPoint position) {
    if (type == Web::MouseEvent::Type::MouseUp)
      return m_click_count;
    if (type != Web::MouseEvent::Type::MouseDown)
      return 0;
    auto const now = std::chrono::steady_clock::now();
    auto const elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                             now - m_last_click_time)
                             .count();
    auto const distance = std::abs(position.x().value() -
                                   m_last_click_position.x().value()) +
                          std::abs(position.y().value() -
                                   m_last_click_position.y().value());
    if (m_click_count > 0 && button == m_last_click_button &&
        elapsed < 500 && distance < 20)
      ++m_click_count;
    else
      m_click_count = 1;
    m_last_click_time = now;
    m_last_click_position = position;
    m_last_click_button = button;
    return m_click_count;
  }

  // When the last wheel input reached the engine, for the macOS plugin's
  // latency probe (LADYBIRD_LATENCY_PROBE=1), on the clock it reads.
  std::atomic<uint64_t> m_probe_wheel_input_ns{0};
  static uint64_t probe_now_ns() {
#ifdef __APPLE__
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
#endif
  }
  int m_click_count{0};
  int m_last_click_button{0};
  std::chrono::steady_clock::time_point m_last_click_time{};
  Web::DevicePixelPoint m_last_click_position{};

  void dispatch_touch_event(int phase, int pointer_id, int x, int y,
                            double width, double height, double pressure) {
    Web::MouseEvent::Type type;
    switch (phase) {
    case LADYBIRD_TOUCH_DOWN:
      type = Web::MouseEvent::Type::MouseDown;
      break;
    case LADYBIRD_TOUCH_UP:
      type = Web::MouseEvent::Type::MouseUp;
      break;
    case LADYBIRD_TOUCH_MOVE:
      type = Web::MouseEvent::Type::MouseMove;
      break;
    case LADYBIRD_TOUCH_CANCEL:
      type = Web::MouseEvent::Type::MouseCancel;
      break;
    default:
      std::fprintf(stderr, "dispatch_touch_event: unknown phase %d\n", phase);
      return;
    }
    auto const is_press_or_release = phase == LADYBIRD_TOUCH_DOWN ||
                                     phase == LADYBIRD_TOUCH_UP;
    auto const is_in_contact = phase == LADYBIRD_TOUCH_DOWN ||
                               phase == LADYBIRD_TOUCH_MOVE;

    Web::PointerProperties properties;
    properties.pointer_id = pointer_id;
    properties.pointer_type = Web::PointerType::Touch;
    properties.width = width;
    properties.height = height;
    properties.pressure = is_in_contact ? pressure : 0;

    Web::DevicePixelPoint position = {x, y};
    Web::MouseEvent event{
        type,
        position,
        position,
        phase == LADYBIRD_TOUCH_MOVE ? Web::UIEvents::MouseButton::None
                                     : Web::UIEvents::MouseButton::Primary,
        is_in_contact ? Web::UIEvents::MouseButton::Primary
                      : Web::UIEvents::MouseButton::None,
        Web::UIEvents::KeyModifier::Mod_None,
        0,
        0,
        0,
        0,
        Web::WheelDeltaPrecision::Discrete,
        Web::ScrollGesturePhase::None,
        is_press_or_release ? 1 : 0,
        nullptr};
    event.pointer_data = Web::PointerInputData{properties};
    enqueue_input_event(move(event));
  }

  void report_touch_result(Web::MouseEvent const &event,
                           Web::EventResult result) {
    auto const *pointer = event.pointer_data.ptr();
    // A step that was merged into a later one says nothing about the page.
    if (!pointer || result == Web::EventResult::Dropped)
      return;
    int phase = LADYBIRD_TOUCH_MOVE;
    if (event.type == Web::MouseEvent::Type::MouseDown)
      phase = LADYBIRD_TOUCH_DOWN;
    else if (event.type == Web::MouseEvent::Type::MouseUp)
      phase = LADYBIRD_TOUCH_UP;
    else if (event.type == Web::MouseEvent::Type::MouseCancel)
      phase = LADYBIRD_TOUCH_CANCEL;

    TouchResultCallback callback = nullptr;
    {
      std::lock_guard lock(m_info_mutex);
      callback = m_touch_result_callback;
    }
    if (callback)
      callback(m_view_id, pointer->pointer_id, phase,
               result == Web::EventResult::Cancelled);
  }

  void dispatch_key_event(Web::KeyEvent::Type type, int keycode, int modifiers,
                          uint32_t code_point, bool repeat) {
    if (is_node_picker_active() &&
        static_cast<Web::UIEvents::KeyCode>(keycode) ==
            Web::UIEvents::KeyCode::Key_Escape) {
      if (type == Web::KeyEvent::Type::KeyDown)
        node_picker_cancel();
      return;
    }
    enqueue_input_event(
        Web::KeyEvent{type, static_cast<Web::UIEvents::KeyCode>(keycode),
                      static_cast<Web::UIEvents::KeyModifier>(modifiers),
                      code_point, repeat,
                      type == Web::KeyEvent::Type::KeyDown &&
                          code_point != 0});
  }

  virtual ~FlutterViewImpl() {
    dismiss_passkey_prompts(m_view_id);
    dismiss_page_prompts(m_view_id);
  }

  // What a passkey ceremony in this view asks of the user is the app's to ask.
  void set_up_passkey_prompts() {
    on_request_passkey_choice = [this](WebView::PasskeyChoiceKind kind,
                                       String const &rp_id,
                                       Vector<Utf16String> const &options,
                                       WebView::PasskeyChoiceCallback chosen) {
      if (!g_passkey_prompt_callback) {
        chosen({});
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "choice"sv);
      prompt.set("choice"sv, name_of(kind));
      prompt.set("rpId"sv, rp_id);
      JsonArray names;
      for (auto const &option : options)
        names.must_append(option.to_utf8());
      prompt.set("options"sv, move(names));
      show_passkey_prompt(
          m_view_id, prompt,
          [chosen = move(chosen)](JsonObject const &answer) {
            chosen(answer.get_u32("choice"sv));
          });
    };
    on_request_security_key_prompt =
        [this](WebView::SecurityKeyPromptKind kind, String const &rp_id,
               ReadonlyBytes qr_code, Function<void()> on_cancel) {
          JsonObject prompt;
          prompt.set("kind"sv, "securityKey"sv);
          prompt.set("creating"sv,
                     kind == WebView::SecurityKeyPromptKind::CreatePasskey);
          prompt.set("rpId"sv, rp_id);
          // One byte for each module of the code's square.
          if (!qr_code.is_empty())
            prompt.set("qrCode"sv, base64url(qr_code));
          show_passkey_prompt(
              m_view_id, prompt,
              [on_cancel = move(on_cancel)](JsonObject const &) {
                on_cancel();
              });
        };
    on_update_phone_prompt = [this](WebView::PhonePromptState state) {
      JsonObject prompt;
      prompt.set("kind"sv, "phone"sv);
      prompt.set("state"sv, name_of(state));
      show_passkey_prompt(m_view_id, prompt);
    };
    on_dismiss_passkey_prompt = [this] {
      dismiss_passkey_prompts(m_view_id);
      JsonObject prompt;
      prompt.set("kind"sv, "dismiss"sv);
      show_passkey_prompt(m_view_id, prompt);
    };
    on_request_pin = [this](WebView::PinPromptReason reason,
                            String const &rp_id,
                            Function<void(Optional<String>)> on_pin) {
      if (!g_passkey_prompt_callback) {
        on_pin({});
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "pin"sv);
      prompt.set("reason"sv, name_of(reason));
      prompt.set("rpId"sv, rp_id);
      show_passkey_prompt(m_view_id, prompt,
                          [on_pin = move(on_pin)](JsonObject const &answer) {
                            Optional<String> pin;
                            if (auto text = answer.get_string("pin"sv);
                                text.has_value())
                              pin = String(*text);
                            on_pin(move(pin));
                          });
    };
    on_show_passkey_message = [this](WebView::PasskeyMessage message,
                                     String const &rp_id) {
      JsonObject prompt;
      prompt.set("kind"sv, "message"sv);
      prompt.set("message"sv, name_of(message));
      prompt.set("rpId"sv, rp_id);
      show_passkey_prompt(m_view_id, prompt);
    };
  }

  // What a page asks of the user is the app's to ask: see "Page prompts".
  // The question about pasting that is up, or 0.
  uint64_t m_paste_prompt{0};

  void set_up_page_prompts() {
    on_request_alert = [this](Utf16String const &message) {
      if (!g_page_prompt_callback) {
        alert_closed();
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "alert"sv);
      prompt.set("message"sv, message.to_utf8());
      show_page_prompt(m_view_id, move(prompt), [this](JsonObject const &) {
        alert_closed();
        return true;
      });
    };

    // A page that asks to read the clipboard. Refused unless the user says.
    on_request_paste_confirmation = [this](Function<void(bool)> on_answer) {
      if (!g_page_prompt_callback) {
        on_answer(false);
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "paste"sv);
      m_paste_prompt = show_page_prompt(
          m_view_id, move(prompt),
          [this, on_answer = move(on_answer)](JsonObject const &answer) mutable {
            m_paste_prompt = 0;
            on_answer(answer.get_bool("accepted"sv).value_or(false));
            return true;
          });
    };

    on_cancel_paste_confirmation = [this] {
      withdraw_page_prompt(m_view_id, m_paste_prompt);
      m_paste_prompt = 0;
    };

    on_request_confirm = [this](Utf16String const &message) {
      if (!g_page_prompt_callback) {
        confirm_closed(false);
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "confirm"sv);
      prompt.set("message"sv, message.to_utf8());
      show_page_prompt(m_view_id, move(prompt),
                       [this](JsonObject const &answer) {
                         confirm_closed(
                             answer.get_bool("accepted"sv).value_or(false));
                         return true;
                       });
    };

    on_request_prompt = [this](Utf16String const &message,
                               Utf16String const &default_) {
      if (!g_page_prompt_callback) {
        prompt_closed({});
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "prompt"sv);
      prompt.set("message"sv, message.to_utf8());
      prompt.set("default"sv, default_.to_utf8());
      show_page_prompt(
          m_view_id, move(prompt), [this](JsonObject const &answer) {
            if (auto value = answer.get_string("value"sv); value.has_value())
              prompt_closed(Utf16String::from_utf8(*value));
            else
              prompt_closed({});
            return true;
          });
    };

    // A page that is left with no answer is left.
    on_request_before_unload = [this](String const &,
                                      Function<void(bool)> on_complete) {
      if (!g_page_prompt_callback) {
        on_complete(true);
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "beforeunload"sv);
      show_page_prompt(m_view_id, move(prompt),
                       [on_complete = move(on_complete)](
                           JsonObject const &answer) mutable {
                         on_complete(
                             answer.get_bool("accepted"sv).value_or(true));
                         return true;
                       });
    };

    on_request_file_picker = [this](Web::HTML::FileFilter const &filter,
                                    Web::HTML::AllowMultipleFiles multiple) {
      if (!g_page_prompt_callback) {
        file_picker_closed({});
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "file"sv);
      prompt.set("multiple"sv, multiple == Web::HTML::AllowMultipleFiles::Yes);
      prompt.set("accept"sv, file_filter_json(filter));
      show_page_prompt(
          m_view_id, move(prompt), [this](JsonObject const &answer) {
            Vector<Web::HTML::SelectedFile> files;
            if (auto paths = answer.get_array("paths"sv); paths.has_value()) {
              paths->for_each([&](JsonValue const &path) {
                if (!path.is_string())
                  return;
                auto file = WebView::create_selected_file(
                    path.as_string().to_byte_string());
                if (file.is_error())
                  warnln("Unable to open file {}: {}", path.as_string(),
                         file.error());
                else
                  files.append(file.release_value());
              });
            }
            file_picker_closed(move(files));
            return true;
          });
    };

    on_request_select_dropdown = [this](u64 request_id,
                                        Gfx::IntRect select_rect,
                                        float item_font_size,
                                        Vector<Web::HTML::SelectItem> items) {
      // The suggestions of a <datalist> come the same way; the app has no
      // popup for them yet, so the page hears that none was chosen.
      if (!g_page_prompt_callback ||
          (!items.is_empty() &&
           items.first().has<Web::HTML::DataListSuggestion>())) {
        select_dropdown_closed(request_id, {});
        return;
      }
      auto position = select_rect.bottom_left();
      auto minimum_width = select_rect.width();
      JsonObject prompt;
      prompt.set("kind"sv, "select"sv);
      // In device pixels from the top left of the page, as everything the
      // engine is given of the view is.
      prompt.set("x"sv, position.x());
      prompt.set("y"sv, position.y());
      prompt.set("minWidth"sv, minimum_width);
      prompt.set("itemFontSize"sv, item_font_size);
      prompt.set("items"sv, select_items_json(items));
      show_page_prompt(m_view_id, move(prompt),
                       [this, request_id](JsonObject const &answer) {
                         select_dropdown_closed(request_id,
                                                answer.get_u32("id"sv));
                         return true;
                       });
    };

    on_request_color_picker = [this](Color current_color) {
      if (!g_page_prompt_callback) {
        color_picker_update({}, Web::HTML::ColorPickerUpdateState::Closed);
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "color"sv);
      prompt.set("color"sv, MUST(String::formatted(
                                "#{:02x}{:02x}{:02x}", current_color.red(),
                                current_color.green(), current_color.blue())));
      show_page_prompt(
          m_view_id, move(prompt), [this](JsonObject const &answer) {
            Optional<Color> color;
            if (auto text = answer.get_string("color"sv); text.has_value())
              color = Color::from_string(text->bytes_as_string_view());
            // The page follows the colour as it is picked, and the question
            // stays open until the user is done with it.
            bool done = answer.get_bool("done"sv).value_or(true);
            color_picker_update(color,
                                done
                                    ? Web::HTML::ColorPickerUpdateState::Closed
                                    : Web::HTML::ColorPickerUpdateState::Update);
            return done;
          });
    };

    on_request_date_picker = [this](Utf16String const &input_type,
                                    Utf16String const &value,
                                    Utf16String const &minimum,
                                    Utf16String const &maximum) {
      if (!g_page_prompt_callback) {
        date_picker_closed({});
        return;
      }
      JsonObject prompt;
      prompt.set("kind"sv, "date"sv);
      prompt.set("inputType"sv, input_type.to_utf8());
      prompt.set("value"sv, value.to_utf8());
      prompt.set("min"sv, minimum.to_utf8());
      prompt.set("max"sv, maximum.to_utf8());
      show_page_prompt(
          m_view_id, move(prompt), [this](JsonObject const &answer) {
            if (auto picked = answer.get_string("value"sv); picked.has_value())
              date_picker_closed(Utf16String::from_utf8(*picked));
            else
              date_picker_closed({});
            return true;
          });
    };

    // What a form says is wrong with a field, shown where the field is. It
    // asks for no answer.
    on_show_validation_message = [this](Gfx::IntPoint position,
                                        Utf16String const &message) {
      if (!g_page_prompt_callback)
        return;
      JsonObject prompt;
      prompt.set("kind"sv, "validation"sv);
      prompt.set("x"sv, position.x());
      prompt.set("y"sv, position.y());
      prompt.set("message"sv, message.to_utf8());
      show_page_prompt(m_view_id, move(prompt));
    };
  }

  // Whether the tab plays audio, and whether it uses the location, the
  // microphone or the camera, for the tab's strip.
  void set_up_tab_indicators() {
    on_tab_indicator_change = [this](WebView::TabIndicator indicator,
                                     bool visible) {
      TabIndicatorCallback callback = nullptr;
      {
        std::lock_guard lock(m_info_mutex);
        callback = m_tab_indicator_callback;
      }
      if (callback)
        callback(m_view_id, static_cast<int>(indicator), visible);
    };
  }

private:
  explicit FlutterViewImpl(int view_id)
      : WebView::ViewImplementation(WebView::IsPrivate::No), m_view_id(view_id) {
    m_backend = create_view_backend();
  }

  virtual Web::DevicePixelSize viewport_size() const override {
    return {m_viewport_width, m_viewport_height};
  }
  virtual Gfx::IntPoint
  to_content_position(Gfx::IntPoint widget_position) const override {
    return widget_position;
  }
  virtual Gfx::IntPoint
  to_widget_position(Gfx::IntPoint content_position) const override {
    return content_position;
  }

  // With the history store owned by the UI, a view is what records its visits,
  // titles and favicons, as the Qt frontend's RemoteView does.
  virtual void did_visit_page(URL::URL const &url,
                              Optional<String> const &title,
                              WebView::HistoryVisitTransition transition) override {
    if (is_private() != WebView::IsPrivate::No || !g_history_store)
      return;

    g_history_store->record_visit(url, title, UnixDateTime::now(), transition);
    if (auto hash = favicon_hash(); hash.has_value())
      g_history_store->update_favicon(url, *hash);
  }

  virtual void did_change_visited_page_title(URL::URL const &url,
                                             String const &title) override {
    if (is_private() == WebView::IsPrivate::No && g_history_store)
      g_history_store->update_title(url, title);
  }

  virtual void did_make_link_to_highlight(Optional<URL::URL> url) override {
    m_link_to_highlight = move(url);
  }

  Core::AnonymousBuffer m_system_theme_buffer;

#ifdef __ANDROID__
  OwnPtr<AndroidFrameBuffer> m_android_frame_buffer;
  bool m_logged_unsupported_ahb_format{false};
  bool m_logged_android_copy_fallback{false};
#endif
  bool m_is_shown{true};
};

#include <map>
// View registry — owns all FlutterViewImpl instances.
static std::map<int, AK::OwnPtr<FlutterViewImpl>> g_web_views;

// Adopts an already-prepared traversable (a tab or popup the page opened) into
// a fresh Flutter view and returns its window handle.
String FlutterViewImpl::create_child_web_view_handle(
    WebView::CanonicalTraversable &traversable, int &new_view_id) {
  new_view_id = -1;

  auto created_view = FlutterViewImpl::create(g_next_view_id++).release_value();
  MUST(created_view->initialize_tab(Web::HTML::VisibilityState::Visible, traversable));
  created_view->attach_signals();

  new_view_id = created_view->m_view_id;
  auto handle = created_view->handle();
  g_web_views[new_view_id] = std::move(created_view);
  return handle;
}

// Creates a view with a tab of its own -- no traversable to adopt -- for a tab
// the engine opens by itself rather than one the embedder or a page asked for.
// View Source is the one such case: the engine answers a source request by
// handing the embedder a brand-new tab holding the highlighted source.
// Mirrors what create_web_view() does for an embedder-requested tab.
static int create_blank_web_view() {
  auto created_view = FlutterViewImpl::create(g_next_view_id++).release_value();
  created_view->start_tab();

  int const new_view_id = created_view->m_view_id;
  g_web_views[new_view_id] = std::move(created_view);
  if (g_active_view_id == -1)
    g_active_view_id = new_view_id;
  return new_view_id;
}

// Looks up the new-web-view callback the Flutter side registers per view. Such
// a callback is what turns an engine-created view into a tab widget, and every
// view carries the same Dart handler, so the active view answers for the tab the
// engine is about to open. Views whose Dart controller has been disposed have no
// handler left, so any view that still has one is a better answer than none.
static NewWebViewCallback new_web_view_callback_from_views() {
  if (auto it = g_web_views.find(g_active_view_id); it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    if (it->second->m_new_web_view_callback)
      return it->second->m_new_web_view_callback;
  }

  for (auto const &[view_id, view] : g_web_views) {
    std::lock_guard lock(view->m_info_mutex);
    if (view->m_new_web_view_callback)
      return view->m_new_web_view_callback;
  }
  return nullptr;
}

static StringView
download_status_to_string(WebView::FileDownloader::DownloadStatus status) {
  switch (status) {
  case WebView::FileDownloader::DownloadStatus::InProgress:
    return "in-progress"sv;
  case WebView::FileDownloader::DownloadStatus::Paused:
    return "paused"sv;
  case WebView::FileDownloader::DownloadStatus::Completed:
    return "completed"sv;
  case WebView::FileDownloader::DownloadStatus::Canceled:
    return "canceled"sv;
  case WebView::FileDownloader::DownloadStatus::Failed:
    return "failed"sv;
  }
  VERIFY_NOT_REACHED();
}

static JsonObject
serialize_download(WebView::FileDownloader::Download const &download) {
  JsonObject serialized;
  serialized.set("id"sv, download.id);
  serialized.set("url"sv, download.url.serialize());
  serialized.set("fileName"sv, String::from_utf8_with_replacement_character(
                                   download.destination.basename(),
                                   String::WithBOMHandling::No));
  serialized.set("destination"sv, String::from_utf8_with_replacement_character(
                                      download.destination.string().view(),
                                      String::WithBOMHandling::No));
  serialized.set("status"sv, download_status_to_string(download.status));
  serialized.set("downloadedSize"sv, download.downloaded_size);
  serialized.set("totalSize"sv, download.total_size.has_value()
                                    ? JsonValue{*download.total_size}
                                    : JsonValue{});
  serialized.set("error"sv, download.error.value_or(String{}));
  return serialized;
}

// Bridges WebView::FileDownloader's observer pattern to Flutter. Constructed
// once from init_ladybird(); the FileDownloaderObserver base ctor/dtor
// self-register with FileDownloader, so no manual add_observer call is
// needed here.
class FlutterFileDownloaderObserver final
    : public WebView::FileDownloaderObserver {
  AK_ALLOC_WITH_KMALLOC;

public:
  virtual void
  download_added(WebView::FileDownloader::Download const &download) override {
    notify(download);
  }
  virtual void
  download_updated(WebView::FileDownloader::Download const &download) override {
    notify(download);
  }
  virtual void download_removed(u64 id, WebView::IsPrivate) override {
    if (g_download_removed_callback)
      g_download_removed_callback(id);
  }

private:
  void notify(WebView::FileDownloader::Download const &download) {
    if (!g_download_update_callback)
      return;
    auto json = serialize_download(download).serialized().to_byte_string();
    g_download_update_callback(strdup(json.characters()));
  }
};

static AK::OwnPtr<FlutterFileDownloaderObserver> g_download_observer;

#ifdef __APPLE__
// Hands a path to /usr/bin/open: plain for "Open" (the default handler for the
// file type), "-R" to reveal it in Finder. Returning false means the spawn
// itself failed, leaving the caller to fall back to upstream's behavior.
static bool open_path_with_host(ByteString const &path, bool reveal_in_folder) {
  if (path.is_empty())
    return false;

  char const *argv[4];
  int argc = 0;
  argv[argc++] = "/usr/bin/open";
  if (reveal_in_folder)
    argv[argc++] = "-R";
  argv[argc++] = path.characters();
  argv[argc] = nullptr;

  // Close-on-exec for every other descriptor, so the helper cannot inherit the
  // engine's IPC sockets and leave a peer waiting on one until it exits.
  posix_spawnattr_t attributes;
  if (posix_spawnattr_init(&attributes) != 0)
    return false;
  posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);

  pid_t pid = 0;
  int const result = posix_spawn(&pid, argv[0], nullptr, &attributes,
                                 const_cast<char **>(argv), *_NSGetEnviron());
  posix_spawnattr_destroy(&attributes);
  return result == 0;
}
#elif defined(_WIN32)
// The shell opens it with the program the user chose for it, or shows it in
// Explorer.
static bool open_path_with_host(ByteString const &path, bool reveal_in_folder) {
  return !path.is_empty() &&
         windows_open_path(path.characters(), reveal_in_folder);
}
#else
// Only macOS and Windows have a host handler / file manager wired up here;
// everywhere else the caller falls back to upstream's implementation.
static bool open_path_with_host(ByteString const &, bool) { return false; }
#endif

// ---------------------------------------------------------------------------
// Picture-in-Picture
// ---------------------------------------------------------------------------

static PictureInPictureEventCallback g_picture_in_picture_callback = nullptr;
static Gfx::IntSize g_picture_in_picture_screen_size{1440, 900};

class FlutterPictureInPictureWindow;
static std::map<int, FlutterPictureInPictureWindow *> g_picture_in_picture_windows;

// The engine's handle on the window Flutter floats a video in. The view it
// shows is held with every other view; the window itself is Flutter's.
class FlutterPictureInPictureWindow final : public WebView::PictureInPictureWindow {
  AK_ALLOC_WITH_KMALLOC;

public:
  FlutterPictureInPictureWindow(int owner_view_id, int view_id, Gfx::IntSize size,
                                FlutterViewImpl &view)
      : m_owner_view_id(owner_view_id), m_view_id(view_id), m_size(size), m_view(view) {
    // Takes over the view's close and crash handlers.
    report_page_close_of(m_view);
    m_view.on_picture_in_picture_control_activated = [this](auto control) {
      bool back_to_tab = control == Compositing::PictureInPictureControl::BackToTab;
      if (back_to_tab)
        report(LADYBIRD_PIP_BACK_TO_TAB);
      // Closing destroys this window, so nothing may follow it.
      if (on_close)
        on_close(back_to_tab ? VideoKeepsPlaying::Yes : VideoKeepsPlaying::No);
    };
    g_picture_in_picture_windows[m_view_id] = this;
  }

  virtual ~FlutterPictureInPictureWindow() override {
    g_picture_in_picture_windows.erase(m_view_id);
    m_view.on_close = nullptr;
    m_view.on_web_content_crashed = nullptr;
    report(LADYBIRD_PIP_CLOSED);
    // This can run inside one of the view's own callbacks, so the view goes
    // on a later turn of the event loop. Destroying it twice is harmless.
    Core::deferred_invoke([view_id = m_view_id] { destroy_web_view(view_id); });
  }

  virtual Gfx::IntSize size() const override { return m_size; }
  virtual String handle() const override { return m_view.handle(); }
  virtual void hide() override { report(LADYBIRD_PIP_HIDE); }

  virtual void set_video_size(Gfx::IntSize video_size) override {
    auto size = size_for_video_size(m_size, video_size, g_picture_in_picture_screen_size);
    if (size == m_size)
      return;
    m_size = size;
    report(LADYBIRD_PIP_RESIZE);
    if (on_resize)
      on_resize(size);
  }

  void resized_by_user(Gfx::IntSize size) {
    if (size == m_size)
      return;
    m_size = size;
    if (on_resize)
      on_resize(size);
  }

private:
  void report(int event) {
    if (g_picture_in_picture_callback)
      g_picture_in_picture_callback(m_owner_view_id, m_view_id, event, m_size.width(), m_size.height());
  }

  int m_owner_view_id;
  int m_view_id;
  Gfx::IntSize m_size;
  FlutterViewImpl &m_view;
};

static OwnPtr<WebView::PictureInPictureWindow>
create_flutter_picture_in_picture_window(WebView::WebContentPage &requesting_page,
                                         WebView::CanonicalTraversable &traversable,
                                         Gfx::IntSize video_size) {
  if (!g_picture_in_picture_callback)
    return {};

  // Every view in this application is one of these.
  auto &owner = static_cast<FlutterViewImpl &>(requesting_page.view());
  auto size = WebView::PictureInPictureWindow::initial_size(video_size, g_picture_in_picture_screen_size);

  auto created_view = FlutterViewImpl::create(g_next_view_id++).release_value();
  created_view->prepare_for_picture_in_picture(traversable, size);

  auto view_id = created_view->m_view_id;
  auto &view = *created_view;
  g_web_views[view_id] = std::move(created_view);

  auto window = make<FlutterPictureInPictureWindow>(owner.m_view_id, view_id, size, view);
  g_picture_in_picture_callback(owner.m_view_id, view_id, LADYBIRD_PIP_OPEN, size.width(), size.height());
  return window;
}

// ---------------------------------------------------------------------------
// WebExtensions. The extension runtime is Ladybird's own: the application
// loads and runs the extensions, and this is the embedder's half of it -- what
// Ladybird's Qt and Hub UIs do. Flutter gets one stream of JSON events and
// answers with one JSON command.
// ---------------------------------------------------------------------------

namespace flutter_extensions {

ExtensionEventCallback g_event_callback = nullptr;

void emit(JsonObject event) {
  if (!g_event_callback)
    return;
  auto bytes = JsonValue(move(event)).serialized().to_byte_string();
  g_event_callback(strdup(bytes.characters()));
}

// The embedder names a tab by the ID this engine handed out, Ladybird by its own.
int embedder_view_id_for(Optional<u64> view_id) {
  if (!view_id.has_value())
    return -1;
  for (auto const &entry : g_web_views) {
    if (entry.second->view_id() == *view_id)
      return entry.first;
  }
  return -1;
}

FlutterViewImpl *view_of_embedder_id(u64 embedder_view_id) {
  auto it = g_web_views.find(static_cast<int>(embedder_view_id));
  return it == g_web_views.end() ? nullptr : it->second.ptr();
}

JsonArray groups_json(Vector<WebView::ExtensionPermissionGroup> const &groups) {
  JsonArray result;
  for (auto const &group : groups) {
    JsonObject object;
    object.set("heading"sv, group.heading);
    JsonArray lines;
    for (auto const &line : group.lines)
      lines.must_append(line);
    object.set("lines"sv, move(lines));
    result.must_append(move(object));
  }
  return result;
}

JsonValue color_json(Optional<Array<u8, 4>> const &rgba) {
  if (!rgba.has_value())
    return JsonValue {};
  JsonArray array;
  for (auto channel : *rgba)
    array.must_append(static_cast<int>(channel));
  return array;
}

// The pixels of a bitmap as base64 RGBA, which Flutter draws as it is.
JsonValue icon_json(Optional<Gfx::ShareableBitmap> const &icon) {
  if (!icon.has_value() || !icon->is_valid())
    return JsonValue {};
  auto bitmap = icon->bitmap();
  if (!bitmap)
    return JsonValue {};
  auto width = bitmap->width();
  auto height = bitmap->height();
  ByteBuffer rgba;
  if (rgba.try_resize(static_cast<size_t>(width) * height * 4).is_error())
    return JsonValue {};
  auto swap_red_and_blue = bitmap->format() == Gfx::BitmapFormat::BGRA8888 ||
                           bitmap->format() == Gfx::BitmapFormat::BGRx8888;
  for (int y = 0; y < height; ++y) {
    auto const *row = bitmap->scanline_u8(y);
    auto *out = rgba.data() + static_cast<size_t>(y) * width * 4;
    for (int x = 0; x < width; ++x) {
      out[x * 4 + 0] = row[x * 4 + (swap_red_and_blue ? 2 : 0)];
      out[x * 4 + 1] = row[x * 4 + 1];
      out[x * 4 + 2] = row[x * 4 + (swap_red_and_blue ? 0 : 2)];
      out[x * 4 + 3] = row[x * 4 + 3];
    }
  }
  auto encoded = MUST(encode_base64(rgba.bytes()));
  JsonObject object;
  object.set("width"sv, width);
  object.set("height"sv, height);
  object.set("rgba"sv, encoded);
  return object;
}

WebView::ExtensionToolbarIcons &toolbar_icons();
WebView::ExtensionToolbarIcons &sidebar_icons();
HashMap<u64, Gfx::ShareableBitmap> &action_icons_in_use();

void send_actions();

WebView::ExtensionToolbarIcons &toolbar_icons() {
  static NeverDestroyed<WebView::ExtensionToolbarIcons> icons {
      [] { send_actions(); }};
  return *icons;
}

WebView::ExtensionToolbarIcons &sidebar_icons() {
  static NeverDestroyed<WebView::ExtensionToolbarIcons> icons {
      [] { send_actions(); }};
  return *icons;
}

HashMap<u64, Gfx::ShareableBitmap> &action_icons_in_use() {
  static NeverDestroyed<HashMap<u64, Gfx::ShareableBitmap>> icons;
  return *icons;
}

// The icon a toolbar button shows: the one its extension set, as pixels, or the
// manifest's, once it is decoded.
Optional<Gfx::ShareableBitmap> action_icon(
    WebView::Extension const &extension,
    WebView::ExtensionActionState const &state,
    HashMap<u64, Gfx::ShareableBitmap> &icons_in_use) {
  if (state.icon_serial == 0)
    return toolbar_icons().icon_of(extension);
  if (auto icon = icons_in_use.get(state.icon_serial); icon.has_value())
    return *icon;
  Optional<Gfx::ShareableBitmap> icon;
  if (auto kept = action_icons_in_use().get(state.icon_serial); kept.has_value())
    icon = *kept;
  if (!icon.has_value()) {
    auto size = Gfx::IntSize {static_cast<int>(state.icon_width),
                              static_cast<int>(state.icon_height)};
    auto bitmap = Gfx::Bitmap::create_shareable(
        Gfx::BitmapFormat::RGBA8888, Gfx::AlphaType::Unpremultiplied, size);
    if (bitmap.is_error() ||
        state.icon_rgba.size() !=
            static_cast<size_t>(size.width()) * size.height() * 4)
      return toolbar_icons().icon_of(extension);
    for (int y = 0; y < size.height(); ++y)
      memcpy(bitmap.value()->scanline_u8(y),
             state.icon_rgba.offset_pointer(y * size.width() * 4),
             size.width() * 4);
    icon = bitmap.value()->to_shareable_bitmap();
  }
  icons_in_use.set(state.icon_serial, *icon);
  return icon;
}

JsonObject action_state_json(WebView::Extension &extension,
                             Optional<u64> tab_id, bool sidebar,
                             HashMap<u64, Gfx::ShareableBitmap> &icons_in_use,
                             bool &exists) {
  exists = false;
  auto state = extension.toolbar_state(tab_id, sidebar);
  if (!state.has_value())
    return {};
  exists = true;
  JsonObject object;
  object.set("title"sv, state->title);
  object.set("badgeText"sv, state->badge_text);
  object.set("badgeBackground"sv, color_json(state->badge_background_color));
  object.set("badgeColor"sv, color_json(state->badge_text_color));
  object.set("enabled"sv, state->enabled);
  object.set("icon"sv,
             icon_json(sidebar && !state->icon_serial
                           ? sidebar_icons().icon_of(extension, true)
                           : action_icon(extension, *state, icons_in_use)));
  return object;
}

// What the toolbar shows, for every loaded extension: the buttons, with what
// each shows for the tabs a window shows.
void send_actions() {
  if (!g_event_callback || !WebView::Application::has_extension_registry())
    return;
  auto &registry = WebView::Application::extension_registry();

  JsonArray actions;
  Vector<u64> load_serials;
  HashMap<u64, Gfx::ShareableBitmap> icons_in_use;
  bool has_loaded_extensions = false;
  for (auto const &extension : registry.extensions()) {
    if (!extension->is_loaded())
      continue;
    has_loaded_extensions = true;
    load_serials.append(extension->load_serial());
    for (bool sidebar : {false, true}) {
      if (sidebar ? !extension->has_sidebar() : !extension->has_browser_action())
        continue;
      bool exists = false;
      auto state = action_state_json(*extension, {}, sidebar, icons_in_use, exists);
      if (!exists)
        continue;

      JsonArray tabs;
      for (auto tab_id : sidebar || extension->opens_sidebar_on_click()
                             ? WebView::ExtensionTabs::tab_ids_of(*extension)
                             : extension->action_tabs()) {
        auto view = WebView::ViewImplementation::find_view_by_id(tab_id);
        if (!view.has_value() || !view->is_current_tab_of_window())
          continue;
        bool tab_exists = false;
        auto tab_state = action_state_json(*extension, tab_id, sidebar, icons_in_use, tab_exists);
        if (!tab_exists)
          continue;
        JsonObject tab;
        tab.set("viewId"sv, embedder_view_id_for(tab_id));
        tab.set("state"sv, move(tab_state));
        tabs.must_append(move(tab));
      }

      JsonObject action;
      action.set("extensionId"sv, extension->id());
      action.set("name"sv, extension->name());
      action.set("state"sv, move(state));
      action.set("tabs"sv, move(tabs));
      action.set("pinned"sv, (!sidebar || !extension->has_browser_action()) &&
                                 registry.is_pinned_to_toolbar(extension->id()));
      action.set("isPageAction"sv,
                 !sidebar && extension->action_namespace() == "pageAction"sv);
      action.set("hasOptionsPage"sv, extension->options_url().has_value());
      action.set("isSidebar"sv, sidebar && extension->has_browser_action());
      action.set("runsInPrivateWindows"sv,
                 extension->may_run_in(WebView::IsPrivate::Yes));
      actions.must_append(move(action));
    }
  }
  sidebar_icons().keep_only(load_serials);
  toolbar_icons().keep_only(load_serials);
  action_icons_in_use() = move(icons_in_use);

  JsonObject event;
  event.set("type"sv, "actions"sv);
  event.set("actions"sv, move(actions));
  event.set("hasLoadedExtensions"sv, has_loaded_extensions);
  emit(move(event));
}

// The popup of a toolbar button: a view of its own that Flutter shows over the
// tab it belongs to.
class Popup final : public WebView::ExtensionPopup {
public:
  AK_ALLOC_WITH_KMALLOC;

  Popup(int embedder_view_id, FlutterViewImpl &view, u64 owner_view_id,
        String extension_id)
      : ExtensionPopup(owner_view_id, move(extension_id)),
        m_embedder_view_id(embedder_view_id), m_view(view) {
    attach_to_view();
    m_view.set_accepts_input(false);
    JsonObject event;
    event.set("type"sv, "popup_open"sv);
    event.set("viewId"sv, m_embedder_view_id);
    event.set("ownerViewId"sv, embedder_view_id_for(owner_view_id));
    event.set("extensionId"sv, this->extension_id());
    event.set("width"sv, size().width());
    event.set("height"sv, size().height());
    emit(move(event));
  }

  virtual ~Popup() override {
    JsonObject event;
    event.set("type"sv, "popup_close"sv);
    event.set("viewId"sv, m_embedder_view_id);
    emit(move(event));
    destroy_web_view(m_embedder_view_id);
  }

  virtual WebView::ViewImplementation &view() override { return m_view; }

private:
  virtual void did_resize(Gfx::IntSize size) override {
    JsonObject event;
    event.set("type"sv, "popup_resize"sv);
    event.set("viewId"sv, m_embedder_view_id);
    event.set("width"sv, size.width());
    event.set("height"sv, size.height());
    emit(move(event));
  }

  virtual void did_become_ready_to_show() override {
    JsonObject event;
    event.set("type"sv, "popup_show"sv);
    event.set("viewId"sv, m_embedder_view_id);
    emit(move(event));
  }

  int m_embedder_view_id;
  FlutterViewImpl &m_view;
};

OwnPtr<WebView::ExtensionPopup>
create_popup(WebView::ViewImplementation &owner, String extension_id) {
  auto created = FlutterViewImpl::create(g_next_view_id++).release_value();
  auto &view = *created;
  auto id = view.m_view_id;
  g_web_views[id] = move(created);
  view.start_extension_popup_tab(owner);
  return make<Popup>(id, view, owner.view_id(), move(extension_id));
}

void install_prompt(WebView::ExtensionInstallPrompt const &prompt) {
  JsonObject event;
  event.set("type"sv, "install_prompt"sv);
  event.set("requestId"sv, prompt.request_id);
  event.set("isUpdate"sv, prompt.is_update);
  event.set("title"sv, prompt.title);
  event.set("versionLine"sv, prompt.version_line);
  event.set("intro"sv, prompt.intro);
  event.set("groups"sv, groups_json(prompt.groups));
  if (prompt.kept_intro.has_value())
    event.set("keptIntro"sv, *prompt.kept_intro);
  event.set("keptGroups"sv, groups_json(prompt.kept_groups));
  event.set("notice"sv, prompt.notice);
  event.set("isSigned"sv, prompt.is_signed);
  event.set("isReapproval"sv, prompt.is_reapproval);
  event.set("replacesFolderCopy"sv, prompt.replaces_folder_copy);
  emit(move(event));
}

void permission_prompt(WebView::ExtensionPermissionPrompt const &prompt) {
  JsonObject event;
  event.set("type"sv, "permission_prompt"sv);
  event.set("requestId"sv, prompt.request_id);
  event.set("title"sv, prompt.title);
  event.set("intro"sv, prompt.intro);
  event.set("groups"sv, groups_json(prompt.groups));
  emit(move(event));
}

void close_permission_prompt(u64 request_id) {
  JsonObject event;
  event.set("type"sv, "permission_prompt_close"sv);
  event.set("requestId"sv, request_id);
  emit(move(event));
}

void notice(String const &title, String const &text) {
  JsonObject event;
  event.set("type"sv, "notice"sv);
  event.set("title"sv, title);
  event.set("text"sv, text);
  emit(move(event));
}

void choose_extension_to_install() {
  JsonObject event;
  event.set("type"sv, "choose_to_install"sv);
  emit(move(event));
}

JsonArray installed_json() {
  JsonArray result;
  if (!WebView::Application::has_extension_registry())
    return result;
  for (auto const &extension :
       WebView::Application::extension_registry().installed()) {
    JsonObject object;
    object.set("id"sv, extension.id);
    object.set("name"sv, extension.name);
    object.set("version"sv, extension.version);
    object.set("enabled"sv, extension.enabled);
    object.set("isLoaded"sv, extension.is_loaded);
    if (extension.load_error.has_value())
      object.set("loadError"sv, *extension.load_error);
    object.set("canReview"sv, extension.can_review);
    object.set("installTime"sv, extension.install_time);
    object.set("isUpdatePending"sv, extension.is_update_pending);
    object.set("removed"sv, extension.removed);
    object.set("isRemovalPending"sv, extension.is_removal_pending);
    object.set("privateBrowsingAllowed"sv, extension.private_browsing_allowed);
    object.set("privateBrowsingRefused"sv, extension.private_browsing_refused);
    if (auto permissions =
            WebView::Application::extension_registry().installed_permissions(
                extension.id);
        !permissions.is_error())
      object.set("permissions"sv, groups_json(permissions.value()));
    result.must_append(move(object));
  }
  return result;
}

JsonArray menus_json(Vector<WebView::ExtensionMenu> const &menus) {
  JsonArray result;
  for (auto const &menu : menus) {
    JsonObject object;
    object.set("extensionId"sv, menu.extension_id);
    object.set("extensionName"sv, menu.extension_name);
    JsonArray items;
    for (auto const &item : menu.items) {
      JsonObject entry;
      entry.set("id"sv, item.id);
      if (item.parent_id.has_value())
        entry.set("parentId"sv, *item.parent_id);
      entry.set("type"sv, item.type);
      entry.set("title"sv, item.title);
      entry.set("enabled"sv, item.enabled);
      entry.set("checked"sv, item.checked);
      items.must_append(move(entry));
    }
    object.set("items"sv, move(items));
    result.must_append(move(object));
  }
  return result;
}

String state_name(WebView::WindowState state) {
  switch (state) {
  case WebView::WindowState::Minimized:
    return "minimized"_string;
  case WebView::WindowState::Maximized:
    return "maximized"_string;
  case WebView::WindowState::Fullscreen:
    return "fullscreen"_string;
  case WebView::WindowState::Normal:
    break;
  }
  return "normal"_string;
}

Optional<WebView::WindowState> state_from_name(StringView name) {
  if (name == "minimized"sv)
    return WebView::WindowState::Minimized;
  if (name == "maximized"sv)
    return WebView::WindowState::Maximized;
  if (name == "fullscreen"sv)
    return WebView::WindowState::Fullscreen;
  if (name == "normal"sv)
    return WebView::WindowState::Normal;
  return {};
}

// What an extension asks of the windows and tabs, which only the UI can do.
void window_request(WebView::WindowRequest const &request) {
  JsonObject event;
  event.set("type"sv, "window_request"sv);
  event.set("id"sv, request.id);
  switch (request.kind) {
  case WebView::WindowRequest::Kind::MoveTabs:
    event.set("kind"sv, "moveTabs"sv);
    break;
  case WebView::WindowRequest::Kind::ActivateTab:
    event.set("kind"sv, "activateTab"sv);
    break;
  case WebView::WindowRequest::Kind::SetTabPinned:
    event.set("kind"sv, "setTabPinned"sv);
    break;
  case WebView::WindowRequest::Kind::OpenWindow:
    event.set("kind"sv, "openWindow"sv);
    break;
  case WebView::WindowRequest::Kind::ChangeWindow:
    event.set("kind"sv, "changeWindow"sv);
    break;
  case WebView::WindowRequest::Kind::RemoveWindow:
    event.set("kind"sv, "removeWindow"sv);
    break;
  }
  JsonArray moves;
  for (auto const &move_ : request.moves) {
    JsonObject entry;
    entry.set("viewId"sv, embedder_view_id_for(move_.view_id));
    entry.set("windowKey"sv, move_.window_key);
    entry.set("index"sv, move_.index);
    moves.must_append(move(entry));
  }
  event.set("moves"sv, move(moves));
  if (request.view_id.has_value())
    event.set("viewId"sv, embedder_view_id_for(request.view_id));
  event.set("windowKey"sv, request.window_key);
  event.set("pinned"sv, request.pinned);
  JsonArray urls;
  for (auto const &url : request.urls)
    urls.must_append(url.serialize());
  event.set("urls"sv, move(urls));
  event.set("extensionName"sv, request.extension_name);
  if (request.focused.has_value())
    event.set("focused"sv, *request.focused);
  if (request.state.has_value())
    event.set("state"sv, state_name(*request.state));
  event.set("isPopup"sv, request.is_popup);
  if (request.left.has_value())
    event.set("left"sv, *request.left);
  if (request.top.has_value())
    event.set("top"sv, *request.top);
  if (request.width.has_value())
    event.set("width"sv, *request.width);
  if (request.height.has_value())
    event.set("height"sv, *request.height);
  event.set("drawAttention"sv, request.draw_attention);
  event.set("isPrivate"sv, request.is_private);
  emit(move(event));
}

} // namespace flutter_extensions

class FlutterApplication : public WebView::Application {
  WEB_VIEW_APPLICATION(FlutterApplication)
  AK_ALLOC_WITH_KMALLOC;

public:
  FlutterApplication(Optional<ByteString> ladybird_binary_path = {})
      : WebView::Application(std::move(ladybird_binary_path)) {}

  virtual ~FlutterApplication() override = default;

  virtual void create_platform_arguments(Core::ArgsParser &) override {}
  virtual void create_platform_options(
      [[maybe_unused]] WebView::BrowserOptions &browser_options,
      [[maybe_unused]] WebView::RequestServerOptions &request_server_options,
      WebView::WebContentOptions &web_content_options) override {
#if defined(__linux__)
    browser_options.disable_sandbox = WebView::DisableSandbox::Yes;
#endif
#ifdef __ANDROID__
    auto const config = snapshot_android_runtime_config();
    if (!config.certificates_path.is_empty())
      request_server_options.certificates.append(config.certificates_path);
#endif
#if defined(AK_OS_IOS)
    // Each helper is an app extension, and an extension gives one process: one
    // network helper for every site, and with no disk cache, as an extension
    // cannot write to the app's directories.
    request_server_options.maximum_site_request_servers = 0;
    request_server_options.http_disk_cache_mode =
        WebView::HTTPDiskCacheMode::Disabled;
#endif
    // WebContent renders into a shared image buffer; the embedder composites
    // it itself, so there is no GPU path to force CPU painting away from.
    web_content_options.force_cpu_painting = WebView::ForceCPUPainting::No;
  }

  virtual Core::EventLoop &create_platform_event_loop() override {
    return WebView::Application::create_platform_event_loop();
  }

  // The extension system is Ladybird's own; these are where it asks the app.
  virtual OwnPtr<WebView::ExtensionPopup>
  create_extension_popup(WebView::ViewImplementation &owner_view,
                         String extension_id) override {
    return flutter_extensions::create_popup(owner_view, move(extension_id));
  }
  virtual void extensions_did_change() override {
    flutter_extensions::send_actions();
  }
  virtual void show_extension_install_prompt(
      WebView::ExtensionInstallPrompt const &prompt) override {
    flutter_extensions::install_prompt(prompt);
  }
  virtual void show_extension_permission_prompt(
      WebView::ExtensionPermissionPrompt const &prompt) override {
    flutter_extensions::permission_prompt(prompt);
  }
  virtual void close_extension_permission_prompt(u64 request_id) override {
    flutter_extensions::close_permission_prompt(request_id);
  }
  virtual void show_extension_notice(String const &title,
                                     String const &text) override {
    flutter_extensions::notice(title, text);
  }
  virtual void choose_extension_to_install() override {
    flutter_extensions::choose_extension_to_install();
  }

#if defined(AK_OS_MACOS)
  // The Flutter side floats videos in a window of their own.
  virtual bool supports_picture_in_picture() const override { return true; }

  virtual OwnPtr<WebView::PictureInPictureWindow>
  create_picture_in_picture_window(WebView::WebContentPage &requesting_page,
                                   WebView::CanonicalTraversable &traversable,
                                   Gfx::IntSize video_size) override {
    return create_flutter_picture_in_picture_window(requesting_page, traversable, video_size);
  }

  virtual NonnullOwnPtr<WebView::NotificationBackend>
  create_notification_backend() override {
    return make<WebView::NotificationBackendMacOS>();
  }
#endif

#if defined(AK_OS_IOS)
  // Every tab shares the one renderer extension.
  virtual bool uses_one_web_content_process() const override { return true; }
#endif

  // FlutterBird is the browser: it owns its profile and its process, and a
  // second instance must start a second engine rather than hand its URLs to the
  // first one and exit, which would leave a window with no engine behind it.
  virtual bool should_coordinate_browser_process() const override {
    return false;
  }

  // macOS hands pages the bounce they expect at a scroller's edge, the way
  // Ladybird's Qt frontend does there (Application::platform_scrolls_elastically
  // in UI/Qt/Application.cpp).
  virtual bool platform_scrolls_elastically() const override {
#if defined(__APPLE__)
    return true;
#endif
    return false;
  }

  // A finger's fling on Android is the compositor's: the plugin sends the drag
  // as a touchpad's gesture and the compositor carries it on once it ends (see
  // _onTouchPanEnd in window.dart). Where the system reports momentum itself,
  // as macOS does, the compositor leaves it be.
  virtual bool platform_reports_scroll_momentum() const override {
#if defined(__ANDROID__)
    return false;
#else
    return true;
#endif
  }

  virtual Optional<WebView::ViewImplementation &>
  active_web_view() const override {
    if (g_active_view_id != -1) {
      auto it = g_web_views.find(g_active_view_id);
      if (it != g_web_views.end())
        return *it->second;
    }
    if (!g_web_views.empty()) {
      return *g_web_views.begin()->second;
    }
    return {};
  }

  virtual Optional<WebView::ViewImplementation &>
  open_blank_new_tab(Web::HTML::ActivateTab activate_tab,
                     WebView::ViewImplementation const * = nullptr,
                     MayBePrivate = MayBePrivate::Yes) const override {
    int const new_view_id = create_blank_web_view();
    auto it = g_web_views.find(new_view_id);
    if (it == g_web_views.end())
      return {};

    if (auto callback = new_web_view_callback_from_views())
      callback(new_view_id, activate_tab == Web::HTML::ActivateTab::Yes, 0, 0, 0,
               0, 0);

    return *it->second;
  }

  // Ladybird 2026-11 moved download-path prompting behind a promise so a
  // frontend can show an async dialog. FlutterBird's callback is synchronous,
  // so settle the promise before returning it.
  virtual NonnullRefPtr<Core::Promise<ByteString>>
  ask_user_for_download_path(ByteString const &file) const override {
#ifdef __ANDROID__
    // There is nothing to ask with: "Save As" goes where other downloads go.
    auto destination = default_path_for_downloaded_file(file);
    if (destination.is_error())
      return Core::Promise<ByteString>::rejected(destination.release_error());
    return Core::Promise<ByteString>::resolved(destination.value().string());
#else
    if (!g_ask_user_for_download_path_callback)
      return Core::Promise<ByteString>::rejected(Error::from_errno(ECANCELED));

    char *result = g_ask_user_for_download_path_callback(file.characters());
    if (!result)
      return Core::Promise<ByteString>::rejected(Error::from_errno(ECANCELED));

    ByteString path(result);
    free(result);
    return Core::Promise<ByteString>::resolved(move(path));
#endif
  }

  virtual void display_download_confirmation_dialog(
      StringView path, LexicalPath const &lexical_path) const override {
    if (g_display_download_confirmation_dialog_callback) {
      auto path_string = path.to_byte_string();
      g_display_download_confirmation_dialog_callback(
          path_string.characters(), lexical_path.string().characters());
    }
  }
  virtual void display_error_dialog(StringView message) const override {
    if (g_display_error_dialog_callback) {
      auto message_string = message.to_byte_string();
      g_display_error_dialog_callback(message_string.characters());
    }
  }

  virtual Utf16String
  clipboard_text(ClipboardType type = ClipboardType::Text) const override {
    if (g_get_clipboard_text_callback) {
      if (char *result = g_get_clipboard_text_callback()) {
        auto text = Utf16String::from_utf8(StringView(result, strlen(result)));
        free(result);
        return text;
      }
      return {};
    }
    return WebView::Application::clipboard_text(type);
  }

  virtual void set_clipboard_text(
      String text, ClipboardType type = ClipboardType::Text) override {
    if (g_set_clipboard_text_callback &&
        type == ClipboardType::Text) {
      g_set_clipboard_text_callback(text.to_byte_string().characters());
      return;
    }
    WebView::Application::set_clipboard_text(move(text), type);
  }

  // Every copy the engine performs -- a selection copy, a context menu action,
  // navigator.clipboard.write -- ends up in Application::insert_clipboard_entry,
  // which funnels into insert_clipboard_item(); reads (paste) go through
  // clipboard_item(). Those item-level hooks are what carry text to and from
  // the real OS clipboard, so the embedder's callbacks have to be wired there
  // and not only in the text-level overrides above (which only serve the
  // selection clipboard).
  virtual Web::Clipboard::SystemClipboardItem clipboard_item() const override {
    if (g_get_clipboard_text_callback) {
      if (char *result = g_get_clipboard_text_callback()) {
        auto text = ByteString(result);
        free(result);
        return Web::Clipboard::SystemClipboardItem{{
            {
                .name = MUST(String::from_utf8("text/plain"sv)),
                .data = move(text),
            },
        }};
      }
    }
    return WebView::Application::clipboard_item();
  }

  // Asked of the app each time, which reads the system clipboard in its own
  // time. What GetClipboardTextCallback holds is only as new as the last paste
  // the app saw coming, and a page's read comes unannounced.
  virtual void read_clipboard_item(
      Function<void(Web::Clipboard::SystemClipboardItem)> on_read)
      const override {
    if (!g_read_clipboard_callback) {
      WebView::Application::read_clipboard_item(move(on_read));
      return;
    }
    auto id = g_next_clipboard_read_id++;
    g_clipboard_reads.emplace(id, move(on_read));
    g_read_clipboard_callback(id);
  }

  void finish_system_clipboard_read(uint64_t id, char const *text) {
    auto read = g_clipboard_reads.find(id);
    if (read == g_clipboard_reads.end())
      return;
    auto on_read = move(read->second);
    g_clipboard_reads.erase(read);
    if (text && *text)
      on_read(plain_text_item(ByteString(text)));
    else
      on_read(WebView::Application::clipboard_item());
  }

  virtual void
  insert_clipboard_item(Web::Clipboard::SystemClipboardItem item) override {
    for (auto const &representation :
         item.system_clipboard_representations) {
      if (representation.name != "text/plain"sv)
        continue;

      if (auto const *data = representation.data.get_pointer<ByteString>()) {
        if (g_set_clipboard_text_callback)
          g_set_clipboard_text_callback(data->characters());
        return;
      }
    }
    WebView::Application::insert_clipboard_item(move(item));
  }
};

static AK::OwnPtr<FlutterApplication> s_app;

// The embedder's callbacks mostly point into Dart. On macOS, Flutter shuts its
// engine down when the app is about to terminate, which frees them before
// exit() gets to tearing this library down. None may be called from here on.
static void forget_embedder_callbacks() {
  g_ask_user_for_download_path_callback = nullptr;
  g_display_download_confirmation_dialog_callback = nullptr;
  g_display_error_dialog_callback = nullptr;
  g_get_clipboard_text_callback = nullptr;
  g_set_clipboard_text_callback = nullptr;
  g_read_clipboard_callback = nullptr;
  g_download_update_callback = nullptr;
  g_download_removed_callback = nullptr;
  g_permission_request_callback = nullptr;
  g_permission_cancel_callback = nullptr;
  g_geolocation_wanted_callback = nullptr;
  g_picture_in_picture_callback = nullptr;
  g_picture_in_picture_availability_callback = nullptr;
  g_find_in_page_callback = nullptr;
  g_page_prompt_callback = nullptr;
  g_page_prompts.clear();
  g_autocomplete_callback = nullptr;
  g_devtools_inspect_callback = nullptr;

  flutter_extensions::g_event_callback = nullptr;
  WebView::ExtensionTabs::set_ui_window_request_handler({});

  for (auto const &[view_id, view] : g_web_views)
    view->forget_embedder_callbacks();
}

// Runs at exit(). Left to the static destructors, the application would call
// back into the embedder while ending its processes, and the views, which are
// destroyed after it, would then reach for an application that is gone.
static void shut_down_engine() {
  if (!s_app)
    return;
  g_engine_ready = false;

  // First, because everything below can raise events.
  forget_embedder_callbacks();

  // The DevTools server takes its leave of the views as it goes, so it goes
  // while they are all still there.
  devtools_stop();

  // What uses the application goes while it is still there. A
  // picture-in-picture window refers to its view, so it goes before the views.
  g_download_observer = nullptr;
  g_pending_prompts.clear();
  WebView::PictureInPictureManager::the().destroy_all_windows();
  while (!g_web_views.empty())
    destroy_web_view(g_web_views.begin()->first);
  g_autocompletes.clear();
  g_autocomplete_host = nullptr;
  g_autocomplete_service = nullptr;
  g_history_store = nullptr;
  g_favicon_store = nullptr;

  s_app = nullptr;
}

struct LatestFrameHandle {
  AK::RefPtr<Gfx::Bitmap const> bitmap;
  int width{0};
  int height{0};
  int pitch{0};
  uint64_t generation{0};
};

void init_ladybird() {
  static bool initialized = false;
  if (initialized)
    return;

  initialized = true;

  AK::set_rich_debug_enabled(true);

  Optional<ByteString> lib_path;

#ifdef __APPLE__
  // Do nothing on macos, it should default properly
#if defined(AK_OS_IOS)
  ladybird_ios_use_bundled_resources();
#endif
#elif defined(__ANDROID__)
  auto const android_config = snapshot_android_runtime_config();
  if (!android_config.is_valid()) {
    std::fprintf(
        stderr,
        "[Ladybird][Android] Runtime not configured before init_ladybird()\n");
    return;
  }

  apply_android_runtime_config(android_config);
  if (!android_config.native_library_dir.is_empty())
    lib_path = android_config.native_library_dir;
#else
  auto current_executable_path = Core::System::current_executable_path();
  if (!current_executable_path.is_error()) {
    auto path = current_executable_path.value();
    auto app_dir = LexicalPath::dirname(path);
#ifdef _WIN32
    // On Windows everything is next to the program: the helpers, as
    // ladybird-render.exe and the like, and the libraries they load.
    lib_path = app_dir;
#else
    lib_path = LexicalPath::join(app_dir, "lib"sv).string();
#endif

    // Use share/Lagom in the bundle as resource root
    auto resource_root =
        LexicalPath::join(app_dir, "share"sv, "Lagom"sv).string();
    WebView::s_ladybird_resource_root = resource_root;
#ifdef _WIN32
    // The helpers sit beside the program, so they cannot find share/Lagom
    // from their own location the way they do in an install prefix. They
    // inherit this.
    MUST(Core::Environment::set("LADYBIRD_RESOURCE_ROOT"sv, resource_root,
                                Core::Environment::Overwrite::Yes));
#endif
    Core::ResourceImplementation::install(
        make<Core::ResourceImplementationFile>(
            MUST(String::from_byte_string(resource_root))));
  } else {
    fprintf(stderr, "[Ladybird] Failed to get executable path: %d\n",
            current_executable_path.error().code());
  }
#endif

  static char program_name[] = "ladybird";
  static char *argv[] = {program_name, nullptr};
  static AK::StringView string_views[] = {AK::StringView("ladybird", 8)};
  Main::Arguments arguments = {1, argv, {string_views, 1}};

#ifdef __ANDROID__
  install_android_geolocation_provider();
#endif

  auto app = FlutterApplication::create(arguments, lib_path);
  if (app.is_error()) {
    std::fprintf(stderr,
                 "Failed to construct Ladybird Engine Application: %d\n",
                 app.error().code());
    return;
  }
  s_app = app.release_value();
  create_engine_stores();
  create_engine_autocomplete();
  register_history_page();
  g_download_observer = make<FlutterFileDownloaderObserver>();
  g_engine_ready = true;

  // Registered this late so that it runs before the destructors of this file's
  // statics, all of which were registered when the library was loaded.
  std::atexit(shut_down_engine);
}

// ---------------------------------------------------------------------------
// Event-loop tick — inspired by GTK's EventLoopImplementationGtk::pump():
//
//   result  = ThreadEventQueue::current().process();   // pre-drain
//   g_main_context_iteration(ctx, FALSE);              // platform poll
//   result += ThreadEventQueue::current().process();   // post-drain
//
// The pre-drain step flushes any events already posted to the queue (e.g.
// IPC messages received between the previous tick and this one).  The pump
// call exercises EventLoopImplementationUnix::wait_for_events() which does
// a non-blocking poll(2) over all registered notifiers (WebContent /
// RequestServer IPC sockets, timers, etc.).  The post-drain picks up
// anything that was enqueued during that poll.
// ---------------------------------------------------------------------------
static void pump_engine() {
  // Pre-drain: flush events queued since last tick.
  Core::ThreadEventQueue::current().process();

  // Non-blocking IO poll + timer dispatch.
  if (Core::EventLoop::is_running())
    Core::EventLoop::current().pump(Core::EventLoop::WaitMode::PollForEvents);

  // Post-drain: flush whatever the poll triggered.
  Core::ThreadEventQueue::current().process();
}

#ifdef __ANDROID__
// The plugin ticks once for each refresh of the screen. A finished frame left
// until the next of those holds up the frame after it, which keeps a page from
// being drawn any faster than every other refresh. So Android's main looper,
// whose thread the engine runs on, also watches what the engine reads from, and
// what arrives is handled as it arrives. Timers still wait for the tick.

static int s_engine_events_fd = -1;
static bool s_pumping_arrived_events = false;
// Told when what arrived has been handled, so that a frame it brought can be
// drawn at once instead of at the next tick.
static void (*s_arrived_events_handled)() = nullptr;

static void pump_arrived_events() {
  if (s_pumping_arrived_events)
    return;
  s_pumping_arrived_events = true;
  // Handling one message can post another, which no descriptor announces.
  for (int round = 0; round < 4; ++round) {
    pump_engine();
    if (!Core::ThreadEventQueue::current().has_pending_events())
      break;
  }
  s_pumping_arrived_events = false;
  if (s_arrived_events_handled)
    s_arrived_events_handled();
}

static int on_engine_events(int fd, int, void *) {
  Core::EventLoopManagerUnix::consume_readiness(fd);
  // What arrives is handled at once, a frame among it. A frame the plugin is
  // drawing from is kept from being painted over by holding back the release of
  // its buffer instead, and not by holding back whatever else arrives.
  pump_arrived_events();
  // Go on watching.
  return 1;
}

static void watch_engine_events() {
  if (s_engine_events_fd >= 0 || !g_engine_ready)
    return;
  auto *looper = ALooper_forThread();
  if (!looper)
    return;
  auto fd = Core::EventLoopManagerUnix::readiness_fd_of_current_thread();
  if (fd < 0)
    return;
  if (ALooper_addFd(looper, fd, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT,
                    on_engine_events, nullptr) == 1)
    s_engine_events_fd = fd;
}
#endif

// Not in engine.h, so as not to change the Dart bindings made from it. The
// plugin's native library sets it.
extern "C" LADYBIRD_API void android_set_arrived_events_handled_callback(
    void (*callback)()) {
#ifdef __ANDROID__
  s_arrived_events_handled = callback;
#else
  (void)callback;
#endif
}

extern "C" void tick_ladybird() {
#ifdef __ANDROID__
  watch_engine_events();
#endif
  // This goes ahead even while a frame is being drawn from, so that nothing can
  // keep the engine waiting for longer than a refresh.
  pump_engine();
}

void set_android_display_refresh_rate(double refresh_rate) {
#ifdef __ANDROID__
  s_android_refresh_rate = refresh_rate;
#else
  (void)refresh_rate;
#endif
}

void set_android_frame_in_use(bool in_use) {
#ifdef __ANDROID__
  s_frames_in_use = max(0, s_frames_in_use + (in_use ? 1 : -1));
  if (s_frames_in_use == 0) {
    for (auto &view : g_web_views)
      view.second->release_deferred_backing_stores();
  }
#else
  (void)in_use;
#endif
}

int create_web_view() {
  if (!g_engine_ready) {
    std::fprintf(stderr,
                 "create_web_view: Ladybird engine is not initialized\n");
    return -1;
  }

  int id = g_next_view_id++;
  auto view = FlutterViewImpl::create(id).release_value();
  view->start_tab();
  g_web_views[id] = std::move(view);
  if (g_active_view_id == -1)
    g_active_view_id = id;
  return id;
}

// Ladybird's own "open history entry in new tab" (UI/Qt/BrowserWindow.cpp): a
// duplicate of the tab, restored at the target entry, so that back and forward
// work in the new tab as they would have in this one.
int create_web_view_at_history_delta(int view_id, int delta) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !it->second->has_traversable())
    return -1;
  auto &source = *it->second;

  auto history = source.session_history_snapshot();
  auto index = static_cast<i64>(
                   source.traversable()
                       .effective_current_session_history_step_index()) +
               delta;
  if (index < 0 || index >= static_cast<i64>(history.used_steps.size()))
    return -1;
  history.current_used_step_index = static_cast<size_t>(index);

  int id = create_web_view();
  if (id < 0)
    return -1;
  auto &view = *g_web_views.at(id);
  view.traversable().clone_session_storage_from(source.traversable());
  if (auto result = view.restore_session_history_from_snapshot(move(history));
      result.is_error()) {
    warnln("create_web_view_at_history_delta: {}", result.error());
    destroy_web_view(id);
    return -1;
  }
  return id;
}

void destroy_web_view(int view_id) {
  if (g_active_view_id == view_id)
    g_active_view_id = -1;
  // Nobody is left to answer the view's prompts.
  Vector<u64> orphaned;
  for (auto const &entry : g_pending_prompts) {
    if (entry.value.view_id == view_id)
      orphaned.append(entry.key);
  }
  for (auto prompt_id : orphaned)
    g_pending_prompts.remove(prompt_id);

  g_autocompletes.erase(view_id);
  g_web_views.erase(view_id);
}

void set_geolocation_callback(GeolocationWantedCallback wanted) {
  g_geolocation_wanted_callback = wanted;
}

void deliver_geolocation_position(double latitude, double longitude,
                                  double accuracy, double altitude,
                                  double altitude_accuracy, double heading,
                                  double speed) {
#ifdef __ANDROID__
  if (!g_geolocation_provider)
    return;
  auto known = [](double value) -> Optional<double> {
    if (value != value) // Not a number: the system did not say.
      return {};
    return value;
  };
  g_geolocation_provider->did_get_position(
      {latitude, longitude, accuracy, known(altitude), known(altitude_accuracy),
       known(heading), known(speed)});
#else
  (void)latitude;
  (void)longitude;
  (void)accuracy;
  (void)altitude;
  (void)altitude_accuracy;
  (void)heading;
  (void)speed;
#endif
}

void deliver_geolocation_error(bool denied, const char *message) {
#ifdef __ANDROID__
  if (!g_geolocation_provider || !message)
    return;
  g_geolocation_provider->did_fail(
      {denied ? Core::GeolocationError::Type::PermissionDenied
              : Core::GeolocationError::Type::PositionUnavailable,
       String::from_utf8_with_replacement_character(
           StringView{message, strlen(message)})});
#else
  (void)denied;
  (void)message;
#endif
}

void set_permission_callbacks(PermissionPromptRequestCallback request,
                              PermissionPromptCancelCallback cancel) {
  g_permission_request_callback = request;
  g_permission_cancel_callback = cancel;
}

void permission_prompt_shown(uint64_t prompt_id) {
  auto prompt = g_pending_prompts.find(prompt_id);
  if (prompt == g_pending_prompts.end())
    return;
  auto view = g_web_views.find(prompt->value.view_id);
  if (view != g_web_views.end())
    view->second->did_show_permission_prompt(prompt->value.request);
}

void respond_permission_prompt(uint64_t prompt_id, int outcome) {
  if (outcome < 0 || outcome > static_cast<int>(Web::Permissions::PromptOutcome::Cancelled))
    return;
  auto prompt = g_pending_prompts.take(prompt_id);
  if (!prompt.has_value())
    return;
  prompt->on_outcome(static_cast<Web::Permissions::PromptOutcome>(outcome));
}

char *get_site_permissions(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view == g_web_views.end())
    return nullptr;

  auto origin = view->second->permission_origin();
  JsonArray rows;
  for (auto const &row : view->second->site_permission_rows()) {
    auto decision = "ask"sv;
    if (row.decision == WebView::PermissionDecision::Allow)
      decision = "allow"sv;
    else if (row.decision == WebView::PermissionDecision::AllowOnce)
      decision = "allow-once"sv;
    else if (row.decision == WebView::PermissionDecision::Block)
      decision = "block"sv;

    JsonObject entry;
    entry.set("name"sv, MUST(String::from_utf8(Web::Permissions::to_string(row.name))));
    entry.set("decision"sv, MUST(String::from_utf8(decision)));
    entry.set("requested"sv, row.requested_by_page);
    rows.must_append(move(entry));
  }

  JsonObject site;
  site.set("origin"sv, origin.serialize());
  site.set("opaque"sv, origin.is_opaque());
  site.set("rows"sv, move(rows));
  auto json = site.serialized().to_byte_string();
  return strdup(json.characters());
}

// The site a permission change is about, which the caller names itself so that
// a panel left open still changes the site it shows.
static Optional<URL::Origin> origin_of_site(char const *origin) {
  if (!origin)
    return {};
  auto url = URL::Parser::basic_parse(StringView{origin, strlen(origin)});
  if (!url.has_value())
    return {};
  auto parsed = url->origin();
  if (parsed.is_opaque())
    return {};
  return parsed;
}

void set_site_permission(int view_id, const char *origin, const char *name,
                         const char *decision) {
  auto view = g_web_views.find(view_id);
  auto site = origin_of_site(origin);
  if (view == g_web_views.end() || !site.has_value() || !name || !decision)
    return;
  auto permission = Web::Permissions::permission_name_from_string(StringView{name, strlen(name)});
  if (!permission.has_value())
    return;

  Optional<WebView::PermissionDecision> chosen;
  if (StringView{decision, strlen(decision)} == "allow"sv)
    chosen = WebView::PermissionDecision::Allow;
  else if (StringView{decision, strlen(decision)} == "block"sv)
    chosen = WebView::PermissionDecision::Block;
  view->second->set_site_permission(*site, *permission, chosen);
}

void reset_site_permissions(int view_id, const char *origin) {
  auto view = g_web_views.find(view_id);
  auto site = origin_of_site(origin);
  if (view != g_web_views.end() && site.has_value())
    view->second->reset_site_permissions(*site);
}

void set_picture_in_picture_callback(PictureInPictureEventCallback callback) {
  g_picture_in_picture_callback = callback;
}

void set_picture_in_picture_availability_callback(
    PictureInPictureAvailabilityCallback callback) {
  g_picture_in_picture_availability_callback = callback;
}

void request_picture_in_picture_availability(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view != g_web_views.end())
    view->second->ask_for_picture_in_picture_availability();
}

void toggle_picture_in_picture(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view != g_web_views.end())
    view->second->toggle_page_picture_in_picture();
}

void set_picture_in_picture_screen_size(int width, int height) {
  if (width > 0 && height > 0)
    g_picture_in_picture_screen_size = {width, height};
}

void picture_in_picture_resized(int view_id, int width, int height) {
  auto window = g_picture_in_picture_windows.find(view_id);
  if (window != g_picture_in_picture_windows.end() && width > 0 && height > 0)
    window->second->resized_by_user({width, height});
}

void close_picture_in_picture(int view_id) {
  auto window = g_picture_in_picture_windows.find(view_id);
  if (window != g_picture_in_picture_windows.end() && window->second->on_close)
    window->second->on_close(WebView::PictureInPictureWindow::VideoKeepsPlaying::No);
}

void *get_latest_pixel_buffer(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end()) {
    std::printf("get_latest_pixel_buffer: view %d not found\n", view_id);
    return nullptr;
  }
  return it->second->m_backend->pixel_data();
}

bool copy_latest_pixel_buffer(int view_id, uint8_t *out_buffer,
                              int out_capacity, int *out_width,
                              int *out_height) {
  if (!out_buffer || !out_width || !out_height || out_capacity <= 0)
    return false;

  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;

  int width = 0;
  int height = 0;
  bool copied = it->second->m_backend->copy_pixels_into(
      out_buffer, static_cast<size_t>(out_capacity), width, height);
  if (!copied)
    return false;

  *out_width = width;
  *out_height = height;
  return true;
}

uint64_t get_frame_generation(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return 0;
  return it->second->m_backend->frame_generation();
}

bool acquire_latest_frame(int view_id, const uint8_t **out_pixels,
                          int *out_width, int *out_height, int *out_pitch,
                          uint64_t *out_generation, void **out_frame_handle) {
  if (!out_pixels || !out_width || !out_height || !out_pitch ||
      !out_generation || !out_frame_handle)
    return false;

  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;

  FrameSnapshot snapshot;
  if (!it->second->m_backend->snapshot_frame(snapshot) || !snapshot.bitmap)
    return false;

  auto *frame = new (std::nothrow) LatestFrameHandle;
  if (!frame)
    return false;

  frame->bitmap = snapshot.bitmap;
  frame->width = snapshot.width;
  frame->height = snapshot.height;
  frame->pitch = snapshot.pitch;
  frame->generation = snapshot.generation;

  auto const *pixels = frame->bitmap->scanline_u8(0);
  if (!pixels) {
    delete frame;
    return false;
  }

  *out_pixels = pixels;
  *out_width = frame->width;
  *out_height = frame->height;
  *out_pitch = frame->pitch;
  *out_generation = frame->generation;
  *out_frame_handle = frame;
  return true;
}

bool acquire_latest_windows_d3d_frame(int view_id, uint64_t known_buffer_id,
                                       LadybirdWindowsD3DFrame *out_frame) {
#ifdef _WIN32
  if (!out_frame)
    return false;
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;

  WindowsD3DFrameSnapshot snapshot;
  if (!static_cast<WindowsViewBackend *>(it->second->m_backend.get())
           ->snapshot_d3d_frame(known_buffer_id, snapshot))
    return false;

  out_frame->handle = snapshot.handle;
  out_frame->width = snapshot.width;
  out_frame->height = snapshot.height;
  out_frame->buffer_id = snapshot.buffer_id;
  out_frame->generation = snapshot.generation;
  return true;
#else
  (void)view_id;
  (void)known_buffer_id;
  (void)out_frame;
  return false;
#endif
}

void *get_android_hardware_buffer(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return nullptr;
  auto &view = *it->second;

  return view.front_ahb();
}

void release_latest_frame(void *frame_handle) {
  if (!frame_handle)
    return;
  auto *frame = static_cast<LatestFrameHandle *>(frame_handle);
  delete frame;
}

bool acquire_latest_linux_dmabuf_frame(int view_id,
                                       LadybirdLinuxDmaBufFrame *out_frame) {
  if (!out_frame)
    return false;

  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;

  LinuxDmaBufFrameSnapshot snapshot;
  if (!it->second->m_backend->snapshot_linux_dmabuf_frame(snapshot))
    return false;

  out_frame->fd = snapshot.fd;
  out_frame->width = snapshot.width;
  out_frame->height = snapshot.height;
  out_frame->pitch = snapshot.pitch;
  out_frame->drm_format = snapshot.drm_format;
  out_frame->modifier = snapshot.modifier;
  out_frame->premultiplied = snapshot.premultiplied;
  out_frame->generation = snapshot.generation;
  return true;
}

// Not in engine.h: only the macOS plugin's latency probe reads it.
extern "C" LADYBIRD_API uint64_t probe_last_wheel_input_ns(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return 0;
  return it->second->m_probe_wheel_input_ns.load(std::memory_order_relaxed);
}

void set_frame_callback(int view_id, FrameCallback callback, void *context) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_backend->callback_mutex);
    it->second->m_backend->frame_callback = callback;
    it->second->m_backend->frame_callback_context = context;
  }
}

void set_resize_callback(int view_id, ResizeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_backend->callback_mutex);
    it->second->m_backend->resize_callback = callback;
  }
}

void resize_window(int view_id, int width, int height) {
  if (width <= 0 || height <= 0)
    return;
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->resize(width, height);
}

void navigate_to(int view_id, const char *url) {
  if (!url)
    return;
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    auto parsed = URL::Parser::basic_parse(AK::StringView(url, strlen(url)));
    if (parsed.has_value())
      it->second->load_from_browser_ui(parsed.value());
  }
}

void set_zoom(int view_id, double zoom) {
  if (zoom <= 0.0)
    return;
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->m_zoom = zoom;
    it->second->update_zoom_scale();
  }
}

void set_desktop_site(int view_id, bool desktop_site) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->set_desktop_site(desktop_site);
}

void set_preferred_color_scheme(int view_id, int color_scheme) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  it->second->set_preferred_color_scheme(
      static_cast<Web::CSS::PreferredColorScheme>(color_scheme));
}

void set_display_metadata(int view_id, bool has_display_id, uint64_t display_id,
                          double refresh_rate,
                          double maximum_frames_per_second) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  Optional<u64> optional_display_id;
  if (has_display_id)
    optional_display_id = display_id;

  it->second->set_display_metadata(optional_display_id, refresh_rate,
                                   maximum_frames_per_second);
}

void set_view_visible(int view_id, bool visible) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->set_shown(visible);
}

void set_screen_size(int view_id, int width, int height) {
  if (width <= 0 || height <= 0)
    return;
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->set_screen_size({width, height});
}

int get_iosurface_width(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return 0;
  return it->second->m_backend->width();
}

int get_iosurface_height(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return 0;
  return it->second->m_backend->height();
}

void set_url_change_callback(int view_id, UrlChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    ByteString current_url;
    bool has_valid_initial_url = false;
    {
      std::lock_guard lock(it->second->m_info_mutex);
      it->second->m_url_change_callback = callback;
      auto const &url = it->second->displayed_url();
      has_valid_initial_url = !url.scheme().is_empty();
      if (has_valid_initial_url)
        current_url = url.to_string().to_byte_string();
    }

    if (callback && has_valid_initial_url)
      callback(strdup(current_url.characters()));
  }
}

void set_title_change_callback(int view_id, TitleChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    ByteString current_title;
    {
      std::lock_guard lock(it->second->m_info_mutex);
      it->second->m_title_change_callback = callback;
      current_title = it->second->title().to_utf8().to_byte_string();
    }

    if (callback)
      callback(strdup(current_title.characters()));
  }
}

void set_navigation_history_change_callback(
    int view_id, NavigationHistoryChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  ByteString current_json;
  {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_navigation_history_change_callback = callback;
    if (callback && it->second->has_traversable()) {
      current_json = WebView::history_json_entries(
                         it->second->traversable().session_history())
                         .serialized()
                         .to_byte_string();
    }
  }

  if (callback && !current_json.is_empty())
    callback(view_id, strdup(current_json.characters()));
}

void set_favicon_change_callback(int view_id, FaviconChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_favicon_change_callback = callback;
  }
}

void set_cross_site_navigation_callback(int view_id,
                                        CrossSiteNavigationCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_cross_site_navigation_callback = callback;
  }
}

void reload_tab(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->reload();
  }
}

void go_back(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->traverse_the_history_by_delta(-1);
  }
}

void go_forward(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->traverse_the_history_by_delta(1);
  }
}

void request_exit_fullscreen(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->exit_fullscreen();
}

// Confirms to the engine that Flutter has *settled* into (or out of)
// fullscreen, so the DOM Fullscreen API's pending enter/exit operation can
// proceed. Called by the embedder itself, after its own platform transition
// (OS window fullscreen, immersive mode, etc) has actually completed — not
// eagerly from the on_fullscreen_window/on_exit_fullscreen_window
// notifications, to avoid racing Flutter's own in-flight viewport updates.
void confirm_fullscreen_state(int view_id, bool is_fullscreen) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  it->second->set_is_fullscreen(is_fullscreen ? Web::ViewportIsFullscreen::Yes
                                              : Web::ViewportIsFullscreen::No);
}

bool can_go_back(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;
  return it->second->can_navigate_back();
}

bool can_go_forward(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;
  return it->second->can_navigate_forward();
}

char *get_view_url(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return nullptr;

  auto const &url = it->second->displayed_url();
  if (url.scheme().is_empty())
    return nullptr;

  auto bytes = url.to_string().to_byte_string();
  return strdup(bytes.characters());
}

// The profile's config directory, which is where the embedder keeps its own
// per-profile files next to the engine's (bookmarks, for bird_core).
char *get_profile_config_directory() {
  if (!s_app)
    return nullptr;

  auto const &config = WebView::Application::profile().paths().config;
  if (config.is_empty())
    return nullptr;

  return strdup(config.characters());
}

// The favicon hash the engine's store knows the viewed page's favicon by, for
// an embedder that keeps bookmarks of its own.
char *get_view_favicon_hash(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return nullptr;

  auto hash = it->second->favicon_hash();
  if (!hash.has_value())
    return nullptr;

  auto bytes = hash->to_byte_string();
  return strdup(bytes.characters());
}

// The PNG of a favicon the engine has stored, base64-encoded, so an embedder's
// bookmark store can show it without keeping favicon bytes of its own.
char *get_favicon_png_base64(const char *favicon_hash) {
  if (!s_app || !g_favicon_store || !favicon_hash)
    return nullptr;

  auto hash = StringView(favicon_hash, strlen(favicon_hash));
  if (hash.is_empty())
    return nullptr;

  auto favicon_png = g_favicon_store->favicon_png(hash);
  if (!favicon_png.has_value())
    return nullptr;

  auto encoded = encode_base64(favicon_png->bytes());
  if (encoded.is_error())
    return nullptr;

  auto bytes = encoded.release_value().to_byte_string();
  return strdup(bytes.characters());
}

void set_find_in_page_callback(FindInPageCallback callback) {
  g_find_in_page_callback = callback;
}

void find_in_page(int view_id, const char *query) {
  auto view = g_web_views.find(view_id);
  if (view == g_web_views.end() || !query)
    return;
  auto text = String::from_utf8(StringView{query, strlen(query)});
  if (!text.is_error())
    view->second->find_text(Utf16String::from_utf8(text.value()));
}

void find_in_page_next(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view != g_web_views.end())
    view->second->find_adjacent_match(true);
}

void find_in_page_previous(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view != g_web_views.end())
    view->second->find_adjacent_match(false);
}

void find_in_page_end(int view_id) {
  auto view = g_web_views.find(view_id);
  if (view != g_web_views.end())
    view->second->end_find();
}

void remove_history_entry(const char *url) {
  if (!url || !g_history_store)
    return;
  auto parsed = URL::Parser::basic_parse(StringView{url, strlen(url)});
  if (parsed.has_value())
    g_history_store->remove_entry_for_url(*parsed);
}

char *history_autocomplete_json(int view_id, const char *query, int limit) {
  if (!s_app)
    return nullptr;

  if (g_web_views.find(view_id) == g_web_views.end())
    return nullptr;

  if (!g_history_store)
    return nullptr;

  StringView query_string;
  if (query && strlen(query) > 0)
    query_string = StringView(query, strlen(query));

  size_t safe_limit = limit > 0 ? static_cast<size_t>(limit) : 8;

  // A private view's own history store is disabled, but autocomplete still
  // draws suggestions from ordinary (non-private) history regardless of the
  // view's privacy — hence the engine's ordinary history store.
  auto entries = g_history_store->autocomplete_entries(query_string, safe_limit);

  JsonArray suggestions;
  suggestions.ensure_capacity(entries.size());

  for (auto const &entry : entries) {
    JsonObject item;
    item.set("url"sv, entry.url);
    if (entry.title.has_value())
      item.set("title"sv, *entry.title);
    if (entry.favicon_png.has_value()) {
      if (auto encoded = encode_base64(entry.favicon_png->bytes());
          !encoded.is_error())
        item.set("favicon"sv, encoded.release_value());
    }
    suggestions.must_append(move(item));
  }

  auto json = JsonValue(move(suggestions)).serialized();
  auto bytes = json.to_byte_string();
  return strdup(bytes.characters());
}

char *history_entries_json(int limit) {
  if (!s_app || !g_history_store || limit <= 0)
    return nullptr;

  auto entries = g_history_store->list_entries({}, 0, static_cast<size_t>(limit));

  JsonArray pages;
  pages.ensure_capacity(entries.size());

  for (auto const &entry : entries) {
    JsonObject item;
    item.set("url"sv, entry.url);
    if (entry.title.has_value())
      item.set("title"sv, *entry.title);
    if (entry.favicon_png.has_value()) {
      if (auto encoded = encode_base64(entry.favicon_png->bytes());
          !encoded.is_error())
        item.set("favicon"sv, encoded.release_value());
    }
    item.set("visitCount"sv, entry.visit_count);
    item.set("lastVisited"sv, entry.last_visited_time.milliseconds_since_epoch());
    pages.must_append(move(item));
  }

  auto json = JsonValue(move(pages)).serialized();
  auto bytes = json.to_byte_string();
  return strdup(bytes.characters());
}

// Settings exposes no accessor for its custom engines, and they can be added
// either through this ABI or through the engine's own about:settings page, so
// read them back out of the serialized settings -- the same JSON the engine
// persists them in.
static void append_custom_search_engines(JsonArray &engines) {
  auto settings = WebView::Application::settings().serialize_json();
  auto search_engine = settings.as_object().get_object("searchEngine"sv);
  if (!search_engine.has_value())
    return;

  auto custom_engines = search_engine->get_array("custom"sv);
  if (!custom_engines.has_value())
    return;

  custom_engines->for_each([&](JsonValue const &engine) {
    if (!engine.is_object())
      return;
    auto name = engine.as_object().get_string("name"sv);
    auto url = engine.as_object().get_string("url"sv);
    if (!name.has_value() || !url.has_value())
      return;

    JsonObject item;
    item.set("name"sv, *name);
    item.set("queryUrl"sv, *url);
    engines.must_append(move(item));
  });
}

char *get_search_engines_json() {
  JsonArray engines;
  for (auto const &engine : WebView::builtin_search_engines()) {
    JsonObject item;
    item.set("name"sv, engine.name);
    item.set("queryUrl"sv, engine.query_url);
    engines.must_append(move(item));
  }

  if (s_app)
    append_custom_search_engines(engines);

  auto json = JsonValue(move(engines)).serialized();
  auto bytes = json.to_byte_string();
  return strdup(bytes.characters());
}

char *get_search_engine_name() {
  if (!s_app)
    return nullptr;

  auto const &search_engine_settings =
      WebView::Application::settings().search_engine_settings();
  if (!search_engine_settings.engine.has_value())
    return nullptr;

  auto bytes = search_engine_settings.engine->name.to_byte_string();
  return strdup(bytes.characters());
}

bool add_custom_search_engine(const char *name, const char *query_url) {
  if (!s_app || !name || strlen(name) == 0 || !query_url ||
      strlen(query_url) == 0)
    return false;

  auto &settings = WebView::Application::settings();

  // Names identify engines everywhere else in this API and in the engine, so a
  // second engine under an existing name would be unreachable.
  if (settings.find_search_engine_by_name(StringView(name, strlen(name)))
          .has_value())
    return false;

  // Without the placeholder every query would be dropped on the floor.
  if (strstr(query_url, "%s") == nullptr)
    return false;

  // Let the engine validate the URL, so an engine added here is no more
  // lenient than one added on its own settings page.
  JsonObject engine;
  engine.set("name"sv, StringView(name, strlen(name)));
  engine.set("url"sv, StringView(query_url, strlen(query_url)));
  auto parsed = WebView::Settings::parse_custom_search_engine(
      JsonValue(move(engine)));
  if (!parsed.has_value())
    return false;

  settings.add_custom_search_engine(parsed.release_value());
  return true;
}

bool set_search_engine(const char *name) {
  if (!s_app)
    return false;

  auto &settings = WebView::Application::settings();
  auto current = settings.search_engine_settings();
  if (name && strlen(name) > 0) {
    auto engine =
        settings.find_search_engine_by_name(StringView(name, strlen(name)));
    if (!engine.has_value())
      return false;
    current.engine = move(engine);
  } else {
    current.engine = {};
  }
  settings.set_search_engine_settings(move(current));
  return true;
}

static char const *json_value_type_name(JsonValue::Type type) {
  switch (type) {
  case JsonValue::Type::Null:
    return "null";
  case JsonValue::Type::Bool:
    return "bool";
  case JsonValue::Type::Number:
    return "number";
  case JsonValue::Type::String:
    return "string";
  case JsonValue::Type::Array:
    return "array";
  case JsonValue::Type::Object:
    return "object";
  }
  return "unknown";
}

char *get_config_variable_definitions_json() {
  JsonArray definitions;
  for (auto const &variable : WebView::config_variable_definitions()) {
    JsonObject item;
    item.set("name"sv, variable.name);
    item.set("title"sv, variable.title);
    item.set("description"sv, variable.description);
    item.set("defaultValue"sv, variable.default_value);
    if (variable.array_element_type.has_value()) {
      auto const *type_name =
          json_value_type_name(*variable.array_element_type);
      item.set("arrayElementType"sv, StringView(type_name, strlen(type_name)));
    }
    definitions.must_append(move(item));
  }

  auto json = JsonValue(move(definitions)).serialized();
  auto bytes = json.to_byte_string();
  return strdup(bytes.characters());
}

char *get_config_variable_json(const char *name) {
  if (!s_app || !name)
    return nullptr;

  auto id =
      WebView::config_variable_id_from_name(StringView(name, strlen(name)));
  if (!id.has_value())
    return nullptr;

  auto const &value = WebView::Application::settings().config_variable(*id);
  auto bytes = value.serialized().to_byte_string();
  return strdup(bytes.characters());
}

bool set_config_variable_json(const char *name, const char *json_value) {
  if (!s_app || !name || !json_value)
    return false;

  auto id =
      WebView::config_variable_id_from_name(StringView(name, strlen(name)));
  if (!id.has_value())
    return false;

  auto parsed =
      JsonValue::from_string(StringView(json_value, strlen(json_value)));
  if (parsed.is_error())
    return false;

  WebView::Application::settings().set_config_variable(*id,
                                                       parsed.release_value());
  return true;
}

char *get_settings_json() {
  if (!s_app)
    return nullptr;

  auto json = WebView::Application::settings().serialize_json().serialized();
  auto bytes = json.to_byte_string();
  return strdup(bytes.characters());
}

bool apply_settings_json(const char *json) {
  if (!s_app || !json)
    return false;

  auto parsed = JsonValue::from_string(StringView(json, strlen(json)));
  if (parsed.is_error() || !parsed.value().is_object())
    return false;

  // The engine loads a whole snapshot, so the changes are merged into the
  // current one first; loading the changes alone would reset every key they
  // leave out to its default.
  auto &settings = WebView::Application::settings();
  auto snapshot = settings.serialize_json();
  auto merged = snapshot.as_object();
  WebView::Settings::apply_changes(merged, parsed.value().as_object());

  settings.replace_with_json(JsonValue(move(merged)),
                             WebView::Settings::PersistChange::Yes);
  return true;
}

bool remove_custom_search_engine(const char *name) {
  if (!s_app || !name || strlen(name) == 0)
    return false;

  StringView engine_name(name, strlen(name));
  // find_search_engine_by_name() also finds builtins, and removing one of
  // those would clear the selection without removing anything.
  for (auto const &engine : WebView::builtin_search_engines()) {
    if (engine.name == engine_name)
      return false;
  }

  auto &settings = WebView::Application::settings();
  auto engine = settings.find_search_engine_by_name(engine_name);
  if (!engine.has_value())
    return false;

  settings.remove_custom_search_engine(*engine);
  return true;
}

void copy_selection(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  it->second->selected_text()->when_resolved([view_id](ByteString const &text) {
    if (text.is_empty())
      return;
    auto it = g_web_views.find(view_id);
    if (it == g_web_views.end())
      return;
    WebView::Application::the().insert_clipboard_item(
        Web::Clipboard::SystemClipboardItem {
            { { MUST(String::from_utf8("text/plain"sv)), text } } });
  });
}

void paste_from_clipboard(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  it->second->paste_from_clipboard(Web::Clipboard::PasteMode::AllMimeTypes);
}

void select_all(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  it->second->select_all();
}

void view_source(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;

  it->second->get_source();
}

void set_loading_state_change_callback(int view_id,
                                       LoadingStateChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    bool is_loading = false;
    {
      std::lock_guard lock(it->second->m_info_mutex);
      it->second->m_loading_state_change_callback = callback;
      is_loading = it->second->is_loading();
    }
    if (callback)
      callback(is_loading);
  }
}

void set_cursor_change_callback(int view_id, CursorChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_cursor_change_callback = callback;
  }
}

void set_context_menu_request_callback(int view_id,
                                       ContextMenuRequestCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->set_context_menu_request_callback(callback);
}

void set_new_web_view_callback(int view_id, NewWebViewCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_new_web_view_callback = callback;
  }
}

void set_close_view_callback(int view_id, CloseViewCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_close_view_callback = callback;
    if (callback && it->second->m_closed_by_page)
      callback(view_id);
  }
}

void set_crash_state_callback(int view_id, CrashStateCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_crash_state_callback = callback;
  }
  if (callback && it->second->crash_overlay_active())
    it->second->report_crash_state();
}

void set_passkey_prompt_callback(PasskeyPromptCallback callback) {
  g_passkey_prompt_callback = callback;
}

void respond_passkey_prompt(uint64_t id, const char *answer_json) {
  auto it = g_passkey_prompts.find(id);
  if (it == g_passkey_prompts.end() || !answer_json)
    return;
  auto prompt = std::move(it->second);
  g_passkey_prompts.erase(it);
  auto parsed =
      JsonValue::from_string(StringView{answer_json, strlen(answer_json)});
  if (parsed.is_error() || !parsed.value().is_object())
    prompt.answer(JsonObject {});
  else
    prompt.answer(parsed.value().as_object());
}

void set_page_prompt_callback(PagePromptCallback callback) {
  g_page_prompt_callback = callback;
}

void respond_page_prompt(uint64_t id, const char *answer_json) {
  auto it = g_page_prompts.find(id);
  if (it == g_page_prompts.end() || !answer_json)
    return;
  JsonObject answer;
  auto parsed =
      JsonValue::from_string(StringView{answer_json, strlen(answer_json)});
  if (!parsed.is_error() && parsed.value().is_object())
    answer = parsed.value().as_object();
  // Taken out first: the answer can make the page ask something more.
  auto prompt = std::move(it->second);
  g_page_prompts.erase(it);
  if (!prompt.answer(answer))
    g_page_prompts[id] = std::move(prompt);
}

void set_tab_indicator_callback(int view_id, TabIndicatorCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  std::lock_guard lock(it->second->m_info_mutex);
  it->second->m_tab_indicator_callback = callback;
}

bool toggle_tab_muted(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;
  it->second->toggle_page_mute_state();
  return it->second->page_mute_state() == Web::HTML::MuteState::Muted;
}

bool is_tab_muted(int view_id) {
  auto it = g_web_views.find(view_id);
  return it != g_web_views.end() &&
         it->second->page_mute_state() == Web::HTML::MuteState::Muted;
}

void set_autocomplete_callback(AutocompleteResultCallback callback) {
  g_autocomplete_callback = callback;
}

void autocomplete_query(int view_id, uint64_t query_id, const char *query,
                        int limit) {
  if (!g_engine_ready || !g_autocomplete_service || !g_autocomplete_host ||
      !query)
    return;
  auto view = g_web_views.find(view_id);
  if (view == g_web_views.end())
    return;
  auto text = String::from_utf8(StringView{query, strlen(query)});
  if (text.is_error())
    return;

  auto &autocomplete = g_autocompletes[view_id];
  if (!autocomplete) {
    autocomplete = make<WebView::Autocomplete>(*g_autocomplete_host,
                                               view->second->is_private());
    autocomplete->on_autocomplete_query_complete =
        [view_id](WebView::AutocompleteQueryID id,
                  Vector<WebView::AutocompleteSuggestion> suggestions,
                  WebView::AutocompleteResultKind kind) {
          if (!g_autocomplete_callback)
            return;
          JsonArray rows;
          for (auto const &suggestion : suggestions)
            rows.must_append(suggestion_json(suggestion));
          g_autocomplete_callback(
              view_id, id,
              strdup(JsonValue(move(rows)).serialized().to_byte_string()
                         .characters()),
              kind == WebView::AutocompleteResultKind::Final);
        };
  }
  autocomplete->query_autocomplete_engine(
      query_id, text.release_value(),
      limit > 0 ? static_cast<size_t>(limit)
                : WebView::default_autocomplete_suggestion_limit);
}

void autocomplete_cancel(int view_id) {
  auto it = g_autocompletes.find(view_id);
  if (it != g_autocompletes.end() && it->second)
    it->second->cancel_pending_query();
}

void set_passkey_request_callback(PasskeyRequestCallback callback) {
  g_passkey_request_callback = callback;
  if (callback)
    use_platform_passkeys();
}

void respond_passkey_request(uint64_t id, const char *response_json,
                             const char *error_name) {
  auto it = g_passkey_requests.find(id);
  if (it == g_passkey_requests.end())
    return;
  auto answer = std::move(it->second);
  g_passkey_requests.erase(it);
  Optional<JsonObject> credential;
  if (response_json) {
    auto parsed = JsonValue::from_string(
        StringView{response_json, strlen(response_json)});
    if (!parsed.is_error() && parsed.value().is_object())
      credential = parsed.value().as_object();
  }
  StringView error =
      error_name ? StringView{error_name, strlen(error_name)} : StringView{};
  answer(credential, error);
}

void set_pointer_lock_callback(int view_id, PointerLockCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  std::lock_guard lock(it->second->m_info_mutex);
  it->second->m_pointer_lock_callback = callback;
}

void exit_pointer_lock(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->exit_pointer_lock();
}

void dispatch_pointer_lock_motion(int view_id, double dx, double dy,
                                  int buttons, int modifiers) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !it->second->m_pointer_locked)
    return;
  it->second->m_locked_wander_x += dx;
  it->second->m_locked_wander_y += dy;
  // The position is replaced with the locked one on the way in.
  it->second->dispatch_mouse_event(LADYBIRD_MOUSE_MOVE, 0, 0, 0, buttons,
                                   modifiers, 0, 0, LADYBIRD_WHEEL_DISCRETE,
                                   LADYBIRD_SCROLL_PHASE_NONE);
}

void set_unhandled_key_callback(int view_id, UnhandledKeyCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  std::lock_guard lock(it->second->m_info_mutex);
  it->second->m_unhandled_key_callback = callback;
}

double step_page_zoom(int view_id, int step) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return 1.0;
  // NB: Not set_zoom(): that one is the C interface's, for the screen's pixel
  //     density.
  if (step > 0)
    it->second->zoom_in();
  else if (step < 0)
    it->second->zoom_out();
  else
    it->second->reset_zoom();
  return it->second->zoom_level();
}

void set_fullscreen_change_callback(int view_id,
                                    FullscreenChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_fullscreen_change_callback = callback;
  }
}

char *get_focused_field_json(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return nullptr;
  auto field = it->second->focused_field().to_byte_string();
  return strdup(field.characters());
}

void set_touch_result_callback(int view_id, TouchResultCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_touch_result_callback = callback;
  }
}

void set_input_caret_rect_change_callback(
    int view_id, InputCaretRectChangeCallback callback) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    std::lock_guard lock(it->second->m_info_mutex);
    it->second->m_input_caret_rect_change_callback = callback;
  }
}

void commit_text_from_input_method(int view_id, const char *text) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !text)
    return;
  it->second->commit_text_from_input_method(
      Utf16String::from_utf8(StringView{text, strlen(text)}));
}

void set_marked_text_from_input_method(int view_id, const char *text) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !text)
    return;
  it->second->set_marked_text_from_input_method(
      Utf16String::from_utf8(StringView{text, strlen(text)}));
}

void commit_text_replacing(int view_id, const char *text, int start,
                           int length) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !text)
    return;
  it->second->commit_text_from_input_method(
      Utf16String::from_utf8(StringView{text, strlen(text)}), start, length);
}

void set_selection_from_input_method(int view_id, int anchor_offset,
                                     int focus_offset) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  it->second->set_selection_from_input_method(anchor_offset, focus_offset);
}

char *get_input_method_state_json(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return nullptr;
  auto const &state = it->second->input_method_state();
  JsonObject json;
  json.set("enabled"sv, state.is_enabled);
  json.set("cursor"sv, state.cursor_position);
  json.set("anchor"sv, state.anchor_position);
  json.set("before"sv, state.text_before_cursor.to_utf8());
  json.set("after"sv, state.text_after_cursor.to_utf8());
  auto serialized = json.serialized().to_byte_string();
  return strdup(serialized.characters());
}

void autofill_page_fields(int view_id, const char *fields_json) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end() || !fields_json)
    return;
  auto parsed =
      JsonValue::from_string(StringView{fields_json, strlen(fields_json)});
  if (parsed.is_error() || !parsed.value().is_array())
    return;
  Vector<u64> ids;
  Vector<Utf16String> values;
  parsed.value().as_array().for_each([&](JsonValue const &entry) {
    if (!entry.is_object())
      return;
    auto id = entry.as_object().get_u64("id"sv);
    auto value = entry.as_object().get_string("value"sv);
    if (!id.has_value() || !value.has_value())
      return;
    ids.append(*id);
    values.append(Utf16String::from_utf8(value->bytes_as_string_view()));
  });
  if (!ids.is_empty())
    it->second->autofill_fields(move(ids), move(values));
}

void unmark_text_from_input_method(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  it->second->unmark_text_from_input_method();
}

bool activate_context_menu_action(int view_id, int action_token) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;
  return it->second->activate_context_menu_action(action_token);
}

bool is_tab_loading(int view_id) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return false;
  return it->second->is_loading();
}

extern "C" {

void dispatch_mouse_event(int view_id, int type, int x, int y, int button,
                          int buttons, int modifiers, double wheel_delta_x,
                          double wheel_delta_y, int wheel_delta_precision,
                          int scroll_gesture_phase) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->dispatch_mouse_event(type, x, y, button, buttons, modifiers,
                                     wheel_delta_x, wheel_delta_y,
                                     wheel_delta_precision,
                                     scroll_gesture_phase);
  }
}

void dispatch_touch_event(int view_id, int phase, int pointer_id, int x, int y,
                          double width, double height, double pressure) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->dispatch_touch_event(phase, pointer_id, x, y, width, height,
                                     pressure);
  }
}

void set_view_focused(int view_id, bool focused) {
  auto it = g_web_views.find(view_id);
  if (it == g_web_views.end())
    return;
  // With several windows, the focused view is what application-wide actions
  // (View Source and the like) are about.
  if (focused)
    g_active_view_id = view_id;
  it->second->set_has_system_focus(focused);
}

void dispatch_key_event(int view_id, int type, int keycode, int modifiers,
                        uint32_t code_point, bool repeat) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end()) {
    it->second->dispatch_key_event(static_cast<Web::KeyEvent::Type>(type),
                                   keycode, modifiers, code_point, repeat);
  }
}
}

void set_ask_user_for_download_path_callback(
    AskUserForDownloadPathCallback callback) {
  g_ask_user_for_download_path_callback = callback;
}

void set_display_download_confirmation_dialog_callback(
    DisplayDownloadConfirmationDialogCallback callback) {
  g_display_download_confirmation_dialog_callback = callback;
}

void set_display_error_dialog_callback(DisplayErrorDialogCallback callback) {
  g_display_error_dialog_callback = callback;
}

void set_get_clipboard_text_callback(GetClipboardTextCallback callback) {
  g_get_clipboard_text_callback = callback;
}

void set_set_clipboard_text_callback(SetClipboardTextCallback callback) {
  g_set_clipboard_text_callback = callback;
}

void set_read_clipboard_callback(ReadClipboardCallback callback) {
  g_read_clipboard_callback = callback;
}

void finish_clipboard_read(uint64_t id, const char *text) {
  if (s_app)
    s_app->finish_system_clipboard_read(id, text);
}

void set_download_update_callback(DownloadUpdateCallback callback) {
  g_download_update_callback = callback;
}

void set_download_removed_callback(DownloadRemovedCallback callback) {
  g_download_removed_callback = callback;
}

void set_extension_event_callback(ExtensionEventCallback callback) {
  flutter_extensions::g_event_callback = callback;
  if (callback) {
    WebView::ExtensionTabs::set_ui_window_request_handler(
        [](WebView::WindowRequest const &request) {
          flutter_extensions::window_request(request);
        });
    flutter_extensions::send_actions();
  } else {
    WebView::ExtensionTabs::set_ui_window_request_handler({});
  }
}

static char *json_result(JsonValue value) {
  auto bytes = value.serialized().to_byte_string();
  return strdup(bytes.characters());
}

static JsonValue extension_error(StringView message) {
  JsonObject object;
  object.set("error"sv, message);
  return object;
}

char *extension_command(const char *command_json) {
  using namespace flutter_extensions;
  if (!command_json || !s_app || !WebView::Application::has_extension_registry())
    return nullptr;

  auto parsed = JsonValue::from_string(StringView {command_json, strlen(command_json)});
  if (parsed.is_error() || !parsed.value().is_object())
    return json_result(extension_error("Not a command"sv));
  auto const &command = parsed.value().as_object();
  auto name_string = command.get_string("cmd"sv).value_or({});
  StringView name = name_string.bytes_as_string_view();
  auto &application = WebView::Application::the();

  auto string_of = [&](StringView key) -> ByteString {
    auto value = command.get_string(key);
    return value.has_value() ? value->to_byte_string() : ByteString {};
  };
  auto view_of = [&](StringView key) -> WebView::ViewImplementation * {
    auto id = command.get_integer<u64>(key);
    return id.has_value() ? view_of_embedder_id(*id) : nullptr;
  };

  if (name == "installed"sv)
    return json_result(installed_json());
  if (name == "actions"sv) {
    send_actions();
    return json_result(JsonObject {});
  }
  if (name == "install_from_file"sv) {
    application.begin_extension_install(string_of("path"sv));
    return json_result(JsonObject {});
  }
  if (name == "answer_install"sv) {
    application.answer_extension_install(
        command.get_integer<u64>("requestId"sv).value_or(0),
        command.get_bool("accepted"sv).value_or(false));
    return json_result(JsonObject {});
  }
  if (name == "answer_permission"sv) {
    application.answer_extension_permission_prompt(
        command.get_integer<u64>("requestId"sv).value_or(0),
        command.get_bool("accepted"sv).value_or(false));
    return json_result(JsonObject {});
  }
  if (name == "set_enabled"sv) {
    application.set_installed_extension_enabled(
        string_of("id"sv), command.get_bool("enabled"sv).value_or(false));
    return json_result(JsonObject {});
  }
  if (name == "remove"sv) {
    application.remove_installed_extension(string_of("id"sv));
    return json_result(JsonObject {});
  }
  if (name == "set_private_allowed"sv) {
    if (auto result = application.set_extension_private_browsing_allowed(
            string_of("id"sv), command.get_bool("allowed"sv).value_or(false));
        result.is_error())
      return json_result(extension_error(result.error().bytes_as_string_view()));
    return json_result(JsonObject {});
  }
  if (name == "set_pinned"sv) {
    if (auto result = WebView::Application::extension_registry()
                          .set_pinned_to_toolbar(
                              string_of("id"sv),
                              command.get_bool("pinned"sv).value_or(false));
        result.is_error())
      return json_result(extension_error(result.error().bytes_as_string_view()));
    send_actions();
    return json_result(JsonObject {});
  }
  if (name == "click_action"sv) {
    auto *view = view_of("viewId"sv);
    if (!view)
      return json_result(extension_error("No such tab"sv));
    auto extension_id = string_of("extensionId"sv);
    auto result = command.get_bool("sidebar"sv).value_or(false)
                      ? WebView::ExtensionActions::toggle_sidebar(*view, extension_id)
                      : WebView::ExtensionActions::click(*view, extension_id);
    if (result.is_error())
      return json_result(extension_error(result.error().bytes_as_string_view()));
    return json_result(JsonObject {});
  }
  if (name == "open_options"sv) {
    auto *view = view_of("viewId"sv);
    if (!view)
      return json_result(extension_error("No such tab"sv));
    if (auto result = WebView::ExtensionActions::open_options_page(
            *view, string_of("extensionId"sv));
        result.is_error())
      return json_result(extension_error(result.error().bytes_as_string_view()));
    return json_result(JsonObject {});
  }
  if (name == "button_menu"sv) {
    auto *view = view_of("viewId"sv);
    if (!view)
      return json_result(JsonArray {});
    return json_result(menus_json(
        WebView::ExtensionMenus::button_menu_for(*view, string_of("extensionId"sv))));
  }
  if (name == "click_menu_item"sv) {
    if (auto *view = view_of("viewId"sv))
      WebView::ExtensionMenus::click(
          *view, command.get_integer<u64>("itemId"sv).value_or(0),
          command.get_integer<u32>("modifiers"sv).value_or(0));
    return json_result(JsonObject {});
  }
  if (name == "popup_dismissed"sv) {
    if (auto *popup = application.extension_popup_with_view(
            view_of("viewId"sv) ? view_of("viewId"sv)->view_id() : 0))
      application.close_extension_popup(popup->owner_view_id());
    return json_result(JsonObject {});
  }
  if (name == "window_report"sv) {
    WebView::WindowReport report;
    report.window_key = command.get_integer<u64>("windowKey"sv).value_or(0);
    report.is_popup = command.get_bool("isPopup"sv).value_or(false);
    auto state_text = string_of("state"sv);
    report.state = state_from_name(state_text.view())
                       .value_or(WebView::WindowState::Normal);
    report.is_focused = command.get_bool("focused"sv).value_or(false);
    report.is_closing = command.get_bool("closing"sv).value_or(false);
    report.is_private = command.get_bool("private"sv).value_or(false);
    report.bounds = {
        static_cast<int>(command.get_integer<i32>("left"sv).value_or(0)),
        static_cast<int>(command.get_integer<i32>("top"sv).value_or(0)),
        static_cast<int>(command.get_integer<i32>("width"sv).value_or(0)),
        static_cast<int>(command.get_integer<i32>("height"sv).value_or(0))};
    if (auto ids = command.get_array("viewIds"sv); ids.has_value()) {
      ids->for_each([&](JsonValue const &value) {
        auto *view = value.is_integer<u64>() ? view_of_embedder_id(value.as_integer<u64>()) : nullptr;
        if (view)
          report.view_ids.append(view->view_id());
        else
          report.view_ids.append({});
      });
    }
    if (auto current = command.get_integer<i32>("current"sv);
        current.has_value() && *current >= 0)
      report.current_index = static_cast<u32>(*current);
    if (auto *moved = view_of("movedViewId"sv))
      report.moved_view_id = moved->view_id();
    JsonObject answer;
    answer.set("accepted"sv, WebView::ExtensionTabs::window_did_report(report));
    return json_result(move(answer));
  }
  if (name == "window_request_done"sv) {
    Optional<String> error;
    if (auto message = command.get_string("error"sv); message.has_value())
      error = *message;
    Optional<u64> key;
    if (auto value = command.get_integer<u64>("windowKey"sv); value.has_value())
      key = *value;
    WebView::ExtensionTabs::window_request_done(
        command.get_integer<u64>("id"sv).value_or(0), move(error), key);
    return json_result(JsonObject {});
  }
  return json_result(extension_error("Unknown command"sv));
}

char *get_downloads_json() {
  if (!s_app)
    return strdup("[]");

  JsonArray array;
  for (auto const &download :
       WebView::Application::the().file_downloader().downloads())
    array.must_append(serialize_download(download));

  auto bytes = array.serialized().to_byte_string();
  return strdup(bytes.characters());
}

void cancel_download(uint64_t id) {
  if (!s_app)
    return;
  WebView::Application::the().file_downloader().cancel_download(id);
}

// Hands the file to the OS: the default handler for "Open", Finder for "Show
// in folder". Upstream moved this out of Application and into each frontend, so
// the engine asks the host itself.
void open_download(uint64_t id) {
  if (!s_app)
    return;
  if (auto download =
          WebView::Application::the().file_downloader().download(id);
      download.has_value())
    open_path_with_host(download->destination.string(), false);
}

void show_download_in_folder(uint64_t id) {
  if (!s_app)
    return;
  if (auto download =
          WebView::Application::the().file_downloader().download(id);
      download.has_value())
    open_path_with_host(download->destination.string(), true);
}

void prune_inactive_downloads() {
  if (!s_app)
    return;
  (void)WebView::Application::the()
      .file_downloader()
      .prune_inactive_downloads(WebView::IsPrivate::No);
}

// ---------------------------------------------------------------------------
// Developer tools: the engine's Firefox remote debugging server, which the
// embedder's tools connect to over the loopback interface.
// ---------------------------------------------------------------------------

int devtools_start() {
  if (!g_engine_ready)
    return 0;

  auto &application = WebView::Application::the();
  if (application.devtools_enabled())
    return g_devtools_port;

  // The application only takes a port through its options. The first free one
  // is used, so that a Firefox or Ladybird that is also being debugged, or a
  // second copy of the browser, does not get in the way.
  auto &options =
      const_cast<WebView::BrowserOptions &>(WebView::Application::browser_options());
  for (int port = 6080; port < 6100; ++port) {
    options.devtools_port = static_cast<u16>(port);
    auto result = application.toggle_devtools_enabled();
    if (!result.is_error()) {
      g_devtools_port = port;
      return port;
    }
  }

  std::fprintf(stderr, "devtools_start: no port from 6080 to 6099 is free\n");
  options.devtools_port.clear();
  return 0;
}

// The server asks nothing of whoever connects and runs script in any tab for
// them, so the embedder stops it whenever its tools are closed.
void devtools_stop() {
  if (!s_app || !WebView::Application::the().devtools_enabled())
    return;
  if (auto result = WebView::Application::the().toggle_devtools_enabled();
      result.is_error())
    std::fprintf(stderr, "devtools_stop: could not stop the server\n");
  g_devtools_port = 0;
}

uint64_t devtools_browser_id(int view_id) {
  auto it = g_web_views.find(view_id);
  return it == g_web_views.end() ? 0 : it->second->view_id();
}

void set_devtools_inspect_callback(DevToolsInspectCallback callback) {
  g_devtools_inspect_callback = callback;
}

void devtools_inspect_element(int view_id, int x, int y) {
  auto it = g_web_views.find(view_id);
  if (it != g_web_views.end())
    it->second->inspect_element_at(x, y);
}
