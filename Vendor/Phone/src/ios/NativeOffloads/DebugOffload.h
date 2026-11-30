//
//  DebugOffload.h
//  MinisApp
//
//  Native offload handler for `minis-debug`. RPC-backed subcommands are
//  Debug-build-only (they route through DebugLocalDispatch, compiled out in
//  Release). The `logs` subcommand reads the app's own runtime log in-process
//  and is available in ALL builds (T-ios-minis-debug-logs-oslogstore), so the
//  handler is registered unconditionally.
//

#ifndef DebugOffload_h
#define DebugOffload_h

#if !DISABLE_ISH_RUNTIME
/// Register the minis-debug native handler. Registered in every build so the
/// Release-safe `logs` subcommand is reachable; RPC subcommands self-report as
/// DEBUG-only at dispatch time.
void debug_offload_register(void);
#endif

/// Invoke the minis-debug native handler directly in-process without an iSH guest task.
int debug_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#if DEBUG
/// Invoke the DEBUG-only minis-hangtest handler directly in-process.
int hangtest_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);
#endif

#endif /* DebugOffload_h */
