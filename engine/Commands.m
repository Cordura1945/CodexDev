// Command-line programs that ios_system's frameworks lack, written for CodexDEV (GPL-3.0-or-later).
// Each runs on a thread of the app: output goes to thread_stdout, never to the process's stdout, and nothing calls exit().
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>
#include "ios_system.h"

extern int ios_execv(const char *, char *const[]);
extern int ios_pidStatus(pid_t);
extern void ios_storeCommandStatus(int);

static NSString *text(const char *s) { return s ? ([NSString stringWithUTF8String:s] ?: @"") : @""; }
static NSString *cwd_path(NSString *path) {
    if (path.isAbsolutePath) return path;
    char here[PATH_MAX];
    return getcwd(here, sizeof(here)) ? [text(here) stringByAppendingPathComponent:path] : path;
}
static NSData *read_all(FILE *in) {
    NSMutableData *data = [NSMutableData data];
    char buffer[16384];
    size_t n;
    while ((n = fread(buffer, 1, sizeof(buffer), in)) > 0) [data appendBytes:buffer length:n];
    return data;
}
static NSData *input(const char *path) { return path && strcmp(path, "-") ? [NSData dataWithContentsOfFile:cwd_path(text(path))] : read_all(thread_stdin); }

// MARK: bash and zsh: scripts run in dash, the shell the app has

int codexdev_bash_main(int argc, char **argv) {
    char **args = calloc((size_t)argc + 1, sizeof(char *));
    int n = 0;
    args[n++] = "dash";
    int i = 1;
    for (; i < argc && (argv[i][0] == '-' || argv[i][0] == '+'); i++) {
        if (!strcmp(argv[i], "--version")) { fprintf(thread_stdout, "dash (CodexDEV): %s is not included\n", argv[0]); free(args); return 0; }
        if (!strncmp(argv[i], "--", 2)) { if (!argv[i][2]) { i++; break; } continue; }
        if (!strcmp(argv[i], "-o") || !strcmp(argv[i], "+o")) {
            if (i + 1 < argc && strcmp(argv[i + 1], "pipefail")) { args[n++] = argv[i]; args[n++] = argv[i + 1]; }
            i++;
            continue;
        }
        char flags[64] = {argv[i][0], 0};
        size_t used = 1;
        for (const char *c = argv[i] + 1; *c && used < sizeof(flags) - 1; c++)
            if (*c != 'l' && *c != 'i') flags[used++] = *c;
        if (used > 1) args[n++] = strdup(flags); // a few bytes, freed with nothing: the shell may still hold them
        if (strchr(argv[i], 'c')) { i++; break; }
    }
    for (; i < argc; i++) args[n++] = argv[i];
    pid_t pid = ios_fork(); // copies this command's environment
    ios_execv("dash", args);
    ios_waitpid(pid);
    int status = ios_pidStatus(pid);
    ios_releaseThreadId(pid);
    free(args);
    return status;
}

// MARK: tr

static void close_library(void *library) { dlclose(library); }

