#import "NativeOffloadDirectRegistry.h"
#import "NativeOffloadUtils.h"
#import "AlarmOffload.h"
#import "BluetoothOffload.h"
#import "BrowserUseOffload.h"
#import "CalendarOffload.h"
#import "ClipboardOffload.h"
#import "ConfigOffload.h"
#import "DebugOffload.h"
#import "DeviceOffload.h"
#import "FFmpegOffload.h"
#import "HealthKitOffload.h"
#import "HomeKitOffload.h"
#import "LocationOffload.h"
#import "MapsOffload.h"
#import "MediaOffload.h"
#import "ModelUseOffload.h"
#import "NFCOffload.h"
#import "NLPOffload.h"
#import "NotificationOffload.h"
#import "OpenOffload.h"
#import "PhotosOffload.h"
#import "PlayerOffload.h"
#import "RemindersOffload.h"
#import "ScheduledOffload.h"
#import "SessionsOffload.h"
#import "SpeakOffload.h"
#import "SpeechOffload.h"
#import "VisionOffload.h"
#import "WeatherOffload.h"
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

extern int yima_extensions_offload_execute_direct_io(int argc, char **argv,
                                                     int stdin_fd, int stdout_fd, int stderr_fd);

typedef int (*NativeOffloadDirectIOHandler)(int argc, char **argv,
                                            int stdin_fd, int stdout_fd, int stderr_fd);

// Thin 5-arg adapters for the 6 handlers whose 4-arg direct signature is
// preserved for MeetingAppleNativeBridge.
static int direct_calendar_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return calendar_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

static int direct_reminders_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return reminders_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

static int direct_location_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return location_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

static int direct_maps_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return maps_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

static int direct_weather_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return weather_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

static int direct_device_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd) {
    (void)stdin_fd;
    return device_offload_execute_direct(argc, argv, stdout_fd, stderr_fd);
}

typedef struct {
    const char *name;
    NativeOffloadDirectIOHandler handler;
} NativeOffloadDirectEntry;

static const NativeOffloadDirectEntry kDirectRegistryEntries[] = {
    // apple_native (6)
    { "apple-calendar",     direct_calendar_io },
    { "apple-reminders",    direct_reminders_io },
    { "apple-location",     direct_location_io },
    { "apple-maps",         direct_maps_io },
    { "apple-weather",      direct_weather_io },
    { "apple-device",       direct_device_io },

    // apple_personal (6)
    { "apple-healthkit",    healthkit_offload_execute_direct_io },
    { "apple-homekit",      homekit_offload_execute_direct_io },
    { "apple-photos",       photos_offload_execute_direct_io },
    { "apple-alarm",        alarm_offload_execute_direct_io },
    { "apple-notification", notification_offload_execute_direct_io },
    { "apple-clipboard",    clipboard_offload_execute_direct_io },

    // apple_media_sensors (10)
    { "apple-vision",       vision_offload_execute_direct_io },
    { "apple-nlp",          nlp_offload_execute_direct_io },
    { "apple-media",        media_offload_execute_direct_io },
    { "apple-player",       player_offload_execute_direct_io },
    { "apple-speak",        speak_offload_execute_direct_io },
    { "apple-speech",       speech_offload_execute_direct_io },
    { "apple-bluetooth",    bluetooth_offload_execute_direct_io },
    { "apple-nfc",          nfc_offload_execute_direct_io },
    { "apple-open",         open_offload_execute_direct_io },
    { "ffmpeg",             ffmpeg_offload_execute_direct_io },

    // minis_platform & browser (5)
    { "minis-browser-use",  browser_use_offload_execute_direct_io },
    { "minis-config",       config_offload_execute_direct_io },
    { "minis-model-use",    model_use_offload_execute_direct_io },
    { "minis-scheduled",    scheduled_offload_execute_direct_io },
    { "minis-sessions-cli", sessions_offload_execute_direct_io },

    // yima fusion extension (1)
    { "yima-extensions",    yima_extensions_offload_execute_direct_io },

#if DEBUG
    // DEBUG-only internal diagnostics (2) — never registered in Release.
    { "minis-debug",        debug_offload_execute_direct_io },
    { "minis-hangtest",     hangtest_offload_execute_direct_io },
#endif
};

