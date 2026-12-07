# Keep SDL Java API used by native JNI registration in engine startup.
# Without these rules, release minification can strip/rename methods and
# trigger ClassNotFoundException/UnsatisfiedLinkError at runtime.
-keep class org.libsdl.app.** { *; }

# Called by name from the plugin's native library, which nothing in Java calls.
-keepclassmembers class dev.flutterbird.ladybird.LadybirdPlugin {
    private static void onArrivedEventsHandled();
}
