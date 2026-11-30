//
//  SpeakOffload.h
//  MinisApp
//
//  Native offload handler for `apple-speak` — AVSpeechSynthesizer.
//

#ifndef SpeakOffload_h
#define SpeakOffload_h

/// Register the apple-speak native handler.
#if !DISABLE_ISH_RUNTIME
void speak_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int speak_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* SpeakOffload_h */
