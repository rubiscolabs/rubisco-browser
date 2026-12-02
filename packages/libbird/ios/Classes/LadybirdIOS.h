// How the app and its helper extensions meet on iOS, where the engine may not
// spawn processes. LadybirdKit implements both sides; the Objective-C in ../App
// and ../Extension does the XPC.
//
// Each side makes a Mach port of its own and sends the other a send right to it.
// From there on the engine talks over those ports, as it does on macOS.

#ifndef LADYBIRD_IOS_H
#define LADYBIRD_IOS_H

#include <stdbool.h>
#include <stdint.h>

#define LADYBIRD_IOS_API __attribute__((visibility("default"))) __attribute__((used))

#ifdef __cplusplus
extern "C" {
#endif

// The app's side. Starts the helper extension of this name, such as
// "ladybird-render", hands it the arguments and the send right to the port the
// engine receives on, and waits for its process ID and the send right to its
// own port. The engine keeps its reference to engine_send_right.
typedef bool (*LadybirdStartHelper)(const char *name,
                                    const char *const *arguments,
                                    int argument_count,
                                    uint32_t engine_send_right,
                                    int32_t *helper_pid,
                                    uint32_t *helper_send_right);

// Call before the engine is initialised.
LADYBIRD_IOS_API void ladybird_ios_set_helper_starter(LadybirdStartHelper start_helper);

// The extension's side. Runs the helper of this name on a thread of its own,
// connected to the engine through engine_send_right, and gives the send right to
// the port the helper receives on. A process runs one helper, once.
LADYBIRD_IOS_API bool ladybird_ios_run_helper(const char *name,
                                              const char *const *arguments,
                                              int argument_count,
                                              uint32_t engine_send_right,
                                              uint32_t *helper_send_right);

#ifdef __cplusplus
}
#endif

#endif
