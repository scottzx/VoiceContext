//
//  SessionsOffload.h
//  MinisApp
//
//  Native offload handler for `minis-sessions-cli` — query chat sessions and messages.
//

#ifndef SessionsOffload_h
#define SessionsOffload_h

/// Register the minis-sessions-cli native handler.
#if !DISABLE_ISH_RUNTIME
void sessions_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int sessions_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* SessionsOffload_h */
