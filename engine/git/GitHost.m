// The iOS side of GitCore: the command's output streams, and Git's HTTP requests through NSURLSession.
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>
#import <Foundation/Foundation.h>
#include "ios_system.h"

int codexdev_git_write(int stream, const unsigned char *bytes, size_t length) {
    FILE *out = stream == 1 ? thread_stdout : thread_stderr;
    pthread_testcancel(); // a stopped command ends here
    return out && fwrite(bytes, 1, length, out) == length ? 0 : -1;
}

@interface CodexDEVGitRequest : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) int out;
@property(nonatomic) NSError *error;
@property(nonatomic) NSHTTPURLResponse *response;
@property(nonatomic) dispatch_semaphore_t done;
@end

@implementation CodexDEVGitRequest
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)r newRequest:(NSURLRequest *)n completionHandler:(void (^)(NSURLRequest *))next {
    NSMutableURLRequest *request = [n mutableCopy];
    // A sign-in stays with the host it is for, and never leaves https.
    if (![n.URL.host isEqual:t.originalRequest.URL.host] || ![n.URL.scheme isEqual:t.originalRequest.URL.scheme]) [request setValue:nil forHTTPHeaderField:@"Authorization"];
    BOOL weaker = [t.originalRequest.URL.scheme isEqual:@"https"] && ![n.URL.scheme isEqual:@"https"];
    next(weaker ? nil : request);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))next {
    self.response = (NSHTTPURLResponse *)r;
    next(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
    [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *stop) {
        for (size_t sent = 0; sent < range.length;) {
            ssize_t n = write(self.out, (const char *)bytes + sent, range.length - sent);
            if (n <= 0) { self.error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]; [t cancel]; *stop = YES; return; }
            sent += (size_t)n;
        }
    }];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error {
    if (!self.error) self.error = error;
    dispatch_semaphore_signal(self.done);
}
@end

int codexdev_git_http(const char *url, const unsigned char *body, size_t length, const char *kind, const char *authorization, int out, char *text, size_t capacity) {
    @autoreleasepool {
        NSURL *address = [NSURL URLWithString:@(url)];
        if (!address.host.length) { snprintf(text, capacity, "Ungültige Adresse: %s", url); return -1; }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:address];
        [request setValue:@"git/2.0 (CodexDEV)" forHTTPHeaderField:@"User-Agent"];
        if (*authorization) [request setValue:@(authorization) forHTTPHeaderField:@"Authorization"];
        if (body) {
            request.HTTPMethod = @"POST";
            request.HTTPBody = [NSData dataWithBytes:body length:length];
            [request setValue:@(kind) forHTTPHeaderField:@"Content-Type"];
        }
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.HTTPCookieStorage = nil;
        configuration.URLCredentialStorage = nil;
        configuration.timeoutIntervalForRequest = 60;
        CodexDEVGitRequest *job = [CodexDEVGitRequest new];
        job.out = out;
        job.done = dispatch_semaphore_create(0);
        NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:job delegateQueue:nil];
        [[session dataTaskWithRequest:request] resume];
        dispatch_semaphore_wait(job.done, DISPATCH_TIME_FOREVER);
        [session finishTasksAndInvalidate];
        if (job.error) { snprintf(text, capacity, "%s", job.error.localizedDescription.UTF8String); return -1; }
        snprintf(text, capacity, "%s", job.response.URL.absoluteString.UTF8String);
        return (int)job.response.statusCode;
    }
}
