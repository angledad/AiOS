#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <unistd.h>

// Darwin memorystatus_control constants
#define AIOS_MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK 5
#define AIOS_MEMORYSTATUS_CMD_SET_PRIORITY_PROPERTIES 2
#define AIOS_MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT 6
#define AIOS_MEMORYSTATUS_CMD_SET_PROCESS_IS_MANAGED 12
#define AIOS_MEMORYSTATUS_CMD_SET_PROCESS_IS_FREEZABLE 18
#define AIOS_JETSAM_PRIORITY_CRITICAL 19

typedef struct {
    int32_t priority;
    uint64_t user_data;
} aios_memorystatus_priority_properties_t;

typedef int (*aios_memorystatus_control_t)(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
typedef int (*aios_proc_track_dirty_t)(pid_t pid, uint32_t flags);

static CFStringRef AiOSLoadCFStringSym(void *handle, const char *sym, CFStringRef fallback) {
    if (handle) {
        CFStringRef *ptr = (CFStringRef *)dlsym(handle, sym);
        if (ptr && *ptr) {
            return *ptr;
        }
    }
    return fallback;
}

const AiOSPrivateAPI *AiOSGetPrivateAPI(void) {
    static AiOSPrivateAPI api;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        memset(&api, 0, sizeof(api));

        void *iosurface = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_NOW | RTLD_GLOBAL);
        if (!iosurface) {
            iosurface = dlopen("/System/Library/PrivateFrameworks/IOSurface.framework/IOSurface", RTLD_NOW | RTLD_GLOBAL);
        }
        if (iosurface) {
            api.IOSurfaceAlignProperty = dlsym(iosurface, "IOSurfaceAlignProperty");
            api.IOSurfaceCreate = dlsym(iosurface, "IOSurfaceCreate");
            api.IOSurfaceLock = dlsym(iosurface, "IOSurfaceLock");
            api.IOSurfaceUnlock = dlsym(iosurface, "IOSurfaceUnlock");
            api.IOSurfaceGetBaseAddress = dlsym(iosurface, "IOSurfaceGetBaseAddress");
            api.IOSurfaceGetBytesPerRow = dlsym(iosurface, "IOSurfaceGetBytesPerRow");
            api.IOSurfaceGetWidth = dlsym(iosurface, "IOSurfaceGetWidth");
            api.IOSurfaceGetHeight = dlsym(iosurface, "IOSurfaceGetHeight");
        }
        api.kIOSurfaceWidth = AiOSLoadCFStringSym(iosurface, "kIOSurfaceWidth", CFSTR("IOSurfaceWidth"));
        api.kIOSurfaceHeight = AiOSLoadCFStringSym(iosurface, "kIOSurfaceHeight", CFSTR("IOSurfaceHeight"));
        api.kIOSurfaceBytesPerElement = AiOSLoadCFStringSym(iosurface, "kIOSurfaceBytesPerElement", CFSTR("IOSurfaceBytesPerElement"));
        api.kIOSurfaceBytesPerRow = AiOSLoadCFStringSym(iosurface, "kIOSurfaceBytesPerRow", CFSTR("IOSurfaceBytesPerRow"));
        api.kIOSurfacePixelFormat = AiOSLoadCFStringSym(iosurface, "kIOSurfacePixelFormat", CFSTR("IOSurfacePixelFormat"));
        api.kIOSurfaceAllocSize = AiOSLoadCFStringSym(iosurface, "kIOSurfaceAllocSize", CFSTR("IOSurfaceAllocSize"));
        api.kIOSurfaceColorSpace = AiOSLoadCFStringSym(iosurface, "kIOSurfaceColorSpace", CFSTR("IOSurfaceColorSpace"));

        void *accel = dlopen("/System/Library/PrivateFrameworks/IOSurfaceAccelerator.framework/IOSurfaceAccelerator", RTLD_NOW);
        if (accel) {
            api.IOSurfaceAcceleratorCreate = dlsym(accel, "IOSurfaceAcceleratorCreate");
            api.IOSurfaceAcceleratorGetRunLoopSource = dlsym(accel, "IOSurfaceAcceleratorGetRunLoopSource");
            api.IOSurfaceAcceleratorTransferSurface = dlsym(accel, "IOSurfaceAcceleratorTransferSurface");
        }

        void *quartz = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW | RTLD_GLOBAL);
        api.CARenderServerRenderDisplay = dlsym(quartz ?: RTLD_DEFAULT, "CARenderServerRenderDisplay");
        api.CARenderServerGetDirtyFrameCount = dlsym(quartz ?: RTLD_DEFAULT, "CARenderServerGetDirtyFrameCount");

        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_GLOBAL);
        if (iokit) {
            api.IOHIDEventSystemClientCreate = dlsym(iokit, "IOHIDEventSystemClientCreate");
            api.IOHIDEventSystemClientDispatchEvent = dlsym(iokit, "IOHIDEventSystemClientDispatchEvent");
            api.IOHIDEventCreateDigitizerEvent = dlsym(iokit, "IOHIDEventCreateDigitizerEvent");
            api.IOHIDEventCreateDigitizerFingerEvent = dlsym(iokit, "IOHIDEventCreateDigitizerFingerEvent");
            api.IOHIDEventCreateKeyboardEvent = dlsym(iokit, "IOHIDEventCreateKeyboardEvent");
            api.IOHIDEventAppendEvent = dlsym(iokit, "IOHIDEventAppendEvent");
            api.IOHIDEventSetIntegerValue = dlsym(iokit, "IOHIDEventSetIntegerValue");
            api.IOHIDEventSetFloatValue = dlsym(iokit, "IOHIDEventSetFloatValue");
            api.IOHIDEventSetSenderID = dlsym(iokit, "IOHIDEventSetSenderID");
        }

        void *sbs = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW);
        if (sbs) {
            api.SBSSpringBoardServerPort = dlsym(sbs, "SBSSpringBoardServerPort");
            api.SBGetScreenLockStatus = dlsym(sbs, "SBGetScreenLockStatus");
            api.SBSCopyFrontmostApplicationDisplayIdentifier = dlsym(sbs, "SBSCopyFrontmostApplicationDisplayIdentifier");
            api.SBSLaunchApplication = dlsym(sbs, "SBSLaunchApplicationWithIdentifierAndURLAndLaunchOptions");
        }

        void *bks = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW);
        if (bks) {
            api.BKSTerminateApplication = dlsym(bks, "BKSTerminateApplicationForReasonAndReportWithDescription");
        }

        void *mg = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_NOW);
        if (mg) {
            api.MGCopyAnswer = dlsym(mg, "MGCopyAnswer");
        }

        api.set_persona_np = dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
        api.set_persona_uid_np = dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
        api.set_persona_gid_np = dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");
    });
    return &api;
}

