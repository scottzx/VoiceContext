//
//  NFCOffload.h
//  MinisApp
//
//  Native offload handler for `apple-nfc` — CoreNFC tag reading and writing.
//

#ifndef NFCOffload_h
#define NFCOffload_h

/// Register the apple-nfc native handler.
#if !DISABLE_ISH_RUNTIME
void nfc_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int nfc_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* NFCOffload_h */
