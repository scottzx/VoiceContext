//
//  HomeKitOffload.h
//  MinisApp
//
//  Native offload handler for `apple-homekit` — HomeKit.
//

#ifndef HomeKitOffload_h
#define HomeKitOffload_h

/// Register the apple-homekit native handler.
#if !DISABLE_ISH_RUNTIME
void homekit_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int homekit_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* HomeKitOffload_h */
