//
//  NLPOffload.h
//  MinisApp
//
//  Native offload handler for `apple-nlp` — NaturalLanguage framework.
//

#ifndef NLPOffload_h
#define NLPOffload_h

/// Register the apple-nlp native handler.
#if !DISABLE_ISH_RUNTIME
void nlp_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int nlp_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* NLPOffload_h */
