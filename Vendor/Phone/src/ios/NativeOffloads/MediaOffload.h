//
//  MediaOffload.h
//  MinisApp
//
//  Native offload handler for `apple-media` — MediaPlayer framework.
//

#ifndef MediaOffload_h
#define MediaOffload_h

/// Register the apple-media native handler.
#if !DISABLE_ISH_RUNTIME
void media_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int media_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* MediaOffload_h */