static const size_t kDirectRegistryCount =
    sizeof(kDirectRegistryEntries) / sizeof(kDirectRegistryEntries[0]);

static const size_t kDirectOutputCapBytes = 256 * 1024;
static const size_t kDirectStdinCapBytes  = 1024 * 1024;
static const NSUInteger kDirectMaxArguments = 80;

static NativeOffloadDirectIOHandler direct_lookup_handler(NSString *command) {
    if (command.length == 0) return NULL;
    const char *utf8 = command.UTF8String;
    if (!utf8) return NULL;
    for (size_t i = 0; i < kDirectRegistryCount; i++) {
        if (strcmp(kDirectRegistryEntries[i].name, utf8) == 0) {
            return kDirectRegistryEntries[i].handler;
        }
    }
    return NULL;
}

static int direct_temp_fd(const char *prefix) {
    NSString *tmpl = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"%s.XXXXXX", prefix]];
    char *path = strdup(tmpl.fileSystemRepresentation);
    if (!path) return -1;
    int fd = mkstemp(path);
    if (fd >= 0) unlink(path);
    free(path);
    return fd;
}

static int direct_stdin_fd(NSString *_Nullable stdinText) {
    if (stdinText.length == 0) return -1;
    NSData *data = [stdinText dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) return -1;
    int fd = direct_temp_fd("noff-in");
    if (fd < 0) return -1;
    size_t toWrite = MIN(data.length, kDirectStdinCapBytes);
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t written = 0;
    while (written < toWrite) {
        ssize_t n = write(fd, bytes + written, toWrite - written);
        if (n <= 0) {
            close(fd);
            return -1;
        }
        written += (size_t)n;
    }
    lseek(fd, 0, SEEK_SET);
    return fd;
}

static NSString *_Nullable direct_read_output(int fd, BOOL *truncated) {
    NSMutableData *data = [NSMutableData dataWithLength:kDirectOutputCapBytes + 1];
    lseek(fd, 0, SEEK_SET);
    ssize_t count = read(fd, data.mutableBytes, kDirectOutputCapBytes + 1);
    if (count < 0) return nil;
    *truncated = (size_t)count > kDirectOutputCapBytes;
    data.length = MIN((size_t)count, kDirectOutputCapBytes);
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        // Best-effort UTF-8 fallback when truncation splits a multibyte character.
        text = [NSString stringWithUTF8String:""];
        NSUInteger validLen = data.length;
        while (validLen > 0 && validLen + 4 > data.length) {
            validLen--;
            NSString *candidate = [[NSString alloc] initWithBytes:data.bytes
                                                           length:validLen
                                                         encoding:NSUTF8StringEncoding];
            if (candidate) {
                text = candidate;
                break;
            }
        }
    }
    return text;
}

@implementation NativeOffloadDirectRegistry

+ (NSArray<NSString *> *)supportedCommands {
    NSMutableArray<NSString *> *list = [NSMutableArray arrayWithCapacity:kDirectRegistryCount];
    for (size_t i = 0; i < kDirectRegistryCount; i++) {
        [list addObject:[NSString stringWithUTF8String:kDirectRegistryEntries[i].name]];
    }
    return [list copy];
}

+ (BOOL)supportsCommand:(NSString *)command {
    return direct_lookup_handler(command) != NULL;
}

