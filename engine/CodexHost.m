// Host side of the embedded Codex app-server.
//
// The tool runner below (from "Tool calls own a fresh ios_system session") is taken from a-Shell's
// Codex port, https://github.com/holzschu/a-shell/blob/65fd19ed689262ebae83abc4cfe86492a6d2c590/codex/command.m
// Copyright (c) 2019, Nicolas Holzschuch, and a-Shell contributors. BSD-3-Clause, see licenses/a-Shell.txt.
// Everything else: CodexDEV, GPL-3.0-or-later.
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#import <Foundation/Foundation.h>
#include "ios_system.h"
#include "CodexCore.h"

extern int codexdev_embedded_app_server(const char *const *overrides);

static char **copy_tool_strings(const char *const *values);
static void free_tool_strings(char **values);

static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static char **host_environment;           // replaced only while no server runs
static _Atomic(const char *) access_token;
static int server_socket = -1, log_descriptor = -1;
static bool server_running;

// MARK: What the patched Codex sources ask the host for

int codexdev_stdio(int index) { (void)index; return server_socket; }
int codex_ios_command_stderr(void) { return log_descriptor; }
int codex_ios_terminal_isatty(int fd) { (void)fd; return 0; }
ssize_t codex_ios_read_stdin(void *bytes, size_t length) { (void)bytes; (void)length; return 0; }

// Commands get this list. The access token is deliberately not in it: only the
// model provider's lookup by name, below, can see it.
const char *const *codex_ios_command_environment(void) { return (const char *const *)host_environment; }

const char *codex_ios_command_getenv(const char *name) {
    if (!strcmp(name, "ACCESS_TOKEN")) return atomic_load(&access_token);
    size_t length = strlen(name);
    for (size_t i = 0; host_environment && host_environment[i]; i++) {
        const char *entry = host_environment[i];
        if (!strncmp(entry, name, length) && entry[length] == '=') return entry + length + 1;
    }
    return NULL;
}

// MARK: Public interface

void codexdev_prepare_shell(const char *command_list) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sideLoading = false; // look for the command names in the app's own bin folder
        joinMainThread = true;
        initializeEnvironment();
        NSError *error = addCommandList(@(command_list));
        if (error) NSLog(@"CodexDEV: command list: %@", error);
    });
}

void codexdev_set_access_token(const char *token) {
    // A request may still be reading the previous value, so it is kept. One small string an hour.
    atomic_store(&access_token, token && *token ? strdup(token) : NULL);
}

int codexdev_start(const char *const *environment, const char *const *overrides, const char *log_path,
                   int *descriptor, void (^ended)(int status)) {
    pthread_mutex_lock(&state_lock);
    if (server_running) { pthread_mutex_unlock(&state_lock); return EBUSY; }
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) { int e = errno; pthread_mutex_unlock(&state_lock); return e; }
    int size = 1 << 20, on = 1;
    for (int i = 0; i < 2; i++) {
        setsockopt(pair[i], SOL_SOCKET, SO_SNDBUF, &size, sizeof(size));
        setsockopt(pair[i], SOL_SOCKET, SO_RCVBUF, &size, sizeof(size));
        setsockopt(pair[i], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    }
    int log = open(log_path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (log < 0) { int e = errno; close(pair[0]); close(pair[1]); pthread_mutex_unlock(&state_lock); return e; }
    if (host_environment) free_tool_strings(host_environment);
    host_environment = copy_tool_strings(environment);
    char **arguments = copy_tool_strings(overrides);
    server_socket = pair[1];
    log_descriptor = log;
    server_running = true;
    *descriptor = pair[0];
    pthread_mutex_unlock(&state_lock);

    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        int status = codexdev_embedded_app_server((const char *const *)arguments);
        pthread_mutex_lock(&state_lock);
        close(server_socket);
        close(log_descriptor);
        server_socket = log_descriptor = -1;
        server_running = false;
        pthread_mutex_unlock(&state_lock);
        free_tool_strings(arguments);
        ended(status);
    }];
    thread.name = @"codex-app-server";
    thread.stackSize = 16 * 1024 * 1024;
    thread.qualityOfService = NSQualityOfServiceUserInitiated;
    [thread start];
    return 0;
}

// Tool calls own a fresh ios_system session. They must not reuse the caller's terminal session.
extern int ios_execve(const char *, char *const [], char *[]);
extern int ios_pidStatus(pid_t);
extern int ashell_register_owned_streams(FILE *, FILE *, FILE *, void **);
extern void ashell_wait_owned_streams(void *);
extern int ashell_cancel_owned_streams(void *);
extern void ashell_unregister_owned_streams(void **);
static pthread_mutex_t tool_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t tool_idle = PTHREAD_COND_INITIALIZER;
static int tool_active;

