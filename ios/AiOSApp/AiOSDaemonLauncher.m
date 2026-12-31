#import "AiOSDaemonLauncher.h"
#import "AiOSConfig.h"
#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <netinet/in.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/wait.h>
#import <unistd.h>

static uint32_t const kAiOSPersonaFlagsOverride = 1;
static uid_t const kAiOSSystemPersonaId = 99;

@implementation AiOSDaemonLauncher

+ (instancetype)sharedLauncher {
    static AiOSDaemonLauncher *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (nullable NSString *)daemonBinaryPath {
    NSString *bundleDir = [[NSBundle mainBundle] bundlePath];
    NSString *path = [bundleDir stringByAppendingPathComponent:@"aios-daemon"];
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return path;
    }
    return nil;
}

- (BOOL)isDaemonRunning {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NO;

    struct timeval tv = { .tv_sec = 0, .tv_usec = 300000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(cfg.port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    close(fd);
    return rc == 0;
}

- (BOOL)spawnDaemonWithArgs:(NSArray<NSString *> *)args waitForExit:(BOOL)waitForExit error:(NSError **)error {
    NSString *binPath = [self daemonBinaryPath];
    if (!binPath) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.aios.controller"
                                         code:404
                                     userInfo:@{NSLocalizedDescriptionKey: @"aios-daemon binary missing from app bundle"}];
        }
        return NO;
    }

    posix_spawnattr_t attr;
    if (posix_spawnattr_init(&attr) != 0) {
        return NO;
    }

    short flags = POSIX_SPAWN_SETSID;
    posix_spawnattr_setflags(&attr, flags);

    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (api->set_persona_np && api->set_persona_uid_np && api->set_persona_gid_np) {
        api->set_persona_np(&attr, kAiOSSystemPersonaId, kAiOSPersonaFlagsOverride);
        api->set_persona_uid_np(&attr, 0);
        api->set_persona_gid_np(&attr, 0);
    }

    // Build argv
    NSUInteger argc = 1 + args.count;
    char **argv = calloc(argc + 1, sizeof(char *));
    argv[0] = strdup(binPath.UTF8String);
    for (NSUInteger i = 0; i < args.count; i++) {
        argv[i + 1] = strdup(args[i].UTF8String);
    }

    // Build envp including exact UIScreen metrics for the headless daemon
    NSMutableDictionary<NSString *, NSString *> *envDict =
        [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
    UIScreen *scr = [UIScreen mainScreen];
    if (scr && scr.nativeBounds.size.width > 0) {
        envDict[@"AIOS_SCREEN_WIDTH"] = [NSString stringWithFormat:@"%ld", (long)llround(scr.nativeBounds.size.width)];
        envDict[@"AIOS_SCREEN_HEIGHT"] = [NSString stringWithFormat:@"%ld", (long)llround(scr.nativeBounds.size.height)];
        envDict[@"AIOS_SCREEN_SCALE"] = [NSString stringWithFormat:@"%.2f", (double)(scr.nativeScale > 0 ? scr.nativeScale : scr.scale)];
    }

    char **envp = calloc(envDict.count + 1, sizeof(char *));
    NSUInteger idx = 0;
    for (NSString *k in envDict) {
        NSString *pair = [NSString stringWithFormat:@"%@=%@", k, envDict[k]];
        envp[idx++] = strdup(pair.UTF8String);
    }

    pid_t pid = 0;
    int rc = posix_spawn(&pid, binPath.UTF8String, NULL, &attr, argv, envp);

    posix_spawnattr_destroy(&attr);
    for (NSUInteger i = 0; i < argc; i++) free(argv[i]);
    free(argv);
    for (NSUInteger i = 0; i < idx; i++) free(envp[i]);
    free(envp);

    if (rc != 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:rc userInfo:nil];
        }
        return NO;
    }

    if (waitForExit) {
        int status = 0;
        waitpid(pid, &status, 0);
    } else {
        int unused = 0;
        waitpid(pid, &unused, WNOHANG);
    }
    return YES;
}

- (nullable NSString *)runningDaemonVersion {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;

    struct timeval tv = { .tv_sec = 0, .tv_usec = 500000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(cfg.port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return nil;
    }

    const char *req = "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    send(fd, req, strlen(req), 0);

    NSMutableData *buf = [NSMutableData data];
    uint8_t chunk[1024];
    ssize_t n = 0;
    while ((n = recv(fd, chunk, sizeof(chunk), 0)) > 0 && buf.length < 16384) {
        [buf appendBytes:chunk length:(size_t)n];
    }
    close(fd);

    NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSRange r = [buf rangeOfData:sep options:0 range:NSMakeRange(0, buf.length)];
    if (r.location == NSNotFound) return nil;

    NSData *body = [buf subdataWithRange:NSMakeRange(r.location + r.length, buf.length - r.location - r.length)];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if ([json isKindOfClass:[NSDictionary class]] && [json[@"version"] isKindOfClass:[NSString class]]) {
        return json[@"version"];
    }
    return nil;
}

- (BOOL)ensureLatestDaemonRunningWithError:(NSError *_Nullable *_Nullable)error {
    NSString *runningVer = [self runningDaemonVersion];
    if (runningVer && [runningVer isEqualToString:kAiOSVersion]) {
        return YES;
    }
    if (runningVer || [self isDaemonRunning]) {
        [self stopDaemon];
        usleep(350000);
    }
    return [self startDaemonWithError:error];
}

- (BOOL)startDaemonWithError:(NSError *_Nullable *_Nullable)error {
    if ([self isDaemonRunning]) {
        return YES;
    }
    return [self spawnDaemonWithArgs:@[] waitForExit:NO error:error];
}

- (BOOL)stopDaemon {
    return [self spawnDaemonWithArgs:@[@"--stop"] waitForExit:YES error:nil];
}

- (nullable NSString *)wifiIPAddress {
    NSString *address = nil;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) == 0) {
        for (struct ifaddrs *cursor = interfaces; cursor != NULL; cursor = cursor->ifa_next) {
            if (!cursor->ifa_addr || cursor->ifa_addr->sa_family != AF_INET) continue;
            NSString *ifName = [NSString stringWithUTF8String:cursor->ifa_name];
            if ([ifName isEqualToString:@"en0"]) {
                char buf[INET_ADDRSTRLEN] = {0};
                struct sockaddr_in *sin = (struct sockaddr_in *)cursor->ifa_addr;
                if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
                    address = [NSString stringWithUTF8String:buf];
                    break;
                }
            }
        }
        freeifaddrs(interfaces);
    }
    return address;
}

@end
