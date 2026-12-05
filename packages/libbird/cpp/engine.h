#ifndef ENGINE_H
#define ENGINE_H

#include <stdint.h>

#ifndef __cplusplus
#if !defined(__bool_true_false_are_defined)
typedef _Bool bool;
#define true 1
#define false 0
#define __bool_true_false_are_defined 1
#endif
#endif

#if defined(_WIN32)
// The engine exports what its header declares, and whoever includes the header
// to use the engine imports it.
#ifdef LADYBIRD_ENGINE_EXPORTS
#define LADYBIRD_API __declspec(dllexport)
#else
#define LADYBIRD_API __declspec(dllimport)
#endif
#else
#define LADYBIRD_API                                                           \
  __attribute__((visibility("default"))) __attribute__((used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*FrameCallback)(void *);
typedef void (*ResizeCallback)();

typedef struct {
  int fd;
  int width;
  int height;
  int pitch;
  uint32_t drm_format;
  uint64_t modifier;
  bool premultiplied;
  uint64_t generation;
} LadybirdLinuxDmaBufFrame;

LADYBIRD_API void configure_android_runtime(const char *resource_root,
                                            const char *user_dir,
                                            const char *native_library_dir,
                                            const char *certificates_path,
                                            const char *downloads_dir);

LADYBIRD_API void init_ladybird();

LADYBIRD_API int create_web_view();
LADYBIRD_API void destroy_web_view(int view_id);

LADYBIRD_API void *get_latest_pixel_buffer(int view_id);
LADYBIRD_API bool copy_latest_pixel_buffer(int view_id, uint8_t *out_buffer,
                                           int out_capacity, int *out_width,
                                           int *out_height);
LADYBIRD_API void *get_android_hardware_buffer(int view_id);
LADYBIRD_API uint64_t get_frame_generation(int view_id);
LADYBIRD_API bool acquire_latest_frame(int view_id, const uint8_t **out_pixels,
                                       int *out_width, int *out_height,
                                       int *out_pitch, uint64_t *out_generation,
                                       void **out_frame_handle);
LADYBIRD_API void release_latest_frame(void *frame_handle);
LADYBIRD_API bool
acquire_latest_linux_dmabuf_frame(int view_id,
                                  LadybirdLinuxDmaBufFrame *out_frame);

// The Direct3D texture of a view's latest frame, on Windows, where the compositor
// draws into textures that it shares by handle (an NT handle to a
// DXGI_FORMAT_R8G8B8A8_UNORM texture with premultiplied alpha, opened with
// ID3D11Device1::OpenSharedResource1). `buffer_id` names the texture, which the
// compositor draws into again and again, so the caller keeps what it opened for
// it. `handle` is only set when `buffer_id` is not `known_buffer_id` (pass 0 for
// none); it is a handle the caller owns and closes. Returns false when the
// latest frame is not a texture, as when it is a bitmap, which
// acquire_latest_frame() gives.
typedef struct {
  void *handle;
  int width;
  int height;
  uint64_t buffer_id;
  uint64_t generation;
} LadybirdWindowsD3DFrame;

LADYBIRD_API bool
acquire_latest_windows_d3d_frame(int view_id, uint64_t known_buffer_id,
                                 LadybirdWindowsD3DFrame *out_frame);

LADYBIRD_API void set_frame_callback(int view_id, FrameCallback callback,
                                     void *context);

LADYBIRD_API void set_resize_callback(int view_id, ResizeCallback callback);

LADYBIRD_API void resize_window(int view_id, int width, int height);

LADYBIRD_API void navigate_to(int view_id, const char *url);

LADYBIRD_API void set_zoom(int view_id, double zoom);

// Sets the page's preferred color scheme, mirroring the host's light/dark
// theme so `prefers-color-scheme` media queries resolve correctly.
// color_scheme: 0 = Auto, 1 = Dark, 2 = Light (matches
// Web::CSS::PreferredColorScheme).
LADYBIRD_API void set_preferred_color_scheme(int view_id, int color_scheme);

// Asks for pages as a desktop browser gets them: its user agent, and a layout
// at least 980 CSS pixels wide. Reloads the page.
LADYBIRD_API void set_desktop_site(int view_id, bool desktop_site);

LADYBIRD_API void set_display_metadata(int view_id, bool has_display_id,
                                       uint64_t display_id,
                                       double refresh_rate,
                                       double maximum_frames_per_second);

// The size, in physical pixels, of the screen the view is on: what pages read
// as `window.screen` and match with `device-width` media queries. Until a size
// is given they read zero, and sites may take the browser for a phone. Views
// created later start out with the size given last.
LADYBIRD_API void set_screen_size(int view_id, int width, int height);

// Whether the view's page is on screen. A hidden page reads as hidden
// (`document.visibilityState`) and no frames are made for it, as for a
// background tab. Views start out shown.
LADYBIRD_API void set_view_visible(int view_id, bool visible);

// For the Android plugin; elsewhere these do nothing.
//
// The fastest the screen refreshes, which pages are paced to. Set it before any
// view is created.
LADYBIRD_API void set_android_display_refresh_rate(double refresh_rate);

// Says that the plugin has started, or finished, drawing from a view's frame
// buffer. Call it in pairs, on the engine's thread. While any is being drawn
// from, what arrives for the engine waits (until the next tick at the latest),
// so that the buffer is not handed back to be rendered into.
LADYBIRD_API void set_android_frame_in_use(bool in_use);

LADYBIRD_API int get_iosurface_width(int view_id);

LADYBIRD_API int get_iosurface_height(int view_id);

typedef void (*UrlChangeCallback)(const char *);
typedef void (*TitleChangeCallback)(const char *);
typedef void (*FaviconChangeCallback)(const uint8_t *, int, int);
typedef void (*CrossSiteNavigationCallback)(int view_id);
typedef void (*LoadingStateChangeCallback)(bool is_loading);
typedef void (*CursorChangeCallback)(int cursor_type);
typedef void (*ContextMenuRequestCallback)(int view_id, char *menu_json);
// What a page asked of the window for a view it opened, as bits of
// NewWebViewCallback's `features`. The numbers after it only mean anything when
// their bit is set.
typedef enum {
  // A popup was asked for (window.open() with features that ask for one): a
  // window of its own with no tab strip, rather than a tab.
  LADYBIRD_WINDOW_POPUP = 1 << 0,
  LADYBIRD_WINDOW_HAS_X = 1 << 1,
  LADYBIRD_WINDOW_HAS_Y = 1 << 2,
  LADYBIRD_WINDOW_HAS_WIDTH = 1 << 3,
  LADYBIRD_WINDOW_HAS_HEIGHT = 1 << 4,
} LadybirdWindowFeature;

// x and y are the position and width and height the size of the page, in CSS
// pixels, as the page asked for them.
typedef void (*NewWebViewCallback)(int new_view_id, bool activate_tab,
                                   int features, int x, int y, int width,
                                   int height);
// Fired when the view's page has closed itself, as with window.close(). The
// view shows nothing from then on, and the embedder should destroy it.
typedef void (*CloseViewCallback)(int view_id);
typedef void (*InputCaretRectChangeCallback)(int view_id, bool has_rect, int x,
                                             int y, int width, int height);
// Fired when the page enters or exits fullscreen via the DOM Fullscreen API
// (e.g. `element.requestFullscreen()`/`document.exitFullscreen()`, or a
// <video>'s native fullscreen control). The embedder should present its own
// chrome accordingly (hide toolbars, go OS-fullscreen on desktop, etc).
typedef void (*FullscreenChangeCallback)(int view_id, bool is_fullscreen);
// Whether the view has a crash screen to show in place of a page whose process
// crashed. While it has, `crashed_url` is that page's address, which the
// receiver frees, and it is null once the page is back. The engine has already
// given the tab a new process, which shows nothing until the tab is reloaded or
// sent elsewhere.
typedef void (*CrashStateCallback)(int view_id, char *crashed_url,
                                   bool exceeded_memory_limit);
typedef void (*PointerLockCallback)(int view_id, bool locked);
// `type`, `keycode` and `modifiers` are as dispatch_key_event() took them.
typedef void (*UnhandledKeyCallback)(int view_id, int type, int keycode,
                                     int modifiers, bool repeat);
// What the page made of a step of a touch sent with dispatch_touch_event():
// `claimed` when it took the touch for its own use, so that the embedder must
// not pan with it. `phase` is a LadybirdTouchPhase. Steps the engine merged into
// later ones, or dropped, are not reported.
typedef void (*TouchResultCallback)(int view_id, int pointer_id, int phase,
                                    bool claimed);
// Fired whenever the tab's real session history changes for any reason (new
// navigation, pushState/replaceState, back/forward traversal, reload, or
// crash-recovery reseed). history_json is a JSON array of
// {step, url, current, ...} objects straight from Ladybird's own session
// history mirror -- the authoritative back/forward stack, not a
// reconstruction. Caller owns returned memory and must free it.
typedef void (*NavigationHistoryChangeCallback)(int view_id,
                                                 char *history_json);

LADYBIRD_API void set_url_change_callback(int view_id,
                                          UrlChangeCallback callback);
LADYBIRD_API void set_title_change_callback(int view_id,
                                            TitleChangeCallback callback);
LADYBIRD_API void set_favicon_change_callback(int view_id,
                                              FaviconChangeCallback callback);
LADYBIRD_API void
set_cross_site_navigation_callback(int view_id,
                                   CrossSiteNavigationCallback callback);
LADYBIRD_API void
set_loading_state_change_callback(int view_id,
                                  LoadingStateChangeCallback callback);
LADYBIRD_API void set_cursor_change_callback(int view_id,
                                             CursorChangeCallback callback);
LADYBIRD_API void set_context_menu_request_callback(
  int view_id, ContextMenuRequestCallback callback);
LADYBIRD_API void set_new_web_view_callback(int view_id,
                                            NewWebViewCallback callback);
// A page that closed before the callback was set is reported as soon as it is.
LADYBIRD_API void set_close_view_callback(int view_id,
                                          CloseViewCallback callback);
LADYBIRD_API void
set_input_caret_rect_change_callback(int view_id,
                                     InputCaretRectChangeCallback callback);
LADYBIRD_API void
set_fullscreen_change_callback(int view_id, FullscreenChangeCallback callback);
// Calls the callback at once if the view's page has crashed already.
LADYBIRD_API void set_crash_state_callback(int view_id,
                                           CrashStateCallback callback);
// Calls the callback with each key the page was given and left alone: nothing
// handled it and nothing called preventDefault(). That is when a browser may
// make a shortcut of it.
LADYBIRD_API void set_unhandled_key_callback(int view_id,
                                             UnhandledKeyCallback callback);
// ------------------------------------------------------------- page prompts

// What a page asks of the user outside of its own contents, as a JSON object
// with a "kind". The string is the receiver's to free. Where the kind asks a
// question, answer it with respond_page_prompt() and the id; a page whose
// question goes unanswered waits for it. The kinds, and the answer each takes:
//
//   alert         {message}                         {}
//   confirm       {message}                         {"accepted": bool}
//   prompt        {message, default}                {"value": text or null}
//   beforeunload  {}                                {"accepted": bool}
//   file          {multiple, accept: [MIME types    {"paths": [file paths]}
//                  and extensions]}
//   select        {x, y, minWidth, items}, in       {"id": option id or null}
//                 device pixels from the top left
//                 of the page; items are
//                 {type: "option", id, label,
//                 selected, disabled}, {type:
//                 "group", label, items: [...]} and
//                 {type: "separator"}
//   color         {color: "#rrggbb"}                {"color": "#rrggbb" or null,
//                                                   "done": bool}: the page
//                 follows the colour as it is picked, until an answer is done.
//   date          {inputType, value, min, max}      {"value": text or null}
//   validation    {x, y, message}, no answer: what a form says is wrong with
//                 a field, where it is. An empty message takes it back.
//   paste         {}: a page asks to see what the system clipboard holds.
//                 Answered with {"accepted": bool}.
//   withdraw      {prompt}, no answer: the question with that id is taken back.
//   dismiss       {}, no answer: the questions of the view are taken back.
typedef void (*PagePromptCallback)(uint64_t id, int view_id, char *prompt_json);
LADYBIRD_API void set_page_prompt_callback(PagePromptCallback callback);
LADYBIRD_API void respond_page_prompt(uint64_t id, const char *answer_json);

// What a tab is doing that its strip may show, as LadybirdTabIndicator:
// whether it plays audio, and whether it uses the location, the microphone or
// the camera. It is called when one starts, and when it has stopped for a
// moment.
typedef enum {
  LADYBIRD_TAB_PLAYING_AUDIO = 0,
  LADYBIRD_TAB_USING_LOCATION = 1,
  LADYBIRD_TAB_USING_MICROPHONE = 2,
  LADYBIRD_TAB_USING_CAMERA = 3,
} LadybirdTabIndicator;
typedef void (*TabIndicatorCallback)(int view_id, int indicator, bool visible);
LADYBIRD_API void set_tab_indicator_callback(int view_id,
                                             TabIndicatorCallback callback);
// Mutes the tab's audio, or lets it play again. Returns whether it is muted.
LADYBIRD_API bool toggle_tab_muted(int view_id);
LADYBIRD_API bool is_tab_muted(int view_id);

// Suggestions for the omnibox, from the search engine and from the history. A
// query is answered as more of it is known, with the rows so far as a JSON
// array of {source, text, display, title, subtitle, isVerbatim, relevance},
// `is_final` on the last. The string is the receiver's to free. The search
// engine is only asked where the settings allow it, and it has a suggestions
// address. A new query, or autocomplete_cancel(), ends the one before it.
typedef void (*AutocompleteResultCallback)(int view_id, uint64_t query_id,
                                           char *suggestions_json,
                                           bool is_final);
LADYBIRD_API void set_autocomplete_callback(AutocompleteResultCallback callback);
LADYBIRD_API void autocomplete_query(int view_id, uint64_t query_id,
                                     const char *query, int limit);
LADYBIRD_API void autocomplete_cancel(int view_id);

// ------------------------------------------------------------------ passkeys

// What a page's passkey ceremony asks of the user, as a JSON object with a
// "kind": "choice", "securityKey", "phone", "pin", "message" or "dismiss". The
// string is the receiver's to free. Where the kind asks a question, answer it
// with respond_passkey_prompt() and the id; "dismiss" takes back whatever the
// view is being asked.
typedef void (*PasskeyPromptCallback)(uint64_t id, int view_id,
                                      char *prompt_json);
LADYBIRD_API void set_passkey_prompt_callback(PasskeyPromptCallback callback);
// {"choice": index} or {"choice": null} for a choice, {"pin": text or null}
// for a PIN, and {"cancel": true} for a security key.
LADYBIRD_API void respond_passkey_prompt(uint64_t id, const char *answer_json);

// For a platform whose own service makes and uses passkeys, as Android's
// Credential Manager does. Once a callback is set, every request goes to it as
// {"origin": …, "clientDataJson": base64url, "request": the WebAuthn JSON of
// the options}, with `type` "create" or "get". Both strings are the
// receiver's to free.
typedef void (*PasskeyRequestCallback)(uint64_t id, char *type,
                                       char *request_json);
LADYBIRD_API void set_passkey_request_callback(PasskeyRequestCallback callback);
// The platform's answer: the WebAuthn JSON of the credential, or null and the
// name of the DOMException the page is to get.
LADYBIRD_API void respond_passkey_request(uint64_t id,
                                          const char *response_json,
                                          const char *error_name);

// Calls the callback when a page locks the pointer, and when it gives it back
// or has it taken. While it is locked the embedder is to keep the system's
// pointer still and hidden, and to report the mouse with
// dispatch_pointer_lock_motion().
LADYBIRD_API void set_pointer_lock_callback(int view_id,
                                            PointerLockCallback callback);
// Takes the pointer back from the page, as when the user goes elsewhere.
LADYBIRD_API void exit_pointer_lock(int view_id);
// How far the mouse moved while the pointer is locked, in device pixels.
// `buttons` and `modifiers` are as dispatch_mouse_event() takes them.
LADYBIRD_API void dispatch_pointer_lock_motion(int view_id, double dx,
                                               double dy, int buttons,
                                               int modifiers);
// Zooms the page one step in (a positive `step`) or out (a negative one), or
// back to its normal size (0), as a browser's zoom keys do. The engine keeps
// the zoom for the site. Returns the zoom the page is at, where 1 is normal.
LADYBIRD_API double step_page_zoom(int view_id, int step);
// Registers callback and immediately invokes it once with the view's current
// session history, matching set_url_change_callback's convention.
LADYBIRD_API void set_navigation_history_change_callback(
  int view_id, NavigationHistoryChangeCallback callback);
// Asks the page's current fullscreen element (if any) to exit fullscreen,
// e.g. in response to a platform back gesture/button while a page or video
// is fullscreen. No-op if the page isn't currently fullscreen. This mirrors
// what pressing Escape already does inside the engine, but lets the embedder
// trigger it from outside a key event (e.g. Android's back gesture).
LADYBIRD_API void request_exit_fullscreen(int view_id);
// Tells the engine that the embedder has *settled* into (or out of)
// fullscreen — call this only after your own platform-level transition
// (OS window fullscreen, immersive mode, etc) has actually completed, not
// as an immediate reaction to the fullscreen_change callback firing. This
// unblocks the DOM Fullscreen API's pending enter/exit operation, letting
// `document.fullscreenElement`/`fullscreenchange` resolve correctly.
LADYBIRD_API void confirm_fullscreen_state(int view_id, bool is_fullscreen);
LADYBIRD_API bool activate_context_menu_action(int view_id, int action_token);
LADYBIRD_API bool is_tab_loading(int view_id);

// Feeds committed/composed text from a platform input method (e.g. a Flutter
// soft keyboard IME) into the currently-focused editable element.
LADYBIRD_API void commit_text_from_input_method(int view_id, const char *text);
// Sets in-progress (preedit/marked) composition text, replacing any previous
// marked text. Used for predictive/composed input methods (e.g. Pinyin).
LADYBIRD_API void set_marked_text_from_input_method(int view_id,
                                                     const char *text);
// Finalizes (commits in place) any current marked text.
LADYBIRD_API void unmark_text_from_input_method(int view_id);
// Commits text in place of a stretch of what is around the cursor: `start` is
// where it begins as an offset from the cursor, or from where the marked text
// begins if there is some, and `length` how long it is, both in UTF-16 units.
LADYBIRD_API void commit_text_replacing(int view_id, const char *text,
                                        int start, int length);
// Moves the selection, to offsets from the cursor in UTF-16 units.
LADYBIRD_API void set_selection_from_input_method(int view_id,
                                                  int anchor_offset,
                                                  int focus_offset);
// What the engine says is around the cursor of the focused field, as JSON:
// whether it takes text, the cursor and the selection's other end as offsets
// into the field, and the text just before and after the cursor. It is current
// as of the last InputCaretRectChangeCallback. The caller frees it.
LADYBIRD_API char *get_input_method_state_json(int view_id);
// Fills fields of the focused document, as a password manager chose to: a JSON
// array of {"id": …, "value": …}, with the ids get_focused_field_json() gave.
LADYBIRD_API void autofill_page_fields(int view_id, const char *fields_json);

LADYBIRD_API void tick_ladybird();

LADYBIRD_API void reload_tab(int view_id);
LADYBIRD_API void go_back(int view_id);
LADYBIRD_API void go_forward(int view_id);
LADYBIRD_API bool can_go_back(int view_id);
LADYBIRD_API bool can_go_forward(int view_id);
// Creates a view holding a copy of this view's session history and
// sessionStorage, at the entry delta steps from the current one, and loads that
// entry. Returns the new view's id, or -1 if there is no such entry. This view
// is left as it is.
LADYBIRD_API int create_web_view_at_history_delta(int view_id, int delta);
LADYBIRD_API char *get_view_url(int view_id);

// Returns the profile's config directory, where embedder-owned per-profile
// files live. Caller owns returned memory and must free it.
LADYBIRD_API char *get_profile_config_directory();

// Returns the current page's favicon hash, or nullptr when it has none.
// Caller owns returned memory and must free it.
LADYBIRD_API char *get_view_favicon_hash(int view_id);

// Returns the PNG of the favicon with this hash, base64-encoded, or nullptr
// when the engine has none. Caller owns returned memory and must free it.
LADYBIRD_API char *get_favicon_png_base64(const char *favicon_hash);

// Returns a JSON array string of history autocomplete entries. Suggestions
// always come from the non-private history store, matching
// WebView::Autocomplete, regardless of whether the target view is private.
// Caller owns returned memory and must free it.
// ---------------------------------------------------------------------------
// Find in page
// ---------------------------------------------------------------------------

// Where a search stands: current is the 0-based match that is selected, and
// total how many there are, or -1 while that is not known.
typedef void (*FindInPageCallback)(int view_id, int current, int total);

LADYBIRD_API void set_find_in_page_callback(FindInPageCallback callback);
// Searches the view's page, highlighting every match. An empty query clears.
LADYBIRD_API void find_in_page(int view_id, const char *query);
LADYBIRD_API void find_in_page_next(int view_id);
LADYBIRD_API void find_in_page_previous(int view_id);
LADYBIRD_API void find_in_page_end(int view_id);

// Developer tools. devtools_start() turns on the engine's DevTools server, if it
// is off, and returns the port it listens on at 127.0.0.1, or 0 if it could not
// start. devtools_stop() turns it off. The server has no authentication, so it
// should only be on while the embedder's tools are open.
LADYBIRD_API int devtools_start();
LADYBIRD_API void devtools_stop();

// The number the DevTools server knows a view by, or 0 for no such view.
LADYBIRD_API uint64_t devtools_browser_id(int view_id);

// Called when the user asks to inspect an element while no tools are connected:
// the embedder opens them, then passes the same position (in the view's pixels)
// to devtools_inspect_element().
typedef void (*DevToolsInspectCallback)(int view_id, int x, int y);
LADYBIRD_API void
set_devtools_inspect_callback(DevToolsInspectCallback callback);
LADYBIRD_API void devtools_inspect_element(int view_id, int x, int y);

// A JSON array of the pages in the history, newest first, at most limit of
// them, for the new tab page: each with "url", "visitCount" and "lastVisited"
// (milliseconds since 1970), and "title" and "favicon" (a base64 PNG) when
// there are any. From the non-private history, as suggestions are. Caller owns
// returned memory and must free it.
LADYBIRD_API char *history_entries_json(int limit);

// Removes a page from the history, and so from what is suggested.
LADYBIRD_API void remove_history_entry(const char *url);

LADYBIRD_API char *history_autocomplete_json(int view_id, const char *query,
                                              int limit);

// Returns a JSON array string of every search engine the engine knows about --
// its builtins, then any custom engines added through this API or through the
// engine's own about:settings page -- each with "name" and "queryUrl" fields.
// Caller owns returned memory and must free it.
LADYBIRD_API char *get_search_engines_json();

// Adds a custom search engine. `name` must be non-empty and unused by any other
// engine (builtin or custom); `query_url` must be a valid absolute URL
// containing "%s" where the query text goes, e.g.
// "https://example.com/search?q=%s". Returns false without changing anything if
// the engine rejects either one (the engine validates the URL, so a name that
// merely looks like a URL is still rejected). Adding an engine does not select
// it -- call set_search_engine() with its name for that.
LADYBIRD_API bool add_custom_search_engine(const char *name,
                                           const char *query_url);

// Returns the name of the currently configured search engine, or nullptr if
// no explicit search engine has been configured (the embedder should treat
// this as "use the default"). Caller owns returned memory and must free it.
LADYBIRD_API char *get_search_engine_name();

// Sets the active search engine by name (must match a builtin or custom
// search engine name). Pass nullptr or an empty string to clear the
// selection and fall back to the default. Returns false -- leaving the
// current selection untouched -- if `name` is non-empty and no engine by that
// name exists, so a typo is reported instead of silently falling back.
LADYBIRD_API bool set_search_engine(const char *name);

// Returns a JSON array string describing all generic config variables
// exposed by the engine (name, title, description, default value, and
// optional array element type). Caller owns returned memory and must free
// it.
LADYBIRD_API char *get_config_variable_definitions_json();

// Returns the current JSON-encoded value of a config variable by name, or
// nullptr if the name is not recognized. Caller owns returned memory and
// must free it.
LADYBIRD_API char *get_config_variable_json(const char *name);

// Sets a config variable by name from a JSON-encoded value. Returns false if
// the name is not recognized (invalid values are silently ignored, matching
// engine behavior).
LADYBIRD_API bool set_config_variable_json(const char *name,
                                           const char *json_value);

// Returns a JSON object string snapshot of all engine settings (search
// engine, tab settings, zoom, languages, browsing behavior, etc), as defined
// by WebView::Settings::serialize_json(). Caller owns returned memory and
// must free it.
LADYBIRD_API char *get_settings_json();

// Applies changes to the engine settings and saves them. `json` is a JSON
// object shaped like get_settings_json()'s, but holding only what changes:
// objects merge into the ones they name, and a null removes a key. Returns
// false if the engine is not initialized or `json` is not a JSON object.
LADYBIRD_API bool apply_settings_json(const char *json);

// Removes the custom search engine called `name`. Builtin engines cannot be
// removed, and an unknown name changes nothing. Returns false when no custom
// engine by that name exists. Removing the selected engine clears the
// selection, as the engine's own settings page does.
LADYBIRD_API bool remove_custom_search_engine(const char *name);

LADYBIRD_API void copy_selection(int view_id);
LADYBIRD_API void paste_from_clipboard(int view_id);
LADYBIRD_API void select_all(int view_id);

// Asks the engine for the view's page source. The engine answers
// asynchronously by opening a new view (announced through the new_web_view
// callback) whose page shows the syntax-highlighted source; there is no
// return value to wait on.
LADYBIRD_API void view_source(int view_id);

// Event types for dispatch_mouse_event(). These are FlutterBird's own ABI
// values and are mapped onto the engine's Web::MouseEvent::Type inside the
// engine -- do not pass the engine's enum values directly, they are not stable
// (e.g. the engine inserted MouseCancel before MouseWheel, which silently
// turned every wheel event into a cancel).
typedef enum {
  LADYBIRD_MOUSE_DOWN = 0,
  LADYBIRD_MOUSE_UP = 1,
  LADYBIRD_MOUSE_MOVE = 2,
  LADYBIRD_MOUSE_LEAVE = 3,
  LADYBIRD_MOUSE_WHEEL = 4,
} LadybirdMouseEventType;

// How the wheel deltas of a mouse-wheel event were produced, matching
// Web::WheelDeltaPrecision. Discrete deltas come from stepwise input (mouse
// wheel notches); precise ones from input that reports exact pixel distances
// (touchpad panning).
typedef enum {
  LADYBIRD_WHEEL_DISCRETE = 0,
  LADYBIRD_WHEEL_PRECISE = 1,
} LadybirdWheelDeltaPrecision;

// Where a mouse-wheel event sits in its scroll gesture, matching
// Web::ScrollGesturePhase. A touchpad's steps belong to one gesture that starts
// when the fingers land (Ongoing), continues through the momentum after they
// lift (Momentum), and ends when it settles (Ended); a mouse wheel has no
// phase. The engine needs this to stretch a scroller at its edge, to know when
// a stretch springs back, and to latch a gesture to the right scroller.
typedef enum {
  LADYBIRD_SCROLL_PHASE_NONE = 0,
  LADYBIRD_SCROLL_PHASE_ONGOING = 1,
  LADYBIRD_SCROLL_PHASE_MOMENTUM = 2,
  LADYBIRD_SCROLL_PHASE_ENDED = 3,
} LadybirdScrollGesturePhase;

LADYBIRD_API void dispatch_mouse_event(
    int view_id, int type, int x, int y, int button, int buttons, int modifiers,
    double wheel_delta_x, double wheel_delta_y,
    int wheel_delta_precision, int scroll_gesture_phase);

// A step of one finger's touch.
typedef enum {
  LADYBIRD_TOUCH_DOWN = 0,
  LADYBIRD_TOUCH_UP = 1,
  LADYBIRD_TOUCH_MOVE = 2,
  // The browser takes the touch back, as when it starts panning with it.
  LADYBIRD_TOUCH_CANCEL = 3,
} LadybirdTouchPhase;

// Gives the page a finger's touch, as pointer events of type "touch" and as
// touch events. A tap brings the page the mouse events and the click that go
// with it. The page is never scrolled by this: panning is the embedder's to do,
// with wheel events, for the touches the page leaves to it (see
// set_touch_result_callback). `pointer_id` is positive and is the finger's own
// from its going down to its going up. `x`, `y` are in physical pixels, and
// `width`, `height` are the size of the contact in CSS pixels.
LADYBIRD_API void dispatch_touch_event(int view_id, int phase, int pointer_id,
                                       int x, int y, double width,
                                       double height, double pressure);

// What the page's focused field takes, and what the page says of it, as JSON:
// `tag` ("input", "textarea" or "contenteditable"), `type` (of an input),
// `editable`, `id`, `inForm`, `hasNext` (another field of its form follows),
// and the `inputmode`, `enterkeyhint`, `autocorrect` and `autocapitalize`
// attributes where set. An empty string where nothing that takes text has the
// focus. Up to date whenever the input caret rect callback is called. The
// caller frees it; NULL for a view that is not there.
LADYBIRD_API char *get_focused_field_json(int view_id);

LADYBIRD_API void set_touch_result_callback(int view_id,
                                            TouchResultCallback callback);

// Tells the engine whether this view (and so its tab) holds system focus.
// WebContent only has a focused navigable while it does, and the actions that
// work on a selection -- select all, copy, and the text-input ones -- act on
// that navigable, so nothing is selected or copied without this.
LADYBIRD_API void set_view_focused(int view_id, bool focused);

LADYBIRD_API void dispatch_key_event(int view_id, int type, int keycode,
                                     int modifiers, uint32_t code_point,
                                     bool repeat);

typedef char *(*AskUserForDownloadPathCallback)(const char *suggestion);
typedef void (*DisplayDownloadConfirmationDialogCallback)(
    const char *suggestion, const char *path);
typedef void (*DisplayErrorDialogCallback)(const char *message);

LADYBIRD_API void set_ask_user_for_download_path_callback(
    AskUserForDownloadPathCallback callback);
LADYBIRD_API void set_display_download_confirmation_dialog_callback(
    DisplayDownloadConfirmationDialogCallback callback);
LADYBIRD_API void
set_display_error_dialog_callback(DisplayErrorDialogCallback callback);

// Fired whenever a download is created or its progress/status changes.
// Payload is a single JSON object: {id, url, fileName, destination, status,
// downloadedSize, totalSize, error}, matching the shape returned by
// get_downloads_json()'s array entries. Caller owns the string and must free
// it (mirrors every other *_json callback/getter in this header).
typedef void (*DownloadUpdateCallback)(const char *download_json);
// Fired when a download is pruned from the engine's tracked list.
typedef void (*DownloadRemovedCallback)(uint64_t id);

LADYBIRD_API void
set_download_update_callback(DownloadUpdateCallback callback);
LADYBIRD_API void
set_download_removed_callback(DownloadRemovedCallback callback);

// Browser extensions. Extensions run inside the web content processes: a
// content script lives in an isolated world of its own with a bridge to the
// embedder. The bridge carries opaque strings (JSON, by the embedder's own
// convention) and this API only addresses them, so what an extension's API
// means is decided entirely by the embedder.
//
// A "context" is one extension's world in one document, named by a number that
// is unique across processes. Every string handed to these callbacks is owned
// by the callee and must be freed.
typedef void (*ExtensionContextCreatedCallback)(uint64_t context_id,
                                                int view_id,
                                                char *extension_uuid,
                                                char *url, bool is_top_level);
typedef void (*ExtensionContextDestroyedCallback)(uint64_t context_id);
typedef void (*ExtensionMessageCallback)(uint64_t context_id, char *payload);

// view_id is the tab the document is in, or -1 when it is not one the embedder
// knows.
LADYBIRD_API void set_extension_callbacks(
  ExtensionContextCreatedCallback created,
  ExtensionContextDestroyedCallback destroyed, ExtensionMessageCallback message);

// A request that is about to be sent, held until the embedder says what the
// extensions want done with it. details_json describes the request the way a
// webRequest listener sees it; view_id is the tab it is for, or -1. The string
// is owned by the callee. Answer with respond_extension_intercept; a request
// not answered stays held.
typedef void (*ExtensionInterceptCallback)(uint64_t request_id, int view_id,
                                           char *details_json);
LADYBIRD_API void
set_extension_intercept_callback(ExtensionInterceptCallback callback);

// Answers a held request. verdict_json is {} to let it go ahead, or an object
// with any of cancel, redirectUrl and requestHeaders. Returns false when the
// request's process is gone.
LADYBIRD_API bool respond_extension_intercept(uint64_t request_id,
                                              const char *verdict_json);

// Replaces the extension state every web content process holds, now and for
// each one started later: a JSON document of the extensions' content scripts
// and the `browser` shim they run with. Pass it again whenever it changes.
LADYBIRD_API void set_extension_state(const char *state_json);

// Sends a string to one context. Returns false when its process is gone.
LADYBIRD_API bool send_extension_message(uint64_t context_id,
                                         const char *payload);

// Returns a JSON array string snapshot of all known downloads. Caller owns
// returned memory and must free it.
LADYBIRD_API char *get_downloads_json();
LADYBIRD_API void cancel_download(uint64_t id);
LADYBIRD_API void open_download(uint64_t id);
LADYBIRD_API void show_download_in_folder(uint64_t id);
LADYBIRD_API void prune_inactive_downloads();

// Bridges the engine's clipboard access to the host Flutter layer (e.g.
// package:flutter/services.dart Clipboard), since the engine itself has no
// access to the real OS clipboard. GetClipboardTextCallback is invoked
// synchronously mid-paste, so the embedder must have the text ready
// up-front (e.g. by pre-fetching Clipboard.getData before triggering
// paste_from_clipboard). Caller owns the returned string and must free it.
typedef char *(*GetClipboardTextCallback)();
// Invoked with the plain-text selection whenever the engine wants to write
// to the system clipboard (e.g. after a "Copy" action). Fire-and-forget.
typedef void (*SetClipboardTextCallback)(const char *text);

LADYBIRD_API void
set_get_clipboard_text_callback(GetClipboardTextCallback callback);
LADYBIRD_API void
set_set_clipboard_text_callback(SetClipboardTextCallback callback);

// A paste, or a page the user lets paste, wants what the system clipboard holds,
// which the app may take a moment to read. Answer with finish_clipboard_read()
// and the id: the text, or null for none. Without this the engine reads what
// GetClipboardTextCallback gives it.
typedef void (*ReadClipboardCallback)(uint64_t id);
LADYBIRD_API void set_read_clipboard_callback(ReadClipboardCallback callback);
LADYBIRD_API void finish_clipboard_read(uint64_t id, const char *text);

// ---------------------------------------------------------------------------
// Location
//
// Only Android needs these: elsewhere the engine gets locations itself.
// ---------------------------------------------------------------------------

// Called with true each time a page starts waiting for a position, and with
// false once none is.
typedef void (*GeolocationWantedCallback)(bool wanted);

LADYBIRD_API void set_geolocation_callback(GeolocationWantedCallback wanted);
// Degrees and meters. altitude, altitude_accuracy, heading and speed are NaN
// where the system does not say.
LADYBIRD_API void deliver_geolocation_position(double latitude,
                                               double longitude,
                                               double accuracy, double altitude,
                                               double altitude_accuracy,
                                               double heading, double speed);
// denied: the system keeps the location from the browser, as against merely
// not having one.
LADYBIRD_API void deliver_geolocation_error(bool denied, const char *message);

// ---------------------------------------------------------------------------
// Site permissions
// ---------------------------------------------------------------------------

// A page is asking for a permission. request_json is
// {"name","origin","isFile","showOsHint","systemDenied"} and belongs to the
// receiver, who must free it. The request waits until it is answered with
// respond_permission_prompt, or is withdrawn.
typedef void (*PermissionPromptRequestCallback)(int view_id, uint64_t prompt_id,
                                                char *request_json);
// The engine no longer wants an answer to the prompt.
typedef void (*PermissionPromptCancelCallback)(int view_id, uint64_t prompt_id);

LADYBIRD_API void
set_permission_callbacks(PermissionPromptRequestCallback request,
                         PermissionPromptCancelCallback cancel);
// Call when the prompt has actually been put on screen.
LADYBIRD_API void permission_prompt_shown(uint64_t prompt_id);
// outcome: 0 allow always, 1 allow once, 2 block, 3 dismissed, 4 ignored,
// 5 cancelled (Web::Permissions::PromptOutcome).
LADYBIRD_API void respond_permission_prompt(uint64_t prompt_id, int outcome);

// {"origin","opaque","rows":[{"name","decision","requested"}]} for the site the
// view shows, or null for an unknown view. The caller must free it.
LADYBIRD_API char *get_site_permissions(int view_id);
// decision is "allow", "block" or "ask".
LADYBIRD_API void set_site_permission(int view_id, const char *origin,
                                      const char *name, const char *decision);
LADYBIRD_API void reset_site_permissions(int view_id, const char *origin);

// ---------------------------------------------------------------------------
// Picture-in-Picture
// ---------------------------------------------------------------------------

#define LADYBIRD_PIP_OPEN 0
#define LADYBIRD_PIP_RESIZE 1
#define LADYBIRD_PIP_HIDE 2
#define LADYBIRD_PIP_CLOSED 3
#define LADYBIRD_PIP_BACK_TO_TAB 4

// What the floating window of a video has to do. view_id is the view to show in
// it, owner_view_id the tab the video is in. Sizes are in logical points.
typedef void (*PictureInPictureEventCallback)(int owner_view_id, int view_id,
                                              int event, int width, int height);
// The answer to request_picture_in_picture_availability: whether the view's
// page has a video that can float, and whether one of its videos is floating.
typedef void (*PictureInPictureAvailabilityCallback)(int view_id,
                                                     bool available,
                                                     bool active);

LADYBIRD_API void set_picture_in_picture_availability_callback(
    PictureInPictureAvailabilityCallback callback);
LADYBIRD_API void request_picture_in_picture_availability(int view_id);
// Floats the page's best video, or brings back the one that is floating.
LADYBIRD_API void toggle_picture_in_picture(int view_id);

LADYBIRD_API void
set_picture_in_picture_callback(PictureInPictureEventCallback callback);
LADYBIRD_API void set_picture_in_picture_screen_size(int width, int height);
// The user resized the floating window.
LADYBIRD_API void picture_in_picture_resized(int view_id, int width,
                                             int height);
// The floating window is being closed by something other than its own controls.
LADYBIRD_API void close_picture_in_picture(int view_id);

#ifdef __cplusplus
}
#endif

#endif // ENGINE_H