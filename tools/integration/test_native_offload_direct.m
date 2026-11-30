#import <Foundation/Foundation.h>
#import "NativeOffloadUtils.h"
#include <assert.h>
#include <stdio.h>

@interface WorkspacePathRouterBridge : NSObject
+ (NSString *_Nullable)resolveHostPath:(NSString *)guestPath sessionId:(NSString *_Nullable)sessionId;
@end

static NSString *gLastGuestPath = nil;
static NSString *gLastSessionId = nil;
static NSLock *gBridgeLock = nil;

@implementation WorkspacePathRouterBridge

+ (NSString *_Nullable)resolveHostPath:(NSString *)guestPath sessionId:(NSString *_Nullable)sessionId {
    [gBridgeLock lock];
    gLastGuestPath = [guestPath copy];
    gLastSessionId = [sessionId copy];
    [gBridgeLock unlock];

    if ([guestPath hasPrefix:@"/var/minis/mcp-servers"] || [guestPath hasPrefix:@"minis://mcp-servers"]) {
        return nil;
    }
    if ([guestPath hasPrefix:@"/var/minis/workspace/"]) {
        if (sessionId.length == 0) return nil;
        NSString *tail = [guestPath substringFromIndex:@"/var/minis/workspace/".length];
        return [NSString stringWithFormat:@"/tmp/mock-minis/%@/workspace/%@", sessionId, tail];
    }
    if ([guestPath hasPrefix:@"minis://shared/"]) {
        NSString *tail = [guestPath substringFromIndex:@"minis://shared/".length];
        return [NSString stringWithFormat:@"/tmp/mock-minis/shared/%@", tail];
    }
    return nil;
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        gBridgeLock = [[NSLock alloc] init];

        // 1. noff_ensure_guest_stub is a no-op under DISABLE_ISH_RUNTIME=1
        noff_ensure_guest_stub("/usr/local/bin/apple-healthkit");

        // 2. noff_current_fs_context always returns 0 under DISABLE_ISH_RUNTIME=1
        assert(noff_current_fs_context() == 0);

        // 3. Thread-local session ID set/read/clear
        assert(noff_current_session_id() == nil);
        noff_set_current_session_id(@"sess-main-1");
        assert([noff_current_session_id() isEqualToString:@"sess-main-1"]);

        // 4. Path resolution delegates to WorkspacePathRouterBridge with current thread session
        NSString *resolved = noff_resolve_host_path(@"/var/minis/workspace/report.txt");
        assert([resolved isEqualToString:@"/tmp/mock-minis/sess-main-1/workspace/report.txt"]);
        assert([gLastGuestPath isEqualToString:@"/var/minis/workspace/report.txt"]);
        assert([gLastSessionId isEqualToString:@"sess-main-1"]);

        // 5. Denied bucket returns nil (never falls back to Documents/alpine-rootfs/data)
        NSString *denied = noff_resolve_host_path(@"/var/minis/mcp-servers/servers.json");
        assert(denied == nil);
        NSString *etcPath = noff_resolve_host_path(@"/etc/passwd");
        assert(etcPath == nil);

        // 6. Sandbox idempotence guard keeps host paths untouched
        NSString *homePath = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/MinisChat/test.png"];
        NSString *same = noff_resolve_host_path(homePath);
        assert([same isEqualToString:homePath]);

        NSString *sharedContainer = @"/var/mobile/Containers/Shared/AppGroup/test/file.m4a";
        assert([noff_resolve_host_path(sharedContainer) isEqualToString:sharedContainer]);

        // 7. Concurrent thread isolation for noff_set_current_session_id
        dispatch_queue_t q = dispatch_queue_create("test.noff.concurrent", DISPATCH_QUEUE_CONCURRENT);
        dispatch_group_t g = dispatch_group_create();
        for (int i = 0; i < 8; i++) {
            dispatch_group_async(g, q, ^{
                @autoreleasepool {
                    NSString *sid = [NSString stringWithFormat:@"sess-worker-%d", i];
                    noff_set_current_session_id(sid);
                    usleep(5000);
                    NSString *got = noff_current_session_id();
                    assert([got isEqualToString:sid]);
                    NSString *p = noff_resolve_host_path(@"/var/minis/workspace/a.png");
                    NSString *expected = [NSString stringWithFormat:@"/tmp/mock-minis/%@/workspace/a.png", sid];
                    assert([p isEqualToString:expected]);
                    noff_set_current_session_id(nil);
                    assert(noff_current_session_id() == nil);
                }
            });
        }
        dispatch_group_wait(g, DISPATCH_TIME_FOREVER);

        // Main thread session remained intact throughout worker concurrency
        assert([noff_current_session_id() isEqualToString:@"sess-main-1"]);
        noff_set_current_session_id(nil);
        assert(noff_current_session_id() == nil);

        printf("NativeOffloadUtils DISABLE_ISH_RUNTIME=1 host checks passed.\n");
    }
    return 0;
}
