// Public interface of CodexCore.framework: the real Codex app-server, inside the app's process.
#pragma once
#include <stddef.h>

#pragma clang assume_nonnull begin

/// Makes the command-line programs known. `command_list` is a property list as ios_system reads it. Call once, early.
void codexdev_prepare_shell(const char *command_list);

/// The bearer token the model provider sends. Takes effect with the next request; commands never see it.
void codexdev_set_access_token(const char *_Nullable token);

/// Starts the app-server. `descriptor` receives a socket that speaks its stdio protocol: one JSON message per line.
/// Close or shut down the socket to end the server; `ended` runs on the server's thread. Returns 0 or an errno value.
int codexdev_start(const char *const _Nullable *_Nonnull environment, const char *const _Nullable *_Nonnull overrides,
                   const char *log_path, int *descriptor, void (^ended)(int status));

/// Runs one command in its own ios_system session, as Codex's own tool calls do. Commands run one at a time.
/// `argv[0]` is a command name, such as dash. Descriptors are duplicated.
int codex_ios_tool_start(const char *cwd, const char *const _Nullable *_Nonnull argv, const char *const _Nullable *_Nonnull env,
                         int input, int output, int diagnostic, void *_Nullable *_Nonnull handle);
int codex_ios_tool_cancel(void *handle);
int codex_ios_tool_wait(void *handle, int *status);
int codex_ios_tool_release(void *_Nullable *_Nonnull handle);

#pragma clang assume_nonnull end
