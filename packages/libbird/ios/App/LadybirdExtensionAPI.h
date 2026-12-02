// What the app and its helper extensions use to meet, none of it public API.
//
// ExtensionFoundation's extensions are given a few tens of megabytes, far too
// little for a renderer or a GPU process. An old-style NSExtension app extension
// declared as an AR viewer, with an app's process type, is given as much as an
// app (see Extension/Info.plist). The technique is that of Reynard Browser and
// LiveContainer. It rules out the App Store, and an iOS update may break it.

#import <Foundation/Foundation.h>
#include <xpc/xpc.h>

// Where the app puts the listener a helper is to connect to.
static NSString* const LadybirdEndpointKey = @"LadybirdEndpoint";

// A helper's first and only NSXPC message. All that follows is plain XPC on the
// same connection, which can carry Mach ports.
@protocol LadybirdHelperReady
- (void)ready;
@end

@interface NSXPCConnection (LadybirdPrivate)
- (xpc_connection_t)_xpcConnection;
@end

// What Foundation starts an app extension with.
@protocol LadybirdExtension <NSObject>
+ (id<LadybirdExtension>)extensionWithIdentifier:(NSString*)identifier error:(NSError**)error;
- (NSUUID*)beginExtensionRequestWithInputItems:(NSArray*)items error:(NSError**)error;
- (void)cancelExtensionRequestWithIdentifier:(NSUUID*)identifier;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID* identifier))block;
@end