struct tool_call {
    char *cwd;
    char **argv, **env;
    int descriptors[3];
    int status, error, joining, joined;
    _Atomic int cancelled;
    pthread_t thread;
    pthread_mutex_t lock;
    void *registration;
};

static void *execute_tool(void *context) {
    struct tool_call *call = context;
    sigset_t blocked;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGPIPE);
    call->error = pthread_sigmask(SIG_BLOCK, &blocked, NULL);
    if (call->error) return NULL;
    @autoreleasepool {
        // ios_system sessions and native commands change the process cwd and handlers.
        // Serialize only tool calls; Codex itself already owns the app command boundary.
        pthread_mutex_lock(&tool_lock);
        while (tool_active && !atomic_load(&call->cancelled))
            pthread_cond_wait(&tool_idle, &tool_lock);
        int acquired = !atomic_load(&call->cancelled);
        if (acquired) tool_active = 1;
        pthread_mutex_unlock(&tool_lock);
        int previous_directory = acquired ? open(".", O_RDONLY) : -1;
        FILE *streams[3] = {NULL, NULL, NULL};
        void *registration = NULL;
        char key[64];
        snprintf(key, sizeof(key), "codex-tool-%s", NSUUID.UUID.UUIDString.UTF8String);
        struct sigaction handlers[NSIG];
        unsigned char saved_handlers[NSIG] = {0};
        int session_started = 0;
        if (!acquired) { call->status = 130; goto finished; }
        if (previous_directory < 0) { call->error = errno; goto finished; }
        for (int i = 0; i < 3; i++) {
            streams[i] = fdopen(call->descriptors[i], i == 0 ? "rb" : "wb");
            if (!streams[i]) { call->error = errno; goto finished; }
            call->descriptors[i] = -1; // FILE now owns this duplicated descriptor.
        }
        call->error = ashell_register_owned_streams(streams[0], streams[1], streams[2], &registration);
        if (call->error) goto finished;
        pthread_mutex_lock(&call->lock);
        call->registration = registration;
        if (atomic_load(&call->cancelled))
            call->error = ashell_cancel_owned_streams(registration);
        pthread_mutex_unlock(&call->lock);
        if (call->error) goto finished;
        for (int number = 1; number < NSIG; number++) {
            if (number == SIGKILL || number == SIGSTOP) continue;
            saved_handlers[number] = sigaction(number, NULL, &handlers[number]) == 0;
        }
        ios_switchSession(key);
        session_started = 1;
        ios_setContext(key);
        ios_setStreams(streams[0], streams[1], streams[2]);
        ios_settty(isatty(fileno(streams[0])) ? streams[0] : NULL);
        ios_useNativeTTY(true);
        thread_stdin = streams[0];
        thread_stdout = streams[1];
        thread_stderr = streams[2];
        thread_context = key;
        ios_setDirectoryURL([NSURL fileURLWithPath:@(call->cwd) isDirectory:YES]);
        struct stat wanted, actual;
        if (stat(call->cwd, &wanted) || stat(".", &actual)) {
            call->error = errno;
            goto finished;
        }
        if (!S_ISDIR(wanted.st_mode) || wanted.st_dev != actual.st_dev || wanted.st_ino != actual.st_ino) {
            call->error = EACCES;
            goto finished;
        }
        // ios_fork allocates the child's private environment and holds pid_mtx until
        // command registration. Never return between allocation and ios_execve.
        pid_t pid = ios_fork();
        ios_execve(call->argv[0], call->argv, call->env);
        ios_waitpid(pid);
        ashell_wait_owned_streams(registration);
        // Not ios_getCommandStatus(): in a pipeline a late command could still write that one.
        call->status = atomic_load(&call->cancelled) ? 130 : ios_pidStatus(pid);
        ios_releaseThreadId(pid);
finished:
        pthread_mutex_lock(&call->lock);
        call->registration = NULL;
        pthread_mutex_unlock(&call->lock);
        ashell_unregister_owned_streams(&registration);
        for (int i = 0; i < 3; i++) {
            if (streams[i] && fclose(streams[i]) && !call->error) call->error = errno;
            if (call->descriptors[i] >= 0) {
                close(call->descriptors[i]);
                call->descriptors[i] = -1;
            }
        }
        if (previous_directory >= 0) {
            if (fchdir(previous_directory) && !call->error) call->error = errno;
            close(previous_directory);
        }
        if (session_started) ios_closeSession(key);
        for (int number = 1; number < NSIG; number++) {
            if (saved_handlers[number] && sigaction(number, &handlers[number], NULL) && !call->error)
                call->error = errno;
        }
        if (acquired) {
            pthread_mutex_lock(&tool_lock);
            tool_active = 0;
            pthread_cond_broadcast(&tool_idle);
            pthread_mutex_unlock(&tool_lock);
        }
    }
    return NULL;
}

