//
//  ConfigOffload.h
//  MinisApp
//
//  Native offload handler for `minis-config` — read and change app
//  settings via the ConfigRegistry.
//

#ifndef ConfigOffload_h
#define ConfigOffload_h

/// Register the minis-config native handler.
#if !DISABLE_ISH_RUNTIME
void config_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int config_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* ConfigOffload_h */
