//
//  PhotosOffload.h
//  MinisApp
//
//  Native offload handler for `apple-photos` — PhotoKit framework.
//

#ifndef PhotosOffload_h
#define PhotosOffload_h

/// Register the apple-photos native handler.
#if !DISABLE_ISH_RUNTIME
void photos_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int photos_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* PhotosOffload_h */