static void free_tool_strings(char **values) {
    if (!values) return;
    for (size_t i = 0; values[i]; i++) free(values[i]);
    free(values);
}

static char **copy_tool_strings(const char *const *values) {
    size_t count = 0;
    while (values[count]) count++;
    char **copy = calloc(count + 1, sizeof(*copy));
    if (!copy) return NULL;
    for (size_t i = 0; i < count; i++) {
        copy[i] = strdup(values[i]);
        if (!copy[i]) { free_tool_strings(copy); return NULL; }
    }
    return copy;
}

static void free_tool(struct tool_call *call) {
    for (int i = 0; i < 3; i++) if (call->descriptors[i] >= 0) close(call->descriptors[i]);
    free(call->cwd);
    free_tool_strings(call->argv);
    free_tool_strings(call->env);
    pthread_mutex_destroy(&call->lock);
    free(call);
}

// The caller owns one live handle. Start copies all inputs and duplicates descriptors.
// Cancel and wait may overlap; release requires all accessors to have returned.
int codex_ios_tool_start(const char *cwd, const char *const argv[], const char *const env[],
                         int input, int output, int diagnostic, void **handle) {
    if (!cwd || !argv || !argv[0] || !*argv[0] || !env || !handle || *handle) return EINVAL;
    struct tool_call *call = calloc(1, sizeof(*call));
    if (!call) return ENOMEM;
    for (int i = 0; i < 3; i++) call->descriptors[i] = -1;
    atomic_init(&call->cancelled, 0);
    call->status = 1;
    int error = pthread_mutex_init(&call->lock, NULL);
    if (error) { free(call); return error; }
    call->cwd = strdup(cwd);
    call->argv = copy_tool_strings(argv);
    call->env = copy_tool_strings(env);
    if (!call->cwd || !call->argv || !call->env) { free_tool(call); return ENOMEM; }
    int descriptors[] = {input, output, diagnostic};
    for (int i = 0; i < 3; i++) {
        call->descriptors[i] = dup(descriptors[i]);
        if (call->descriptors[i] < 0) { error = errno; free_tool(call); return error; }
    }
    error = pthread_create(&call->thread, NULL, execute_tool, call);
    if (error) { free_tool(call); return error; }
    *handle = call;
    return 0;
}

int codex_ios_tool_cancel(void *handle) {
    if (!handle) return EINVAL;
    struct tool_call *call = handle;
    pthread_mutex_lock(&call->lock);
    atomic_store(&call->cancelled, 1);
    int error = call->registration ? ashell_cancel_owned_streams(call->registration) : 0;
    pthread_mutex_unlock(&call->lock);
    // Wake a queued job without cancelling the runner or another job's command tree.
    pthread_mutex_lock(&tool_lock);
    pthread_cond_broadcast(&tool_idle);
    pthread_mutex_unlock(&tool_lock);
    return error;
}

int codex_ios_tool_wait(void *handle, int *status) {
    if (!handle || !status) return EINVAL;
    struct tool_call *call = handle;
    pthread_mutex_lock(&call->lock);
    if (call->joining || call->joined) { pthread_mutex_unlock(&call->lock); return EALREADY; }
    call->joining = 1;
    pthread_mutex_unlock(&call->lock);
    int error = pthread_join(call->thread, NULL);
    pthread_mutex_lock(&call->lock);
    call->joining = 0;
    call->joined = !error;
    pthread_mutex_unlock(&call->lock);
    if (error) return error;
    *status = call->status;
    return call->error;
}

int codex_ios_tool_release(void **handle) {
    if (!handle || !*handle) return EINVAL;
    struct tool_call *call = *handle;
    pthread_mutex_lock(&call->lock);
    int joined = call->joined;
    pthread_mutex_unlock(&call->lock);
    if (!joined) return EBUSY;
    free_tool(call);
    *handle = NULL;
    return 0;
}
