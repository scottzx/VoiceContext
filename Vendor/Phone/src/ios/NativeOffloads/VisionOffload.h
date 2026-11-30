//
//  VisionOffload.h
//  MinisApp
//
//  Native offload handler for `apple-vision` — Vision framework.
//

#ifndef VisionOffload_h
#define VisionOffload_h

/// Register the apple-vision native handler.
#if !DISABLE_ISH_RUNTIME
void vision_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int vision_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* VisionOffload_h */
