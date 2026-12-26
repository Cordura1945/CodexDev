// Public interface of GitCore.framework: Git on libgit2, for the app's Git view and as the shell's `git`.
#pragma once
#pragma clang assume_nonnull begin
/// The folder that holds .gitconfig. Call once, early.
void codexdev_git_prepare(const char *home);
/// One operation on the repository at `folder`. JSON in, JSON out: {"ok": …} or {"error": "…"}. Free the result.
char *codexdev_git_call(const char *folder, const char *request);
void codexdev_git_free(char *_Nullable result);
/// [{"host","user","token","commands"}], replacing all earlier ones; kept in memory only.
void codexdev_git_set_credentials(const char *json);
#pragma clang assume_nonnull end
