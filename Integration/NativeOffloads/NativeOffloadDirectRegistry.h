#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Unified in-process direct execution registry for all NativeOffload handlers.
/// Executes native capabilities directly without iSH kernel/shell, binding
/// per-thread calling session context (`noff_set_current_session_id`) and
/// bounding captured stdout/stderr to 256 KiB.
@interface NativeOffloadDirectRegistry : NSObject

/// All command names registered in the current build configuration.
/// `minis-debug` and `minis-hangtest` are registered only in DEBUG builds.
+ (NSArray<NSString *> *)supportedCommands;

/// YES when `command` is registered for direct execution.
+ (BOOL)supportsCommand:(NSString *)command;

/// Execute a registered native offload command directly on a background queue.
+ (void)executeCommand:(NSString *)command
             arguments:(NSArray<NSString *> *)arguments
             stdinText:(NSString *_Nullable)stdinText
             sessionId:(NSString *_Nullable)sessionId
         shouldExecute:(BOOL (^_Nullable)(void))shouldExecute
            completion:(void (^)(NSString *output, int32_t exitCode))completion;

@end

NS_ASSUME_NONNULL_END