void AiOSBypassJetsam(void) {
    pid_t me = getpid();
    aios_memorystatus_control_t ms_ctrl = (aios_memorystatus_control_t)dlsym(RTLD_DEFAULT, "memorystatus_control");
    if (ms_ctrl) {
        aios_memorystatus_priority_properties_t props = { AIOS_JETSAM_PRIORITY_CRITICAL, 0 };
        ms_ctrl(AIOS_MEMORYSTATUS_CMD_SET_PRIORITY_PROPERTIES, me, 0, &props, sizeof(props));
        ms_ctrl(AIOS_MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK, me, (uint32_t)-1, NULL, 0);
        ms_ctrl(AIOS_MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT, me, 512, NULL, 0);
        ms_ctrl(AIOS_MEMORYSTATUS_CMD_SET_PROCESS_IS_MANAGED, me, 0, NULL, 0);
        ms_ctrl(AIOS_MEMORYSTATUS_CMD_SET_PROCESS_IS_FREEZABLE, me, 0, NULL, 0);
    }
    aios_proc_track_dirty_t track_dirty = (aios_proc_track_dirty_t)dlsym(RTLD_DEFAULT, "proc_track_dirty");
    if (track_dirty) {
        track_dirty(me, 0);
    }
}

id _Nullable AiOSCopyGestaltValue(NSString *key) {
    const AiOSPrivateAPI *api = AiOSGetPrivateAPI();
    if (!api->MGCopyAnswer || key.length == 0) {
        return nil;
    }
    CFPropertyListRef val = api->MGCopyAnswer((__bridge CFStringRef)key);
    if (!val) return nil;
    return CFBridgingRelease(val);
}

void AiOSGetDisplayMetrics(NSInteger *outPixelWidth, NSInteger *outPixelHeight, CGFloat *outScale) {
    NSInteger w = 0;
    NSInteger h = 0;
    CGFloat s = 0.0;

    // 1. Check environment variables passed by AiOS UI App when spawning daemon
    NSDictionary *env = [[NSProcessInfo processInfo] environment];
    if (env[@"AIOS_SCREEN_WIDTH"] && env[@"AIOS_SCREEN_HEIGHT"] && env[@"AIOS_SCREEN_SCALE"]) {
        w = [env[@"AIOS_SCREEN_WIDTH"] integerValue];
        h = [env[@"AIOS_SCREEN_HEIGHT"] integerValue];
        s = [env[@"AIOS_SCREEN_SCALE"] doubleValue];
    }

    // 2. MobileGestalt (works reliably inside headless root daemons)
    if (w <= 0 || h <= 0 || s <= 0) {
        id mgW = AiOSCopyGestaltValue(@"main-screen-width");
        id mgH = AiOSCopyGestaltValue(@"main-screen-height");
        id mgS = AiOSCopyGestaltValue(@"main-screen-scale");
        if ([mgW isKindOfClass:[NSNumber class]]) w = [mgW integerValue];
        if ([mgH isKindOfClass:[NSNumber class]]) h = [mgH integerValue];
        if ([mgS isKindOfClass:[NSNumber class]]) s = [mgS doubleValue];
    }

    // 3. Fallback to UIScreen (when running inside UI app or UIKit-initialized context)
    if (w <= 0 || h <= 0 || s <= 0) {
        UIScreen *scr = [UIScreen mainScreen];
        if (scr) {
            CGRect nb = scr.nativeBounds;
            if (nb.size.width > 0 && nb.size.height > 0) {
                w = (NSInteger)llround(nb.size.width);
                h = (NSInteger)llround(nb.size.height);
                s = scr.nativeScale > 0 ? scr.nativeScale : scr.scale;
            }
        }
    }

    // 4. Safe iPhone fallback
    if (w <= 0 || h <= 0) {
        w = 1170;
        h = 2532;
    }
    if (s <= 0) {
        s = 3.0;
    }

    if (outPixelWidth) *outPixelWidth = w;
    if (outPixelHeight) *outPixelHeight = h;
    if (outScale) *outScale = s;
}
