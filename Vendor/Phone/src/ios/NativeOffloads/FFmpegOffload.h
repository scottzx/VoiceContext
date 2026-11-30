//
//  FFmpegOffload.h
//  MinisApp
//
//  Bridges FFmpeg.framework's ffmpeg_main() to iSH native offload,
//  so `ffmpeg` commands in the iSH shell execute natively via the
//  linked FFmpeg library with real-time stdio forwarding.
//

#ifndef FFmpegOffload_h
#define FFmpegOffload_h

#if !DISABLE_ISH_RUNTIME
/// Register the ffmpeg native handler with iSH's native offload system.
/// Call once after the kernel has booted (e.g. in ISHKernel.bootWithRootPath:).
/// Guest execve("/usr/bin/ffmpeg", ...) will be routed to FFmpeg.framework.
void ffmpeg_offload_register(void);
#endif

/// Invoke the ffmpeg native handler directly in-process without an iSH guest task.
int ffmpeg_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* FFmpegOffload_h */
