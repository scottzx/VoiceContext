//
//  ScheduledOffload.h
//  MinisApp
//
//  Native offload handler for `minis-scheduled` (T-p2-minis-scheduled).
//

#import <Foundation/Foundation.h>

#if !DISABLE_ISH_RUNTIME
void scheduled_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int scheduled_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);
