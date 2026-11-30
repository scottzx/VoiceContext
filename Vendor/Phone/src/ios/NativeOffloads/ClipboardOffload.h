//
//  ClipboardOffload.h
//  MinisApp
//
//  Native offload handler for `apple-clipboard` — read/write UIPasteboard.
//

#ifndef ClipboardOffload_h
#define ClipboardOffload_h

/// Register the apple-clipboard native handler.
#if !DISABLE_ISH_RUNTIME
void clipboard_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int clipboard_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* ClipboardOffload_h */
