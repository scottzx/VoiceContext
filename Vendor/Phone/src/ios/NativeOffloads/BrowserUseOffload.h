//
//  BrowserUseOffload.h
//  MinisApp
//

#ifndef BrowserUseOffload_h
#define BrowserUseOffload_h

/// Register the minis-browser-use native handler.
#if !DISABLE_ISH_RUNTIME
void browser_use_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int browser_use_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* BrowserUseOffload_h */
