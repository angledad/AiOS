#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSHTTPServer.h"
#import "AiOSPrivateAPIs.h"
#import <Foundation/Foundation.h>
#import <signal.h>
#import <sys/stat.h>
#import <unistd.h>

static AiOSHTTPServer *gServer = nil;

static void handleSignal(int sig) {
    (void)sig;
    if (gServer) {
        [gServer stop];
    }
    unlink(kAiOSDaemonPidPath.UTF8String);
    _exit(0);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Support `aios-daemon --stop` invoked by AiOS.app via root persona to cleanly stop an active daemon.
        if (argc >= 2 && strcmp(argv[1], "--stop") == 0) {
            NSString *pidText = [NSString stringWithContentsOfFile:kAiOSDaemonPidPath
                                                          encoding:NSUTF8StringEncoding
                                                             error:nil];
            pid_t existing = (pid_t)[pidText integerValue];
            if (existing > 1) {
                kill(existing, SIGTERM);
            }
            unlink(kAiOSDaemonPidPath.UTF8String);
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
        signal(SIGTERM, handleSignal);
        signal(SIGINT, handleSignal);

        // Detach into its own session so swiping AiOS.app away does not terminate the daemon.
        setsid();

        // Best-effort Jetsam protection so iOS keeps our background daemon alive cleanly.
        AiOSBypassJetsam();

        // Write PID file for AiOS.app lifecycle management.
        NSString *pidStr = [NSString stringWithFormat:@"%d\n", getpid()];
        [pidStr writeToFile:kAiOSDaemonPidPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        chmod(kAiOSDaemonPidPath.UTF8String, 0666);

        AiOSConfig *cfg = [AiOSConfig sharedConfig];
        [cfg reload];

        // Initialize FrontBoard display layout monitor immediately for live foreground app tracking.
        [[AiOSAppControl sharedControl] startLayoutMonitor];

        gServer = [[AiOSHTTPServer alloc] initWithPort:cfg.port];
        NSError *err = nil;
        if (![gServer startWithError:&err]) {
            NSLog(@"[AiOSDaemon] Failed to start HTTP server on port %u: %@", cfg.port, err);
            unlink(kAiOSDaemonPidPath.UTF8String);
            return 1;
        }

        NSLog(@"[AiOSDaemon] Running on port %u (pid=%d)", cfg.port, getpid());
        [cfg recordAction:@"daemon_start" detail:[NSString stringWithFormat:@"Port %u (PID %d)", cfg.port, getpid()] status:@"ok"];

        CFRunLoopRun();
    }
    return 0;
}