// The packaged tr leaves a translation with pthread_exit(0), which records no status, so the shell would see 130
// ("cancelled"). Success is recorded in advance; an error or a cancellation overwrites it.
int codexdev_tr_main(int argc, char **argv) {
    void *library = dlopen([NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"text.framework/text"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    int (*tr)(int, char **) = library ? (int (*)(int, char **))dlsym(library, "tr_main") : NULL;
    if (!tr) { fprintf(thread_stderr, "tr: %s\n", dlerror() ?: "not available"); if (library) dlclose(library); return 127; }
    int status = 0;
    pthread_cleanup_push(close_library, library); // also runs on pthread_exit; tr's variables start fresh next time
    ios_storeCommandStatus(0);
    status = tr(argc, argv);
    pthread_cleanup_pop(1);
    return status;
}

// MARK: Small text tools

static int fail(const char *name, const char *what) {
    fprintf(thread_stderr, "%s: %s: %s\n", name, what, strerror(errno ?: EINVAL));
    return 1;
}

static bool in_ranges(NSString *list, NSUInteger n) {
    for (NSString *part in [list componentsSeparatedByString:@","]) {
        NSRange dash = [part rangeOfString:@"-"];
        if (dash.location == NSNotFound) { if ((NSUInteger)part.integerValue == n) return true; continue; }
        NSUInteger low = dash.location ? (NSUInteger)[part substringToIndex:dash.location].integerValue : 1;
        NSString *high = [part substringFromIndex:dash.location + 1];
        if (n >= low && (!high.length || n <= (NSUInteger)high.integerValue)) return true;
    }
    return false;
}

static NSArray<NSString *> *lines_of(NSData *data) {
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    NSMutableArray *lines = [[s componentsSeparatedByString:@"\n"] mutableCopy];
    if ([lines.lastObject length] == 0) [lines removeLastObject];
    return lines;
}

static int cut_command(int argc, char **argv) {
    NSString *fields = nil, *chars = nil, *delimiter = @"\t";
    bool only = false;
    NSMutableArray *files = [NSMutableArray array];
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (a[0] == '-' && a[1] && strchr("fdcb", a[1])) {
            const char *value = a[2] ? a + 2 : (++i < argc ? argv[i] : "");
            if (a[1] == 'f') fields = text(value); else if (a[1] == 'd') delimiter = text(value); else chars = text(value);
        } else if (!strcmp(a, "-s")) only = true;
        else [files addObject:text(a)];
    }
    if (!fields && !chars) { fputs("usage: cut -f list [-d delim] [-s] | -c list [file ...]\n", thread_stderr); return 1; }
    if (!files.count) [files addObject:@"-"];
    for (NSString *file in files) {
        NSData *data = input(file.UTF8String);
        if (!data) return fail("cut", file.UTF8String);
        for (NSString *line in lines_of(data)) {
            NSMutableArray *out = [NSMutableArray array];
            if (chars) {
                __block NSUInteger n = 0;
                [line enumerateSubstringsInRange:NSMakeRange(0, line.length) options:NSStringEnumerationByComposedCharacterSequences
                                      usingBlock:^(NSString *s, NSRange r, NSRange e, BOOL *stop) { if (in_ranges(chars, ++n)) [out addObject:s]; }];
                fprintf(thread_stdout, "%s\n", [out componentsJoinedByString:@""].UTF8String);
                continue;
            }
            NSArray *parts = [line componentsSeparatedByString:delimiter];
            if (parts.count == 1) { if (!only) fprintf(thread_stdout, "%s\n", line.UTF8String); continue; }
            for (NSUInteger n = 0; n < parts.count; n++) if (in_ranges(fields, n + 1)) [out addObject:parts[n]];
            fprintf(thread_stdout, "%s\n", [out componentsJoinedByString:delimiter].UTF8String);
        }
    }
    return 0;
}

static int digest_command(int argc, char **argv) {
    int status = 0;
    bool any = false;
    for (int i = 1; i <= argc; i++) {
        const char *path = i < argc ? argv[i] : "-";
        if (i < argc && !strcmp(path, "-a")) { i++; continue; } // shasum -a 256; nothing else is offered
        if (i < argc && path[0] == '-' && path[1]) continue;
        if (i == argc && any) break;
        any = true;
        NSData *data = input(path);
        if (!data) { status = fail(argv[0], path); continue; }
        unsigned char sum[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, sum);
        for (int b = 0; b < CC_SHA256_DIGEST_LENGTH; b++) fprintf(thread_stdout, "%02x", sum[b]);
        fprintf(thread_stdout, "  %s\n", path);
    }
    return status;
}

static void tree_at(NSString *path, NSString *indent, int depth, bool hidden, int *folders, int *files) {
    if (!depth) return;
    NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    if (!hidden) names = [names filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF BEGINSWITH '.')"]];
    for (NSUInteger i = 0; i < names.count; i++) {
        bool last = i + 1 == names.count;
        NSString *full = [path stringByAppendingPathComponent:names[i]];
        BOOL folder = NO;
        [NSFileManager.defaultManager fileExistsAtPath:full isDirectory:&folder];
        fprintf(thread_stdout, "%s%s%s\n", indent.UTF8String, last ? "└── " : "├── ", [names[i] UTF8String]);
        if (folder) { ++*folders; tree_at(full, [indent stringByAppendingString:last ? @"    " : @"│   "], depth - 1, hidden, folders, files); }
        else ++*files;
    }
}

int codexdev_text_main(int argc, char **argv) {
    @autoreleasepool {
        NSString *name = text(argv[0]).lastPathComponent;
        if ([name isEqualToString:@"cut"]) return cut_command(argc, argv);
        if ([name isEqualToString:@"sha256sum"] || [name isEqualToString:@"shasum"]) return digest_command(argc, argv);
        if ([name isEqualToString:@"which"]) {
            int status = argc < 2;
            for (int i = 1; i < argc; i++) {
                if (argv[i][0] == '-') continue;
                if (ios_executable(argv[i])) fprintf(thread_stdout, "%s\n", argv[i]); else status = 1;
            }
            return status;
        }
        if ([name isEqualToString:@"seq"]) {
            double v[3] = {1, 1, 0};
            if (argc < 2 || argc > 4) { fputs("usage: seq [first [step]] last\n", thread_stderr); return 1; }
            if (argc == 2) v[2] = atof(argv[1]);
            if (argc == 3) { v[0] = atof(argv[1]); v[2] = atof(argv[2]); if (v[2] < v[0]) v[1] = -1; }
            if (argc == 4) for (int i = 0; i < 3; i++) v[i] = atof(argv[i + 1]);
            if (!v[1]) { fputs("seq: step must not be zero\n", thread_stderr); return 1; }
            for (long i = 0;; i++) {
                double x = v[0] + (double)i * v[1];
                if (v[1] > 0 ? x > v[2] + 1e-9 : x < v[2] - 1e-9) break;
                if (fprintf(thread_stdout, "%.10g\n", x) < 0) break;
            }
            return 0;
        }
        if ([name isEqualToString:@"mktemp"]) {
            bool folder = false;
            NSString *template = nil;
            for (int i = 1; i < argc; i++) {
                if (!strcmp(argv[i], "-d")) folder = true;
                else if (!strcmp(argv[i], "-t")) continue;
                else if (argv[i][0] != '-') template = text(argv[i]);
            }
            const char *temporary = ios_getenv("TMPDIR");
            NSString *base = temporary ? text(temporary) : NSTemporaryDirectory();
            if (!template) template = [base stringByAppendingPathComponent:@"tmp.XXXXXXXX"];
            else if (![template containsString:@"XXX"]) template = [[base stringByAppendingPathComponent:template] stringByAppendingString:@".XXXXXXXX"];
            char *path = strdup(cwd_path(template).fileSystemRepresentation);
            int fd = -1;
            bool ok = folder ? mkdtemp(path) != NULL : (fd = mkstemp(path)) >= 0;
            if (fd >= 0) close(fd);
            int status = ok ? (fprintf(thread_stdout, "%s\n", path), 0) : fail("mktemp", path);
            free(path);
            return status;
        }
        if ([name isEqualToString:@"tree"]) {
            int depth = -1, folders = 0, files = 0;
            bool hidden = false;
            NSString *path = @".";
            for (int i = 1; i < argc; i++) {
                if (!strcmp(argv[i], "-L") && i + 1 < argc) depth = atoi(argv[++i]);
                else if (!strcmp(argv[i], "-a")) hidden = true;
                else if (argv[i][0] != '-') path = text(argv[i]);
            }
            fprintf(thread_stdout, "%s\n", path.UTF8String);
            tree_at(cwd_path(path), @"", depth, hidden, &folders, &files);
            fprintf(thread_stdout, "\n%d directories, %d files\n", folders, files);
            return 0;
        }
        // nl, tac, paste, comm, cmp
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        NSString *delimiter = @"\t";
        bool all = false, serial = false, quiet = false;
        NSString *hide = @"";
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "-d") && i + 1 < argc) delimiter = text(argv[++i]);
            else if (!strncmp(argv[i], "-d", 2) && argv[i][2]) delimiter = text(argv[i] + 2);
            else if (!strcmp(argv[i], "-ba")) all = true;
            else if (!strcmp(argv[i], "-b") && i + 1 < argc) all = !strcmp(argv[++i], "a");
            else if (argv[i][0] == '-' && argv[i][1]) {
                if (strchr(argv[i], 's')) serial = quiet = true;
                hide = [hide stringByAppendingString:text(argv[i])];
            } else [paths addObject:text(argv[i])];
        }
        if (!paths.count) [paths addObject:@"-"];
        NSMutableArray<NSArray *> *contents = [NSMutableArray array];
        NSMutableArray<NSData *> *datas = [NSMutableArray array];
        for (NSString *path in paths) {
            NSData *data = input(path.UTF8String);
            if (!data) return fail(argv[0], path.UTF8String) + 1;
            [datas addObject:data];
            [contents addObject:lines_of(data)];
        }
        if ([name isEqualToString:@"nl"]) {
            int n = 0;
            for (NSArray *lines in contents) for (NSString *line in lines)
                if (all || line.length) fprintf(thread_stdout, "%6d\t%s\n", ++n, line.UTF8String); else fputs("       \n", thread_stdout);
            return 0;
        }
        if ([name isEqualToString:@"tac"]) {
            for (NSArray *lines in contents) for (NSString *line in lines.reverseObjectEnumerator) fprintf(thread_stdout, "%s\n", line.UTF8String);
            return 0;
        }
        if ([name isEqualToString:@"paste"]) {
            if (serial) { for (NSArray *lines in contents) fprintf(thread_stdout, "%s\n", [lines componentsJoinedByString:delimiter].UTF8String); return 0; }
            NSUInteger rows = 0;
            for (NSArray *lines in contents) rows = MAX(rows, lines.count);
            for (NSUInteger r = 0; r < rows; r++) {
                NSMutableArray *row = [NSMutableArray array];
                for (NSArray *lines in contents) [row addObject:r < lines.count ? lines[r] : @""];
                fprintf(thread_stdout, "%s\n", [row componentsJoinedByString:delimiter].UTF8String);
            }
            return 0;
        }
        if (contents.count != 2) { fprintf(thread_stderr, "usage: %s file1 file2\n", argv[0]); return 2; }
        if ([name isEqualToString:@"cmp"]) {
            const unsigned char *a = datas[0].bytes, *b = datas[1].bytes;
            NSUInteger length = MIN(datas[0].length, datas[1].length), line = 1;
            for (NSUInteger i = 0; i < length; i++) {
                if (a[i] != b[i]) { if (!quiet) fprintf(thread_stdout, "%s %s differ: char %lu, line %lu\n", paths[0].UTF8String, paths[1].UTF8String, i + 1, line); return 1; }
                if (a[i] == '\n') line++;
            }
            if (datas[0].length == datas[1].length) return 0;
            if (!quiet) fprintf(thread_stderr, "cmp: EOF on %s\n", paths[datas[0].length < datas[1].length ? 0 : 1].UTF8String);
            return 1;
        }
        // comm: both inputs are sorted
        bool show[3] = {![hide containsString:@"1"], ![hide containsString:@"2"], ![hide containsString:@"3"]};
        NSUInteger i = 0, j = 0;
        while (i < contents[0].count || j < contents[1].count) {
            NSComparisonResult order = i >= contents[0].count ? NSOrderedDescending : j >= contents[1].count ? NSOrderedAscending
                                                              : [contents[0][i] compare:contents[1][j] options:NSLiteralSearch];
            int column = order == NSOrderedAscending ? 0 : order == NSOrderedDescending ? 1 : 2;
            NSString *line = column == 1 ? contents[1][j] : contents[0][i];
            if (column != 1) i++;
            if (column != 0) j++;
            if (!show[column]) continue;
            for (int c = 0; c < column; c++) if (show[c]) fputc('\t', thread_stdout);
            fprintf(thread_stdout, "%s\n", line.UTF8String);
        }
        return 0;
    }
}

