//
//  NotificationOffload.h
//  MinisApp
//
//  Native offload handler for `apple-notification` — UNUserNotificationCenter.
//

#ifndef NotificationOffload_h
#define NotificationOffload_h

/// Register the apple-notification native handler.
#if !DISABLE_ISH_RUNTIME
void notification_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int notification_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* NotificationOffload_h */
