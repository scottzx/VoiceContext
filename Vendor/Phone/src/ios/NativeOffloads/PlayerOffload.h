//
//  PlayerOffload.h
//  MinisApp
//
//  Native offload handler for `apple-player` — AVPlayer media playback.
//

#ifndef PlayerOffload_h
#define PlayerOffload_h

/// Register the apple-player native handler.
#if !DISABLE_ISH_RUNTIME
void player_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int player_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* PlayerOffload_h */
