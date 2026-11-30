//
//  BluetoothOffload.h
//  MinisApp
//
//  Native offload handler for `apple-bluetooth` — CoreBluetooth BLE operations.
//

#ifndef BluetoothOffload_h
#define BluetoothOffload_h

/// Register the apple-bluetooth native handler.
#if !DISABLE_ISH_RUNTIME
void bluetooth_offload_register(void);
#endif

/// Invoke the native handler directly in-process without an iSH guest task.
int bluetooth_offload_execute_direct_io(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#endif /* BluetoothOffload_h */
