//
//  ModelUseOffload.h
//  MinisApp
//
//  Native offload handler for `minis-model-use`.
//  Lists, searches, and invokes LLM models from the terminal.
//

#ifndef ModelUseOffload_h
#define ModelUseOffload_h

#if !DISABLE_ISH_RUNTIME
void model_use_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int model_use_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* ModelUseOffload_h */
