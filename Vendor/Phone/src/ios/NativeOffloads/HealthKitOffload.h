//
//  HealthKitOffload.h
//  MinisApp
//
//  Native offload handler for `apple-healthkit` — HealthKit queries.
//

#ifndef HealthKitOffload_h
#define HealthKitOffload_h

/// Register the apple-healthkit native handler.
#if !DISABLE_ISH_RUNTIME
void healthkit_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int healthkit_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* HealthKitOffload_h */