// MARK: curl, on the system's own network stack

@interface CodexDEVCurl : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) BOOL follow, failOnError, headers, onlyHeaders;
@property(nonatomic) FILE *out;
@property(nonatomic) NSHTTPURLResponse *response;
@property(nonatomic) NSError *error;
@property(nonatomic) NSUInteger received;
@property(nonatomic) dispatch_semaphore_t done;
@end

@implementation CodexDEVCurl
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)r newRequest:(NSURLRequest *)n completionHandler:(void (^)(NSURLRequest *))next {
    next(self.follow ? n : nil);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))next {
    self.response = [r isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)r : nil;
    if (self.headers && self.response) {
        fprintf(self.out, "HTTP/1.1 %ld\r\n", (long)self.response.statusCode);
        for (NSString *key in self.response.allHeaderFields) fprintf(self.out, "%s: %s\r\n", key.UTF8String, [[self.response.allHeaderFields[key] description] UTF8String]);
        fputs("\r\n", self.out);
    }
    next(self.onlyHeaders || (self.failOnError && self.response.statusCode >= 400) ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
    self.received += data.length;
    if (fwrite(data.bytes, 1, data.length, self.out) < data.length) [t cancel];
    fflush(self.out);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error {
    if (error && !(error.code == NSURLErrorCancelled && self.response)) self.error = error;
    dispatch_semaphore_signal(self.done);
}
@end

int codexdev_curl_main(int argc, char **argv) {
    @autoreleasepool {
        CodexDEVCurl *job = [CodexDEVCurl new];
        job.done = dispatch_semaphore_create(0);
        NSMutableArray<NSString *> *urls = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
        NSMutableData *body = nil;
        NSString *method = nil, *output = nil, *writeOut = nil;
        BOOL silent = NO, showError = NO, remoteName = NO, get = NO;
        NSTimeInterval limit = 300;
        for (int i = 1; i < argc; i++) {
            NSString *a = text(argv[i]);
            NSMutableArray<NSString *> *options = [NSMutableArray array];
            NSString *attached = nil;
            if ([a hasPrefix:@"--"]) [options addObject:a];
            else if ([a hasPrefix:@"-"] && a.length > 1) {
                for (NSUInteger c = 1; c < a.length; c++) {
                    NSString *flag = [a substringWithRange:NSMakeRange(c, 1)];
                    [options addObject:[@"-" stringByAppendingString:flag]];
                    if ([@"oHdXAuwmFTeb" containsString:flag]) { if (c + 1 < a.length) attached = [a substringFromIndex:c + 1]; break; }
                }
            } else { [urls addObject:a]; continue; }
            for (NSString *o in options) {
                NSString * (^value)(void) = ^NSString * { return attached; };
#define VALUE (value() ?: (i + 1 < argc ? text(argv[++i]) : @""))
                if ([@[@"-L", @"--location"] containsObject:o]) job.follow = YES;
                else if ([@[@"-f", @"--fail", @"--fail-with-body"] containsObject:o]) job.failOnError = YES;
                else if ([@[@"-s", @"--silent"] containsObject:o]) silent = YES;
                else if ([@[@"-S", @"--show-error"] containsObject:o]) showError = YES;
                else if ([@[@"-i", @"--include"] containsObject:o]) job.headers = YES;
                else if ([@[@"-I", @"--head"] containsObject:o]) { job.headers = job.onlyHeaders = YES; method = @"HEAD"; }
                else if ([@[@"-O", @"--remote-name"] containsObject:o]) remoteName = YES;
                else if ([@[@"-G", @"--get"] containsObject:o]) get = YES;
                else if ([@[@"-o", @"--output"] containsObject:o]) output = VALUE;
                else if ([@[@"-X", @"--request"] containsObject:o]) method = VALUE;
                else if ([@[@"-A", @"--user-agent"] containsObject:o]) headers[@"User-Agent"] = VALUE;
                else if ([@[@"-e", @"--referer"] containsObject:o]) headers[@"Referer"] = VALUE;
                else if ([@[@"-b", @"--cookie"] containsObject:o]) headers[@"Cookie"] = VALUE;
                else if ([@[@"-w", @"--write-out"] containsObject:o]) writeOut = VALUE;
                else if ([@[@"-m", @"--max-time", @"--connect-timeout"] containsObject:o]) limit = MAX(1, VALUE.doubleValue);
                else if ([@[@"--retry", @"--retry-delay"] containsObject:o]) (void)VALUE;
                else if ([o isEqualToString:@"--url"]) [urls addObject:VALUE];
                else if ([@[@"-u", @"--user"] containsObject:o])
                    headers[@"Authorization"] = [@"Basic " stringByAppendingString:[[VALUE dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]];
                else if ([@[@"-H", @"--header"] containsObject:o]) {
                    NSString *header = VALUE;
                    NSRange colon = [header rangeOfString:@":"];
                    if (colon.location != NSNotFound)
                        headers[[header substringToIndex:colon.location]] = [[header substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                } else if ([@[@"-d", @"--data", @"--data-raw", @"--data-binary", @"--json"] containsObject:o]) {
                    NSString *data = VALUE;
                    NSData *bytes = [data hasPrefix:@"@"] && ![o isEqualToString:@"--data-raw"] ? input([data substringFromIndex:1].UTF8String) : [data dataUsingEncoding:NSUTF8StringEncoding];
                    if (body) [body appendBytes:"&" length:1]; else body = [NSMutableData data];
                    if (bytes) [body appendData:bytes];
                    if ([o isEqualToString:@"--json"]) headers[@"Content-Type"] = @"application/json";
                } else if ([@[@"-V", @"--version"] containsObject:o]) { fputs("curl (CodexDEV, NSURLSession) http https\n", thread_stdout); return 0; }
                else if (![@[@"-k", @"-v", @"-#", @"-g", @"--compressed", @"--no-progress-meter", @"--progress-bar", @"--http1.1", @"--http2"] containsObject:o]) {
                    fprintf(thread_stderr, "curl: option %s is not supported here\n", o.UTF8String);
                    return 2;
                }
            }
        }
        if (!urls.count) { fputs("curl: no URL specified\n", thread_stderr); return 2; }
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForResource = limit;
        int status = 0;
        for (NSString *address in urls) {
            NSString *full = [address containsString:@"://"] ? address : [@"http://" stringByAppendingString:address];
            if (get && body) full = [full stringByAppendingFormat:@"%@%@", [full containsString:@"?"] ? @"&" : @"?", [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding]];
            NSURL *url = [NSURL URLWithString:full];
            if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) { fprintf(thread_stderr, "curl: (3) URL not usable: %s\n", address.UTF8String); status = 3; continue; }
            NSString *target = remoteName ? url.lastPathComponent : output;
            job.out = target && ![target isEqualToString:@"-"] ? fopen(cwd_path(target).fileSystemRepresentation, "wb") : thread_stdout;
            if (!job.out) return fail("curl", target.UTF8String) + 22;
            job.response = nil; job.error = nil; job.received = 0;
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
            request.HTTPMethod = method ?: (body && !get ? @"POST" : @"GET");
            if (body && !get) request.HTTPBody = body;
            headers[@"User-Agent"] = headers[@"User-Agent"] ?: @"curl/8";
            [headers enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) { [request setValue:v forHTTPHeaderField:k]; }];
            NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:job delegateQueue:nil];
            NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
            [task resume];
            // Short waits, so that a cancelled command's thread can end.
            while (dispatch_semaphore_wait(job.done, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC))) pthread_testcancel();
            [session finishTasksAndInvalidate];
            if (job.out != thread_stdout) fclose(job.out);
            if (job.error) {
                if (!silent || showError) fprintf(thread_stderr, "curl: (7) %s\n", job.error.localizedDescription.UTF8String);
                status = job.error.code == NSURLErrorCannotFindHost ? 6 : job.error.code == NSURLErrorTimedOut ? 28 : 7;
            } else if (job.failOnError && job.response.statusCode >= 400) {
                if (!silent || showError) fprintf(thread_stderr, "curl: (22) The requested URL returned error: %ld\n", (long)job.response.statusCode);
                status = 22;
            }
            if (writeOut) {
                NSString *w = [writeOut stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
                w = [w stringByReplacingOccurrencesOfString:@"%{http_code}" withString:[NSString stringWithFormat:@"%03ld", (long)job.response.statusCode]];
                w = [w stringByReplacingOccurrencesOfString:@"%{size_download}" withString:[NSString stringWithFormat:@"%lu", (unsigned long)job.received]];
                fputs(w.UTF8String, thread_stdout);
            }
        }
        return status;
    }
}

// MARK: node: JavaScriptCore with the parts of Node that small scripts and tests use. Not Node itself.

static NSString *const nodePrelude =
    @"(function(){const h=__host,fmt=(v,d)=>{if(typeof v==='string')return d?JSON.stringify(v):v;if(typeof v==='function')return '[Function'+(v.name?': '+v.name:'')+']';"
     "if(v instanceof Error)return (v.stack&&!v.stack.includes(v.message)?v.name+': '+v.message+'\\n'+v.stack:v.stack)||String(v);if(v===undefined)return 'undefined';if(typeof v==='bigint')return v+'n';if(typeof v==='symbol')return String(v);"
     "if(v===null||typeof v!=='object')return Object.is(v,-0)?'-0':String(v);if((d||0)>3)return Array.isArray(v)?'[Array]':'[Object]';"
     "if(v instanceof Date)return v.toISOString();if(v instanceof RegExp)return String(v);const n=(d||0)+1;"
     "if(v instanceof Map)return 'Map('+v.size+') {'+[...v].map(([a,b])=>' '+fmt(a,n)+' => '+fmt(b,n)).join(',')+' }';if(v instanceof Set)return 'Set('+v.size+') {'+[...v].map(a=>' '+fmt(a,n)).join(',')+' }';"
     "if(Array.isArray(v))return v.length?'[ '+v.map(x=>fmt(x,n)).join(', ')+' ]':'[]';const k=Object.keys(v),c=v.constructor&&v.constructor.name;"
     "return (c&&c!=='Object'?c+' ':'')+(k.length?'{ '+k.map(x=>(/^[A-Za-z_$][\\w$]*$/.test(x)?x:JSON.stringify(x))+': '+fmt(v[x],n)).join(', ')+' }':'{}')};"
     "const f=a=>{if(typeof a[0]==='string'&&/%[sdjo]/.test(a[0])){let i=1;const s=a[0].replace(/%[sdjo%]/g,m=>m==='%%'?'%':i<a.length?(m==='%j'?JSON.stringify(a[i++]):m==='%d'?Number(a[i++]):fmt(a[i++])):m);return [s,...a.slice(i).map(x=>fmt(x))].join(' ')}return a.map(x=>fmt(x)).join(' ')};"
     "const o=(...a)=>h.write(1,f(a)+'\\n'),e=(...a)=>h.write(2,f(a)+'\\n');globalThis.global=globalThis;globalThis.console={log:o,info:o,debug:o,dir:o,error:e,warn:e,trace:e,assert:(c,...a)=>{if(!c)e('Assertion failed:',...a)},table:o,time(){},timeEnd(){},group:o,groupEnd(){}};"
     "const ex={};globalThis.process={argv:h.argv,env:h.env,platform:'ios',arch:'arm64',version:'v0.0.0-jsc',versions:{jsc:'system'},pid:1,exitCode:undefined,cwd:()=>h.cwd(),exit:c=>{h.setExit(c===undefined?(process.exitCode||0):c);throw ex},"
     "stdout:{write:s=>(h.write(1,String(s)),true),isTTY:false},stderr:{write:s=>(h.write(2,String(s)),true),isTTY:false},on(){return this},hrtime:Object.assign(()=>{const t=h.now();return [Math.floor(t/1e3),(t%1e3)*1e6]},{bigint:()=>BigInt(Math.round(h.now()*1e6))}),nextTick:(g,...a)=>Promise.resolve().then(()=>g(...a)),memoryUsage:()=>({heapUsed:0,rss:0}),uptime:()=>h.now()/1e3};__host.isExit=x=>x===ex;"
     "globalThis.performance={now:()=>h.now()};let id=0;const T=new Map;globalThis.setTimeout=(g,ms,...a)=>{T.set(++id,{at:h.now()+(+ms||0),g,a});return id};globalThis.setImmediate=(g,...a)=>setTimeout(g,0,...a);globalThis.setInterval=(g,ms,...a)=>{T.set(++id,{at:h.now()+Math.max(1,+ms||0),g,a,every:Math.max(1,+ms||0)});return id};globalThis.clearTimeout=globalThis.clearInterval=globalThis.clearImmediate=i=>{T.delete(i)};"
     "h.next=()=>{let b=null;for(const [k,t] of T)if(!b||t.at<b[1].at)b=[k,t];if(!b)return -1;const w=b[1].at-h.now();if(w>0)return w;if(b[1].every)b[1].at=h.now()+b[1].every;else T.delete(b[0]);b[1].g(...b[1].a);return 0};"
     "const path={sep:'/',delimiter:':',join:(...a)=>path.normalize(a.filter(Boolean).join('/')||'.'),normalize:p=>{const abs=p.startsWith('/'),r=[];for(const s of p.split('/')){if(!s||s==='.')continue;if(s==='..'&&r.length&&r[r.length-1]!=='..')r.pop();else if(s!=='..'||!abs)r.push(s)}return (abs?'/':'')+r.join('/')||(abs?'/':'.')},"
     "resolve:(...a)=>{let p='';for(const s of a.reverse()){if(!s)continue;p=p?s+'/'+p:s;if(s.startsWith('/'))break}return path.normalize(p.startsWith('/')?p:h.cwd()+'/'+p)},isAbsolute:p=>p.startsWith('/'),dirname:p=>{const i=p.lastIndexOf('/');return i<0?'.':i===0?'/':p.slice(0,i)},basename:(p,x)=>{let b=p.replace(/\\/+$/,'');b=b.slice(b.lastIndexOf('/')+1);return x&&b.endsWith(x)&&b!==x?b.slice(0,-x.length):b},extname:p=>{const b=path.basename(p),i=b.lastIndexOf('.');return i>0?b.slice(i):''},relative:(a,b)=>{a=path.resolve(a).split('/').filter(Boolean);b=path.resolve(b).split('/').filter(Boolean);while(a.length&&b.length&&a[0]===b[0]){a.shift();b.shift()}return [...a.map(()=>'..'),...b].join('/')}};path.posix=path;"
     "const err=(c,p,s)=>Object.assign(new Error(c+': '+(c==='ENOENT'?'no such file or directory':'operation failed')+', '+s+\" '\"+p+\"'\"),{code:c,path:p,syscall:s});"
     "const fs={readFileSync:(p,q)=>{const r=h.read(p===0?'-':path.resolve(String(p)));if(r===null)throw err('ENOENT',p,'open');return r},writeFileSync:(p,d)=>{if(!h.save(path.resolve(String(p)),String(d),false))throw err('EIO',p,'open')},appendFileSync:(p,d)=>{if(!h.save(path.resolve(String(p)),String(d),true))throw err('EIO',p,'open')},existsSync:p=>h.kind(path.resolve(String(p)))!=='',"
     "readdirSync:(p,q)=>{const l=h.list(path.resolve(String(p)));if(l===null)throw err('ENOENT',p,'scandir');return q&&q.withFileTypes?l.map(name=>{const k=h.kind(path.resolve(String(p),name));return {name,isDirectory:()=>k==='d',isFile:()=>k==='f'}}):l},mkdirSync:(p,q)=>{if(!h.mkdir(path.resolve(String(p)))&&!(q&&q.recursive))throw err('EEXIST',p,'mkdir')},rmSync:(p,q)=>{if(!h.remove(path.resolve(String(p)))&&!(q&&q.force))throw err('ENOENT',p,'rm')},"
     "statSync:p=>{const k=h.kind(path.resolve(String(p)));if(!k)throw err('ENOENT',p,'stat');return {isDirectory:()=>k==='d',isFile:()=>k==='f',size:h.size(path.resolve(String(p)))}}};fs.unlinkSync=fs.rmSync;fs.lstatSync=fs.statSync;fs.promises={};for(const k of Object.keys(fs))if(k.endsWith('Sync'))fs.promises[k.slice(0,-4)]=async(...a)=>fs[k](...a);"
     "const same=(a,b)=>{if(Object.is(a,b))return true;if(typeof a!=='object'||typeof b!=='object'||!a||!b||Object.getPrototypeOf(a)!==Object.getPrototypeOf(b))return false;if(a instanceof Date)return +a===+b;if(a instanceof Map||a instanceof Set)return same([...a],[...b]);const k=Object.keys(a);return k.length===Object.keys(b).length&&k.every(x=>Object.hasOwn(b,x)&&same(a[x],b[x]))};"
     "class AssertionError extends Error{constructor(m,a,x){super(m);this.name='AssertionError';this.code='ERR_ASSERTION';this.actual=a;this.expected=x}}const no=(m,d,a,x)=>{throw m instanceof Error?m:new AssertionError(m||d,a,x)};"
     "const assert=(v,m)=>{if(!v)no(m,'The expression evaluated to a falsy value',v,true)};Object.assign(assert,{AssertionError,ok:assert,equal:(a,b,m)=>{if(!(a==b||(a!==a&&b!==b)))no(m,fmt(a,1)+' == '+fmt(b,1),a,b)},notEqual:(a,b,m)=>{if(a==b)no(m,fmt(a,1)+' != '+fmt(b,1),a,b)},strictEqual:(a,b,m)=>{if(!Object.is(a,b))no(m,'Expected values to be strictly equal: '+fmt(a,1)+' !== '+fmt(b,1),a,b)},notStrictEqual:(a,b,m)=>{if(Object.is(a,b))no(m,'Expected values to differ: '+fmt(a,1),a,b)},"
     "deepStrictEqual:(a,b,m)=>{if(!same(a,b))no(m,'Expected values to be deeply equal: '+fmt(a,1)+' / '+fmt(b,1),a,b)},notDeepStrictEqual:(a,b,m)=>{if(same(a,b))no(m,'Expected values not to be deeply equal',a,b)},throws:(g,x,m)=>{try{g()}catch(q){if(x instanceof RegExp&&!x.test(String(q)))throw q;if(typeof x==='function'&&x.prototype&&!(q instanceof x)&&x(q)!==true)throw q;return}no(typeof x==='string'?x:m,'Missing expected exception')},doesNotThrow:g=>{g()},match:(s,r,m)=>{if(!r.test(s))no(m,fmt(s,1)+' does not match '+r,s,r)},rejects:async(p,x)=>{try{await(typeof p==='function'?p():p)}catch(q){return}no(null,'Missing expected rejection')},fail:m=>no(m,'Failed')});assert.deepEqual=assert.deepStrictEqual;assert.strict=assert;"
     "class EventEmitter{constructor(){this._e={}}on(n,g){(this._e[n]=this._e[n]||[]).push(g);return this}once(n,g){const w=(...a)=>{this.off(n,w);g(...a)};return this.on(n,w)}off(n,g){this._e[n]=(this._e[n]||[]).filter(x=>x!==g);return this}emit(n,...a){const l=this._e[n]||[];l.slice().forEach(g=>g.apply(this,a));return l.length>0}}EventEmitter.EventEmitter=EventEmitter;EventEmitter.prototype.addListener=EventEmitter.prototype.on;EventEmitter.prototype.removeListener=EventEmitter.prototype.off;"
     "let depth=0,chain=Promise.resolve(),bad=0,count=0;const test=(n,q,g)=>{if(typeof q==='function')g=q;const p='  '.repeat(depth);const run=async()=>{count++;try{depth++;await g({test,name:n});depth--;o(p+'ok '+count+' - '+n)}catch(x){depth--;bad++;process.exitCode=1;o(p+'not ok '+count+' - '+n+'\\n'+fmt(x))}};return depth?run():(chain=chain.then(run))};test.test=test;test.it=test;test.describe=(n,g)=>{o('# '+n);g()};test.beforeEach=test.afterEach=test.before=test.after=()=>{};"
     "const util={inspect:v=>fmt(v,1),format:(...a)=>f(a),promisify:g=>(...a)=>new Promise((y,z)=>g(...a,(x,v)=>x?z(x):y(v))),isDeepStrictEqual:same,types:{}};const mods={fs,path,assert,'assert/strict':assert,util,events:EventEmitter,test,'fs/promises':fs.promises,os:{EOL:'\\n',platform:()=>'ios',tmpdir:()=>h.env.TMPDIR||'/tmp',homedir:()=>h.env.HOME,cpus:()=>[]},process,url:{fileURLToPath:u=>decodeURIComponent(String(u).replace('file://','')),pathToFileURL:p=>({href:'file://'+p})},perf_hooks:{performance}};"
     "const cache={},find=p=>{for(const c of [p,p+'.js',p+'.cjs',p+'.json',p+'/index.js'])if(h.kind(c)==='f')return c;return null};h.load=(file,main)=>{if(cache[file])return cache[file].exports;const m=cache[file]={exports:{},id:file,filename:file,loaded:false};const s=h.read(file);if(s===null)throw err('ENOENT',file,'open');if(file.endsWith('.json'))return m.exports=JSON.parse(s);const r=need(path.dirname(file));if(main)r.main=m;h.wrap(s.replace(/^#!.*/,''),file)(m.exports,r,m,file,path.dirname(file));m.loaded=true;return m.exports};"
     "const need=dir=>{const r=n=>{const b=n.replace(/^node:/,'');if(mods[b])return mods[b];let p=null;if(/^[.\\/]/.test(n))p=find(path.resolve(dir,n));else for(let d=dir;;d=path.dirname(d)){const q=d+'/node_modules/'+n,j=h.read(q+'/package.json');p=(j&&find(path.resolve(q,JSON.parse(j).main||'index.js')))||find(q);if(p||d==='/'||d==='.')break}if(!p)throw Object.assign(new Error(\"Cannot find module '\"+n+\"'\"),{code:'MODULE_NOT_FOUND'});return h.load(p)};r.resolve=n=>find(path.resolve(dir,n));return r};h.need=need;h.fmt=fmt})()";

int codexdev_node_main(int argc, char **argv) {
    @autoreleasepool {
        NSString *code = nil, *script = nil;
        bool print = false;
        int first = 1;
        for (; first < argc; first++) {
            const char *a = argv[first];
            if (!strcmp(a, "--version") || !strcmp(a, "-v")) { fputs("v0.0.0-jsc (JavaScriptCore; not Node.js)\n", thread_stdout); return 0; }
            if (!strcmp(a, "-e") || !strcmp(a, "--eval") || !strcmp(a, "-p") || !strcmp(a, "--print")) {
                print = a[1] == 'p' || !strcmp(a, "--print");
                code = ++first < argc ? text(argv[first]) : @"";
                first++;
                break;
            }
            if (!strcmp(a, "-")) { first++; break; }
            if (a[0] == '-') continue; // such as --test: test files simply run
            script = cwd_path(text(a));
            first++;
            break;
        }
        if (!code && !script) code = [[NSString alloc] initWithData:read_all(thread_stdin) encoding:NSUTF8StringEncoding] ?: @"";
        FILE *out = thread_stdout, *err = thread_stderr, *in = thread_stdin;
        JSContext *context = [[JSContext alloc] initWithVirtualMachine:[JSVirtualMachine new]];
        __block int status = 0;
        __block bool exiting = false;
        NSDate *start = NSDate.date;
        JSValue *host = [JSValue valueWithNewObjectInContext:context];
        context[@"__host"] = host;
        NSMutableArray *arguments = [NSMutableArray arrayWithObject:@"node"];
        if (script) [arguments addObject:script];
        for (int i = first; i < argc; i++) [arguments addObject:text(argv[i])];
        host[@"argv"] = arguments;
        NSMutableDictionary *environment = [NSMutableDictionary dictionary];
        for (char **e = environmentVariables(ios_currentPid()); e && *e; e++) {
            char *equals = strchr(*e, '=');
            if (equals) environment[[[NSString alloc] initWithBytes:*e length:(NSUInteger)(equals - *e) encoding:NSUTF8StringEncoding] ?: @"?"] = text(equals + 1);
        }
        host[@"env"] = environment;
        NSString *here = cwd_path(@".").stringByStandardizingPath;
        NSFileManager *files = NSFileManager.defaultManager;
        host[@"cwd"] = ^{ return here; };
        host[@"now"] = ^{ return -start.timeIntervalSinceNow * 1000; };
        host[@"write"] = ^(int fd, NSString *s) { NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding]; fwrite(d.bytes, 1, d.length, fd == 2 ? err : out); fflush(fd == 2 ? err : out); };
        host[@"setExit"] = ^(int code) { status = code; exiting = true; };
        host[@"read"] = ^id(NSString *path) {
            NSData *d = [path isEqualToString:@"-"] ? read_all(in) : [NSData dataWithContentsOfFile:path];
            if (!d) return NSNull.null;
            return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
        };
        host[@"save"] = ^BOOL(NSString *path, NSString *s, BOOL append) {
            FILE *f = fopen(path.fileSystemRepresentation, append ? "ab" : "wb");
            if (!f) return NO;
            NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
            BOOL ok = fwrite(d.bytes, 1, d.length, f) == d.length;
            return fclose(f) == 0 && ok;
        };
        host[@"kind"] = ^{ NSString *path = [(JSValue *)[JSContext currentArguments].firstObject toString]; BOOL d = NO; return [files fileExistsAtPath:path isDirectory:&d] ? (d ? @"d" : @"f") : @""; };
        host[@"size"] = ^(NSString *path) { return [files attributesOfItemAtPath:path error:nil][NSFileSize] ?: @0; };
        host[@"list"] = ^id(NSString *path) { return [[files contentsOfDirectoryAtPath:path error:nil] sortedArrayUsingSelector:@selector(compare:)] ?: NSNull.null; };
        host[@"mkdir"] = ^BOOL(NSString *path) { return ![files fileExistsAtPath:path] && [files createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]; };
        host[@"remove"] = ^BOOL(NSString *path) { return [files removeItemAtPath:path error:nil]; };
        host[@"wrap"] = ^(NSString *source, NSString *file) {
            return [[JSContext currentContext] evaluateScript:[NSString stringWithFormat:@"(function(exports,require,module,__filename,__dirname){%@\n})", source] withSourceURL:[NSURL fileURLWithPath:file]];
        };
        [context evaluateScript:nodePrelude];
        __weak JSContext *weakContext = context;
        void (^report)(JSContext *, JSValue *) = ^(JSContext *c, JSValue *exception) {
            JSContext *current = weakContext;
            if ([[current[@"__host"] invokeMethod:@"isExit" withArguments:@[exception]] toBool] || exiting) return;
            NSString *line = [exception hasProperty:@"line"] ? [NSString stringWithFormat:@"%@:%@\n", script ?: @"[eval]", exception[@"line"]] : @"";
            fprintf(err, "%sUncaught %s\n", line.UTF8String, [[current[@"__host"] invokeMethod:@"fmt" withArguments:@[exception]] toString].UTF8String);
            status = 1;
            exiting = true;
        };
        context.exceptionHandler = report;
        if (script) [host invokeMethod:@"load" withArguments:@[script, @YES]];
        else {
            context[@"require"] = [host invokeMethod:@"need" withArguments:@[here]];
            JSValue *result = [context evaluateScript:code];
            if (print && !exiting) fprintf(out, "%s\n", [[host invokeMethod:@"fmt" withArguments:@[result ?: NSNull.null]] toString].UTF8String);
        }
        while (!exiting) {
            double wait = [[host invokeMethod:@"next" withArguments:@[]] toDouble];
            if (wait < 0) break;
            if (wait > 0) usleep((useconds_t)(MIN(wait, 50) * 1000));
            pthread_testcancel();
        }
        JSValue *code2 = context[@"process"][@"exitCode"];
        if (!exiting && code2.isNumber) status = code2.toInt32;
        fflush(out);
        fflush(err);
        return status;
    }
}
