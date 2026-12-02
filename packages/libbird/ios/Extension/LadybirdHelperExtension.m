// What every helper extension does: connect to the app, take the one message it
// sends, run the helper this extension is for, and answer with the port that
// helper receives on. See ../App/LadybirdExtensionAPI.h.
//
// Every extension target compiles this file. Which helper it runs is the
// LadybirdHelperName of its Info.plist.

#import "../App/LadybirdExtensionAPI.h"
#import "../Classes/LadybirdIOS.h"
#import <objc/runtime.h>
#include <unistd.h>

// For what goes wrong before the helper is running, and keeping its own output:
// tmp/ladybird-extension.log in the extension's container.
static void note(NSString* line)
{
    NSLog(@"[Ladybird][iOS] %@", line);
    NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ladybird-extension.log"];
    FILE* log = fopen(path.fileSystemRepresentation, "a");
    if (!log)
        return;
    fprintf(log, "%d: %s\n", getpid(), line.UTF8String);
    fclose(log);
}

static void answer(xpc_object_t message)
{
    if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) {
        note([NSString stringWithFormat:@"the connection to the app ended: %@", message]);
        return;
    }
    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (!reply)
        return;

    NSString* name = [NSBundle.mainBundle objectForInfoDictionaryKey:@"LadybirdHelperName"];
    xpc_object_t array = xpc_dictionary_get_value(message, "arguments");
    size_t count = array ? xpc_array_get_count(array) : 0;
    char const* arguments[count + 1];
    for (size_t i = 0; i < count; ++i)
        arguments[i] = xpc_array_get_string(array, i);

    uint32_t helper_right = 0;
    bool started = ladybird_ios_run_helper(name.UTF8String, arguments, (int)count,
        xpc_dictionary_copy_mach_send(message, "port"), &helper_right);

    xpc_dictionary_set_int64(reply, "pid", getpid());
    if (started)
        xpc_dictionary_set_mach_send(reply, "port", helper_right);
    else
        note([NSString stringWithFormat:@"%@ could not run in this process", name]);
    xpc_connection_send_message(xpc_dictionary_get_remote_connection(message), reply);
}

@interface LadybirdHelperMain : NSObject <NSExtensionRequestHandling>
@end

@implementation LadybirdHelperMain

// What an extension is handed may not hold a listener's endpoint, which is how
// the app tells it where to connect. Allow that one class.
+ (void)load
{
    SEL selector = NSSelectorFromString(@"_validateAllowedClass:forKey:allowingInvocations:");
    Method method = class_getInstanceMethod(NSClassFromString(@"NSXPCDecoder"), selector);
    if (!method) {
        note(@"NSXPCDecoder no longer checks classes as it did");
        return;
    }
    void (*original)(id, SEL, Class, NSString*, BOOL) = (void*)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(id decoder, Class allowed, NSString* key, BOOL invocations) {
        if (allowed != NSXPCListenerEndpoint.class)
            original(decoder, selector, allowed, key, invocations);
    }));
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext*)context
{
    // Held for as long as the process, which runs one helper.
    static NSXPCConnection* connection;
    if (connection) {
        note(@"asked to start a second time");
        return;
    }

    NSExtensionItem* item = context.inputItems.firstObject;
    NSXPCListenerEndpoint* endpoint = item.userInfo[LadybirdEndpointKey];
    if (![endpoint isKindOfClass:NSXPCListenerEndpoint.class]) {
        note([NSString stringWithFormat:@"started with nowhere to connect to: %@", item.userInfo]);
        return;
    }

    connection = [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LadybirdHelperReady)];
    [connection resume];

    xpc_connection_set_event_handler([connection _xpcConnection], ^(xpc_object_t message) {
        answer(message);
    });
    [(id<LadybirdHelperReady>)[connection remoteObjectProxy] ready];
}

@end