+ (void)executeCommand:(NSString *)command
             arguments:(NSArray<NSString *> *)arguments
             stdinText:(NSString *_Nullable)stdinText
             sessionId:(NSString *_Nullable)sessionId
         shouldExecute:(BOOL (^_Nullable)(void))shouldExecute
            completion:(void (^)(NSString *output, int32_t exitCode))completion {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("Yima.NativeOffloadDirect", DISPATCH_QUEUE_CONCURRENT);
    });

    NSString *commandCopy = [command copy];
    NSArray<NSString *> *argsCopy = [arguments copy];
    NSString *stdinCopy = [stdinText copy];
    NSString *sessionCopy = [sessionId copy];

    dispatch_async(queue, ^{
        @autoreleasepool {
            NativeOffloadDirectIOHandler handler = direct_lookup_handler(commandCopy);
            if (!handler) {
                completion([NSString stringWithFormat:@"Unsupported native command: %@", commandCopy ?: @""],
                           NOFF_EXIT_INVALID_ARGS);
                return;
            }
            if (argsCopy.count > kDirectMaxArguments) {
                completion(@"Too many native command arguments; nothing executed.",
                           NOFF_EXIT_INVALID_ARGS);
                return;
            }
            if (shouldExecute && !shouldExecute()) {
                completion(@"Native command cancelled before execution; nothing executed.",
                           NOFF_EXIT_ERROR);
                return;
            }

            int outFD = direct_temp_fd("noff-out");
            int errFD = direct_temp_fd("noff-err");
            int inFD = -1;
            if (outFD < 0 || errFD < 0) {
                if (outFD >= 0) close(outFD);
                if (errFD >= 0) close(errFD);
                completion(@"Could not prepare native result storage; nothing executed.",
                           NOFF_EXIT_ERROR);
                return;
            }
            if (stdinCopy.length > 0) {
                inFD = direct_stdin_fd(stdinCopy);
                if (inFD < 0) {
                    close(outFD);
                    close(errFD);
                    completion(@"Could not prepare native stdin buffer; nothing executed.",
                               NOFF_EXIT_ERROR);
                    return;
                }
            }

            NSArray<NSString *> *tokens = [@[commandCopy] arrayByAddingObjectsFromArray:argsCopy];
            char **argv = calloc(tokens.count + 1, sizeof(char *));
            if (!argv) {
                if (inFD >= 0) close(inFD);
                close(outFD);
                close(errFD);
                completion(@"Could not allocate native arguments; nothing executed.",
                           NOFF_EXIT_ERROR);
                return;
            }
            for (NSUInteger i = 0; i < tokens.count; i++) {
                const char *utf8 = tokens[i].UTF8String;
                argv[i] = strdup(utf8 ? utf8 : "");
            }

            BOOL invoked = (!shouldExecute || shouldExecute());
            int code = NOFF_EXIT_ERROR;
            if (invoked) {
                noff_set_current_session_id(sessionCopy);
                @try {
                    code = handler((int)tokens.count, argv, inFD, outFD, errFD);
                } @finally {
                    noff_set_current_session_id(nil);
                }
            }

            for (NSUInteger i = 0; i < tokens.count; i++) {
                free(argv[i]);
            }
            free(argv);

            BOOL outTruncated = NO;
            BOOL errTruncated = NO;
            NSString *output = direct_read_output(outFD, &outTruncated);
            NSString *errorOutput = direct_read_output(errFD, &errTruncated);
            if (inFD >= 0) close(inFD);
            close(outFD);
            close(errFD);

            if (!invoked) {
                completion(@"Native command cancelled before execution; nothing executed.",
                           NOFF_EXIT_ERROR);
            } else if (!output || !errorOutput) {
                completion(@"Could not read native command output.",
                           NOFF_EXIT_ERROR);
            } else if (outTruncated || errTruncated) {
                NSString *primary = output.length > 0 ? output : errorOutput;
                completion([primary stringByAppendingString:@"\n[Output truncated at 256 KiB limit]"],
                           code);
            } else if (output.length > 0) {
                completion(output, code);
            } else if (errorOutput.length > 0) {
                completion(errorOutput, code);
            } else {
                completion(@"", code);
            }
        }
    });
}

@end
