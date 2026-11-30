//
//  OpenOffload.h
//  MinisApp
//
//  Native offload handler for `apple-open` — open URLs via UIApplication.
//

#ifndef OpenOffload_h
#define OpenOffload_h

/// Register the apple-open native handler.
#if !DISABLE_ISH_RUNTIME
void open_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int open_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* OpenOffload_h */
