#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSHTTPServer.h"
#import "AiOSPrivateAPIs.h"
#import "AiOSRemoteController.h"
#import <Foundation/Foundation.h>
#import <signal.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

static AiOSHTTPServer *gServer = nil;

static void stopAllOtherDaemons(void) {
    pid_t me = getpid();
    NSMutableSet<NSNumber *> *targets = [NSMutableSet set];

    // 1. Check PID file if present
    NSString *pidText = [NSString stringWithContentsOfFile:kAiOSDaemonPidPath
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
    pid_t filePid = (pid_t)[pidText integerValue];
    if (filePid > 1 && filePid != me) {
        [targets addObject:@(filePid)];
    }

    // 2. Scan all running Darwin processes for any binary named "aios-daemon"
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) == 0 && size > 0) {
        size += size / 8;
        struct kinfo_proc *procs = malloc(size);
        if (procs) {
            if (sysctl(mib, 4, procs, &size, NULL, 0) == 0) {
                size_t count = size / sizeof(struct kinfo_proc);
                for (size_t i = 0; i < count; i++) {
                    pid_t p = procs[i].kp_proc.p_pid;
                    if (p > 1 && p != me && strcmp(procs[i].kp_proc.p_comm, "aios-daemon") == 0) {
                        [targets addObject:@(p)];
                    }
                }
            }
            free(procs);
        }
    }

    // Send SIGTERM first
    for (NSNumber *n in targets) {
        kill((pid_t)[n intValue], SIGTERM);
    }

    // Wait up to 600ms for graceful exit, then force SIGKILL on any stragglers
    for (int i = 0; i < 6; i++) {
        BOOL anyAlive = NO;
        for (NSNumber *n in targets) {
            if (kill((pid_t)[n intValue], 0) == 0) {
                anyAlive = YES;
                break;
            }
        }
        if (!anyAlive) break;
        usleep(100000);
    }

    for (NSNumber *n in targets) {
        pid_t p = (pid_t)[n intValue];
        if (kill(p, 0) == 0) {
            kill(p, SIGKILL);
        }
    }

    unlink(kAiOSDaemonPidPath.UTF8String);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Support `aios-daemon --stop` invoked by AiOS.app via root persona to cleanly stop all active daemons.
        if (argc >= 2 && strcmp(argv[1], "--stop") == 0) {
            stopAllOtherDaemons();
            return 0;
        }

        // Support `aios-daemon --replace-pid=<oldPid>` for seamless zero-downtime upgrade restart.
        if (argc >= 2 && strncmp(argv[1], "--replace-pid=", 14) == 0) {
            pid_t oldPid = (pid_t)atoi(argv[1] + 14);
            if (oldPid > 1 && oldPid != getpid()) {
                for (int i = 0; i < 40; i++) {
                    if (kill(oldPid, 0) != 0) break;
                    usleep(100000);
                }
            }
        }

        signal(SIGPIPE, SIG_IGN);
        signal(SIGHUP, SIG_IGN);
        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);

        // Detach into its own session & disconnect inherited UI-app stdio fds so swiping
        // AiOS.app away never sends SIGHUP/RunningBoard teardown to the background daemon.
        setsid();
        freopen("/dev/null", "r", stdin);
        freopen("/dev/null", "w", stdout);
        freopen("/dev/null", "w", stderr);

        // Best-effort Jetsam protection so iOS keeps our background daemon alive cleanly.
        AiOSBypassJetsam();

        // Async-signal-safe shutdown via GCD signal dispatch sources.
        dispatch_queue_t sigQueue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_source_t termSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, sigQueue);
        dispatch_source_set_event_handler(termSrc, ^{
            [[AiOSRemoteController sharedController] stop];
            if (gServer) [gServer stop];
            unlink(kAiOSDaemonPidPath.UTF8String);
            _exit(0);
        });
        dispatch_resume(termSrc);

        dispatch_source_t intSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, sigQueue);
        dispatch_source_set_event_handler(intSrc, ^{
            [[AiOSRemoteController sharedController] stop];
            if (gServer) [gServer stop];
            unlink(kAiOSDaemonPidPath.UTF8String);
            _exit(0);
        });
        dispatch_resume(intSrc);

        // Ensure cache parent directory exists before writing PID file.
        NSString *pidDir = [kAiOSDaemonPidPath stringByDeletingLastPathComponent];
        [[NSFileManager defaultManager] createDirectoryAtPath:pidDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *pidStr = [NSString stringWithFormat:@"%d\n", getpid()];
        [pidStr writeToFile:kAiOSDaemonPidPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        chmod(kAiOSDaemonPidPath.UTF8String, 0666);

        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];

        // Initialize FrontBoard display layout monitor immediately for live foreground app tracking.
        [[AiOSAppControl sharedControl] startLayoutMonitor];

        // Start always-on Bluetooth Remote controller (auto-connects Chromecast Remote when enabled).
        [[AiOSRemoteController sharedController] start];

        gServer = [[AiOSHTTPServer alloc] initWithPort:cfg.port];
        NSError *err = nil;
        if (![gServer startWithError:&err]) {
            NSLog(@"[AiOSDaemon] Failed to start HTTP server on port %u: %@", cfg.port, err);
            unlink(kAiOSDaemonPidPath.UTF8String);
            return 1;
        }

        NSLog(@"[AiOSDaemon] Running v%@ on port %u (pid=%d)", kAiOSVersion, cfg.port, getpid());
        [cfg recordAction:@"daemon_start" detail:[NSString stringWithFormat:@"v%@ Port %u (PID %d)", kAiOSVersion, cfg.port, getpid()] status:@"ok"];

        CFRunLoopRun();
    }
    return 0;
}
