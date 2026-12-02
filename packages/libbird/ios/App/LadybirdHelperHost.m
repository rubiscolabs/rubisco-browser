// The app's side of the helper extensions; see LadybirdExtensionAPI.h.

#import "LadybirdHelperHost.h"
#import "../Classes/LadybirdIOS.h"
#import "LadybirdExtensionAPI.h"
#include <mach/mach.h>

// One running helper. The extension lives for as long as its request does.
@interface LadybirdHelper : NSObject <NSXPCListenerDelegate, LadybirdHelperReady>
@property(nonatomic) id<LadybirdExtension> extension;
@property(nonatomic) NSUUID* request;
@property(nonatomic) NSXPCListener* listener;
@property(atomic) NSXPCConnection* connection;
@property(nonatomic) dispatch_semaphore_t connected;
@end

@implementation LadybirdHelper

- (BOOL)listener:(NSXPCListener*)listener shouldAcceptNewConnection:(NSXPCConnection*)connection
{
    if (self.connection)
        return NO;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LadybirdHelperReady)];
    connection.exportedObject = self;
    self.connection = connection;
    [connection resume];
    return YES;
}

- (void)ready
{
    dispatch_semaphore_signal(self.connected);
}

- (void)stop
{
    if (self.request)
        [self.extension cancelExtensionRequestWithIdentifier:self.request];
    [self.connection invalidate];
    [self.listener invalidate];
}

@end

// The last component of each helper extension's bundle identifier.
static NSDictionary<NSString*, NSString*>* extension_names(void)
{
    return @{
        @"ladybird-render" : @"LadybirdWebContent",
        @"ladybird-gpu" : @"LadybirdCompositor",
        @"ladybird-net" : @"LadybirdRequestServer",
        @"ladybird-image" : @"LadybirdImageDecoder",
    };
}

static LadybirdHelper* launch_extension(NSString* name)
{
    NSString* suffix = extension_names()[name];
    if (!suffix) {
        NSLog(@"[Ladybird][iOS] there is no extension for the helper %@", name);
        return nil;
    }
    NSString* identifier = [NSString stringWithFormat:@"%@.%@", NSBundle.mainBundle.bundleIdentifier, suffix];

    LadybirdHelper* helper = [[LadybirdHelper alloc] init];
    helper.connected = dispatch_semaphore_create(0);
    helper.listener = [NSXPCListener anonymousListener];
    helper.listener.delegate = helper;
    [helper.listener resume];

    // Off the main thread, which waits here and may be wanted by Foundation.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError* error = nil;
        Class<LadybirdExtension> extension_class = (Class<LadybirdExtension>)NSClassFromString(@"NSExtension");
        helper.extension = [extension_class extensionWithIdentifier:identifier error:&error];
        [helper.extension setRequestInterruptionBlock:^(NSUUID* request) {
            NSLog(@"[Ladybird][iOS] helper %@ was interrupted", name);
        }];
        NSExtensionItem* item = [[NSExtensionItem alloc] init];
        item.userInfo = @{ LadybirdEndpointKey : helper.listener.endpoint };
        helper.request = [helper.extension beginExtensionRequestWithInputItems:@[ item ] error:&error];
        if (!helper.request)
            NSLog(@"[Ladybird][iOS] could not start the extension %@: %@", identifier, error);
    });

    if (dispatch_semaphore_wait(helper.connected, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
        NSLog(@"[Ladybird][iOS] helper %@ never connected", name);
        [helper stop];
        return nil;
    }
    return helper;
}

// Called by the engine on the main thread, which waits for it.
static bool start_helper(char const* name, char const* const* arguments, int argument_count,
    uint32_t engine_send_right, int32_t* helper_pid, uint32_t* helper_send_right)
{
    static NSMutableDictionary<NSString*, LadybirdHelper*>* running;
    if (!running)
        running = [NSMutableDictionary dictionary];

    NSString* helper_name = @(name);
    // The engine only starts one again once the last has gone.
    [running[helper_name] stop];
    [running removeObjectForKey:helper_name];

    LadybirdHelper* helper = launch_extension(helper_name);
    if (!helper)
        return false;

    xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
    xpc_object_t array = xpc_array_create(NULL, 0);
    for (int i = 0; i < argument_count; ++i)
        xpc_array_set_string(array, XPC_ARRAY_APPEND, arguments[i]);
    xpc_dictionary_set_value(message, "arguments", array);
    xpc_dictionary_set_mach_send(message, "port", engine_send_right);

    xpc_object_t reply = xpc_connection_send_message_with_reply_sync([helper.connection _xpcConnection], message);
    mach_port_t port = MACH_PORT_NULL;
    if (xpc_get_type(reply) == XPC_TYPE_DICTIONARY)
        port = xpc_dictionary_copy_mach_send(reply, "port");
    if (port == MACH_PORT_NULL) {
        NSLog(@"[Ladybird][iOS] helper %@ did not answer with its port: %@", helper_name, reply);
        [helper stop];
        return false;
    }

    *helper_pid = (int32_t)xpc_dictionary_get_int64(reply, "pid");
    *helper_send_right = port;
    running[helper_name] = helper;
    return true;
}

void ladybird_install_helper_host(void)
{
    ladybird_ios_set_helper_starter(start_helper);
}
