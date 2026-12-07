#include "../../../../cpp/engine.h"

#include <android/hardware_buffer_jni.h>
#include <android/log.h>
#include <jni.h>

#include <algorithm>
#include <map>
#include <mutex>
#include "egl_blitter.h"

static std::map<int, EglBlitter*> g_blitters;
static std::mutex g_blitters_mutex;

extern "C" void android_set_arrived_events_handled_callback(void (*callback)());

static JavaVM *g_java_vm = nullptr;
static jclass g_plugin_class = nullptr;
static jmethodID g_events_handled_method = nullptr;

// Runs on the thread the engine runs on, which is the main thread of the app.
static void on_arrived_events_handled() {
  JNIEnv *env = nullptr;
  if (!g_java_vm || g_java_vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK || !env)
    return;
  env->CallStaticVoidMethod(g_plugin_class, g_events_handled_method);
  if (env->ExceptionCheck())
    env->ExceptionClear();
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeWatchArrivedEvents(
    JNIEnv *env, jclass clazz, jboolean watch) {
  if (watch != JNI_TRUE) {
    android_set_arrived_events_handled_callback(nullptr);
    return;
  }
  env->GetJavaVM(&g_java_vm);
  if (!g_plugin_class)
    g_plugin_class = static_cast<jclass>(env->NewGlobalRef(clazz));
  g_events_handled_method = env->GetStaticMethodID(clazz, "onArrivedEventsHandled", "()V");
  if (!g_events_handled_method) {
    env->ExceptionClear();
    __android_log_print(ANDROID_LOG_ERROR, "LadybirdPlugin", "onArrivedEventsHandled was not found; frames are drawn at the tick");
    return;
  }
  android_set_arrived_events_handled_callback(on_arrived_events_handled);
}

static const char *get_utf_chars(JNIEnv *env, jstring value) {
  if (!value)
    return nullptr;
  return env->GetStringUTFChars(value, nullptr);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeConfigureAndroid(
    JNIEnv *env, jclass, jstring resource_root, jstring user_dir,
    jstring native_library_dir, jstring certificates_path,
    jstring downloads_dir) {
  auto const *resource_root_chars = get_utf_chars(env, resource_root);
  auto const *user_dir_chars = get_utf_chars(env, user_dir);
  auto const *native_library_dir_chars = get_utf_chars(env, native_library_dir);
  auto const *certificates_path_chars = get_utf_chars(env, certificates_path);
  auto const *downloads_dir_chars = get_utf_chars(env, downloads_dir);

  configure_android_runtime(resource_root_chars, user_dir_chars,
                            native_library_dir_chars, certificates_path_chars,
                            downloads_dir_chars);

  if (resource_root_chars)
    env->ReleaseStringUTFChars(resource_root, resource_root_chars);
  if (user_dir_chars)
    env->ReleaseStringUTFChars(user_dir, user_dir_chars);
  if (native_library_dir_chars)
    env->ReleaseStringUTFChars(native_library_dir, native_library_dir_chars);
  if (certificates_path_chars)
    env->ReleaseStringUTFChars(certificates_path, certificates_path_chars);
  if (downloads_dir_chars)
    env->ReleaseStringUTFChars(downloads_dir, downloads_dir_chars);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeSetDisplayRefreshRate(
    JNIEnv *, jclass, jdouble refresh_rate) {
  set_android_display_refresh_rate(refresh_rate);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeSetFrameInUse(JNIEnv *,
                                                                 jclass,
                                                                 jboolean in_use) {
  set_android_frame_in_use(in_use == JNI_TRUE);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeTickLadybird(JNIEnv *,
                                                                jclass) {
  tick_ladybird();
}

extern "C" JNIEXPORT jlong JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeGetFrameGeneration(
    JNIEnv *, jclass, jint view_id) {
  return static_cast<jlong>(get_frame_generation(view_id));
}

extern "C" JNIEXPORT jint JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeGetSurfaceWidth(
    JNIEnv *, jclass, jint view_id) {
  return get_iosurface_width(view_id);
}

extern "C" JNIEXPORT jint JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeGetSurfaceHeight(
    JNIEnv *, jclass, jint view_id) {
  return get_iosurface_height(view_id);
}

extern "C" JNIEXPORT jobject JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeGetHardwareBuffer(
    JNIEnv *env, jclass, jint view_id) {
  void *ahb = get_android_hardware_buffer(view_id);
  if (!ahb)
    return nullptr;

#if __ANDROID_API__ >= 26
  return AHardwareBuffer_toHardwareBuffer(
      env, static_cast<AHardwareBuffer *>(ahb));
#else
  return nullptr;
#endif
}

// The system's unique id for the frame's buffer, or 0 if there is none or it cannot be had. The id lets the plugin
// draw a buffer it has drawn before from the image it already made of it.
extern "C" JNIEXPORT jlong JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeGetHardwareBufferId(
    JNIEnv *, jclass, jint view_id) {
  void *ahb = get_android_hardware_buffer(view_id);
  if (!ahb)
    return 0;
  uint64_t id = 0;
  if (AHardwareBuffer_getId(static_cast<AHardwareBuffer *>(ahb), &id) == 0)
    return static_cast<jlong>(id);
  return 0;
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeSetSurface(
    JNIEnv *env, jclass, jint view_id, jobject surface) {
  if (!surface) return;
  ANativeWindow *window = ANativeWindow_fromSurface(env, surface);
  if (!window) return;

  std::lock_guard<std::mutex> lock(g_blitters_mutex);
  auto it = g_blitters.find(view_id);
  if (it == g_blitters.end()) {
      EglBlitter* blitter = new EglBlitter();
      if (blitter->init(window)) {
          g_blitters[view_id] = blitter;
      } else {
          delete blitter;
      }
  } else {
      it->second->init(window);
  }
  ANativeWindow_release(window); // EglBlitter acquires its own ref
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeDestroySurface(
    JNIEnv *env, jclass, jint view_id) {
  std::lock_guard<std::mutex> lock(g_blitters_mutex);
  auto it = g_blitters.find(view_id);
  if (it != g_blitters.end()) {
      delete it->second;
      g_blitters.erase(it);
  }
}

extern "C" JNIEXPORT void JNICALL
Java_dev_flutterbird_ladybird_LadybirdPlugin_nativeDrawFrame(
    JNIEnv *env, jclass, jint view_id, jint width, jint height) {
  void *ahb = get_android_hardware_buffer(view_id);
  if (!ahb) return;

  std::lock_guard<std::mutex> lock(g_blitters_mutex);
  auto it = g_blitters.find(view_id);
  if (it != g_blitters.end()) {
      it->second->draw(static_cast<AHardwareBuffer*>(ahb), width, height);
  }
}