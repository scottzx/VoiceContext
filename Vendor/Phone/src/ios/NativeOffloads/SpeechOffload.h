//
//  SpeechOffload.h
//  MinisApp
//
//  Native offload handler for `apple-speech` — SFSpeechRecognizer.
//

#ifndef SpeechOffload_h
#define SpeechOffload_h

/// Register the apple-speech native handler.
#if !DISABLE_ISH_RUNTIME
void speech_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int speech_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* SpeechOffload_h */
