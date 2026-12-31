#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <spawn.h>

NS_ASSUME_NONNULL_BEGIN

// --- Opaque Private Types ---
typedef struct __IOSurface *AiOSIOSurfaceRef;
typedef struct __IOSurfaceAccelerator *AiOSIOSurfaceAcceleratorRef;
typedef struct __IOHIDEvent *AiOSIOHIDEventRef;
typedef struct __IOHIDEventSystemClient *AiOSIOHIDEventSystemClientRef;

// --- IOHID Constants (arm64 iOS 16) ---
enum {
    kAiOSHIDEventOptionNone = 0,
    kAiOSHIDDigitizerTransducerTypeHand = 3,
    kAiOSHIDDigitizerTransducerTypeFinger = 2,

    kAiOSHIDDigitizerEventRange = 1 << 0,
    kAiOSHIDDigitizerEventTouch = 1 << 1,
    kAiOSHIDDigitizerEventPosition = 1 << 2,
    kAiOSHIDDigitizerEventAttribute = 1 << 6,
    kAiOSHIDDigitizerEventCancel = 1 << 7,

    kAiOSHIDEventTypeNULL = 0,
    kAiOSHIDEventTypeKeyboard = 3,
    kAiOSHIDEventTypeDigitizer = 11,

    kAiOSHIDEventFieldIsBuiltIn = (kAiOSHIDEventTypeNULL << 16) + 4,
    kAiOSHIDEventFieldDigitizerMajorRadius = (kAiOSHIDEventTypeDigitizer << 16) + 20,
    kAiOSHIDEventFieldDigitizerMinorRadius = (kAiOSHIDEventTypeDigitizer << 16) + 21,
    kAiOSHIDEventFieldDigitizerIsDisplayIntegrated = (kAiOSHIDEventTypeDigitizer << 16) + 25,

    kAiOSIOSurfaceLockReadOnly = 0x00000001,
};

// --- Function Pointer Typedefs ---
typedef size_t (*AiOS_IOSurfaceAlignProperty_t)(CFStringRef property, size_t value);
typedef AiOSIOSurfaceRef _Nullable (*AiOS_IOSurfaceCreate_t)(CFDictionaryRef properties);
typedef int32_t (*AiOS_IOSurfaceLock_t)(AiOSIOSurfaceRef surface, uint32_t options, uint32_t *_Nullable seed);
typedef int32_t (*AiOS_IOSurfaceUnlock_t)(AiOSIOSurfaceRef surface, uint32_t options, uint32_t *_Nullable seed);
typedef void *_Nullable (*AiOS_IOSurfaceGetBaseAddress_t)(AiOSIOSurfaceRef surface);
typedef size_t (*AiOS_IOSurfaceGetBytesPerRow_t)(AiOSIOSurfaceRef surface);
typedef size_t (*AiOS_IOSurfaceGetWidth_t)(AiOSIOSurfaceRef surface);
typedef size_t (*AiOS_IOSurfaceGetHeight_t)(AiOSIOSurfaceRef surface);

typedef int32_t (*AiOS_IOSurfaceAcceleratorCreate_t)(CFAllocatorRef _Nullable, CFDictionaryRef _Nullable, AiOSIOSurfaceAcceleratorRef _Nullable *_Nonnull);
typedef CFRunLoopSourceRef _Nullable (*AiOS_IOSurfaceAcceleratorGetRunLoopSource_t)(AiOSIOSurfaceAcceleratorRef);
typedef int32_t (*AiOS_IOSurfaceAcceleratorTransferSurface_t)(AiOSIOSurfaceAcceleratorRef, AiOSIOSurfaceRef, AiOSIOSurfaceRef, void *_Nullable, void *_Nullable, void *_Nullable, void *_Nullable);

typedef void (*AiOS_CARenderServerRenderDisplay_t)(kern_return_t port, CFStringRef displayName, AiOSIOSurfaceRef surface, int x, int y);
typedef CFIndex (*AiOS_CARenderServerGetDirtyFrameCount_t)(void *_Nullable);

typedef AiOSIOHIDEventSystemClientRef _Nullable (*AiOS_IOHIDEventSystemClientCreate_t)(CFAllocatorRef _Nullable);
typedef void (*AiOS_IOHIDEventSystemClientDispatchEvent_t)(AiOSIOHIDEventSystemClientRef, AiOSIOHIDEventRef);
typedef AiOSIOHIDEventRef _Nullable (*AiOS_IOHIDEventCreateDigitizerEvent_t)(
    CFAllocatorRef _Nullable allocator, uint64_t timestamp,
    uint32_t transducerType, uint32_t index, uint32_t identity,
    uint32_t eventMask, uint32_t buttonMask,
    double x, double y, double z,
    double tipPressure, double twist,
    Boolean range, Boolean touch, uint32_t options);
typedef AiOSIOHIDEventRef _Nullable (*AiOS_IOHIDEventCreateDigitizerFingerEvent_t)(
    CFAllocatorRef _Nullable allocator, uint64_t timestamp,
    uint32_t index, uint32_t identity, uint32_t eventMask,
    double x, double y, double z,
    double tipPressure, double twist,
    Boolean range, Boolean touch, uint32_t options);
typedef AiOSIOHIDEventRef _Nullable (*AiOS_IOHIDEventCreateKeyboardEvent_t)(
    CFAllocatorRef _Nullable allocator, uint64_t timestamp,
    uint32_t usagePage, uint32_t usage, Boolean down, uint32_t options);
typedef void (*AiOS_IOHIDEventAppendEvent_t)(AiOSIOHIDEventRef parent, AiOSIOHIDEventRef child, uint32_t options);
typedef void (*AiOS_IOHIDEventSetIntegerValue_t)(AiOSIOHIDEventRef event, uint32_t field, CFIndex value);
typedef void (*AiOS_IOHIDEventSetFloatValue_t)(AiOSIOHIDEventRef event, uint32_t field, double value);
typedef void (*AiOS_IOHIDEventSetSenderID_t)(AiOSIOHIDEventRef event, uint64_t senderID);

typedef mach_port_t (*AiOS_SBSSpringBoardServerPort_t)(void);
typedef void (*AiOS_SBGetScreenLockStatus_t)(mach_port_t port, Boolean *lockStatus, Boolean *passcodeEnabled);
typedef CFStringRef _Nullable (*AiOS_SBSCopyFrontmostApplicationDisplayIdentifier_t)(void);
typedef int (*AiOS_SBSLaunchApplication_t)(CFStringRef bundleId, CFURLRef _Nullable url, CFDictionaryRef _Nullable appOptions, CFDictionaryRef _Nullable launchOptions, Boolean suspended);
typedef void (*AiOS_BKSTerminateApplication_t)(CFStringRef bundleId, int reason, Boolean report, CFStringRef _Nullable description);
typedef CFPropertyListRef _Nullable (*AiOS_MGCopyAnswer_t)(CFStringRef question);

typedef int (*AiOS_posix_spawnattr_set_persona_np_t)(posix_spawnattr_t *attr, uid_t persona_id, uint32_t flags);
typedef int (*AiOS_posix_spawnattr_set_persona_uid_np_t)(posix_spawnattr_t *attr, uid_t uid);
typedef int (*AiOS_posix_spawnattr_set_persona_gid_np_t)(posix_spawnattr_t *attr, gid_t gid);

typedef struct {
    // IOSurface
    AiOS_IOSurfaceAlignProperty_t IOSurfaceAlignProperty;
    AiOS_IOSurfaceCreate_t IOSurfaceCreate;
    AiOS_IOSurfaceLock_t IOSurfaceLock;
    AiOS_IOSurfaceUnlock_t IOSurfaceUnlock;
    AiOS_IOSurfaceGetBaseAddress_t IOSurfaceGetBaseAddress;
    AiOS_IOSurfaceGetBytesPerRow_t IOSurfaceGetBytesPerRow;
    AiOS_IOSurfaceGetWidth_t IOSurfaceGetWidth;
    AiOS_IOSurfaceGetHeight_t IOSurfaceGetHeight;

    CFStringRef _Nullable kIOSurfaceWidth;
    CFStringRef _Nullable kIOSurfaceHeight;
    CFStringRef _Nullable kIOSurfaceBytesPerElement;
    CFStringRef _Nullable kIOSurfaceBytesPerRow;
    CFStringRef _Nullable kIOSurfacePixelFormat;
    CFStringRef _Nullable kIOSurfaceAllocSize;
    CFStringRef _Nullable kIOSurfaceColorSpace;

    // IOSurfaceAccelerator
    AiOS_IOSurfaceAcceleratorCreate_t IOSurfaceAcceleratorCreate;
    AiOS_IOSurfaceAcceleratorGetRunLoopSource_t IOSurfaceAcceleratorGetRunLoopSource;
    AiOS_IOSurfaceAcceleratorTransferSurface_t IOSurfaceAcceleratorTransferSurface;

    // QuartzCore
    AiOS_CARenderServerRenderDisplay_t CARenderServerRenderDisplay;
    AiOS_CARenderServerGetDirtyFrameCount_t CARenderServerGetDirtyFrameCount;

    // IOHID
    AiOS_IOHIDEventSystemClientCreate_t IOHIDEventSystemClientCreate;
    AiOS_IOHIDEventSystemClientDispatchEvent_t IOHIDEventSystemClientDispatchEvent;
    AiOS_IOHIDEventCreateDigitizerEvent_t IOHIDEventCreateDigitizerEvent;
    AiOS_IOHIDEventCreateDigitizerFingerEvent_t IOHIDEventCreateDigitizerFingerEvent;
    AiOS_IOHIDEventCreateKeyboardEvent_t IOHIDEventCreateKeyboardEvent;
    AiOS_IOHIDEventAppendEvent_t IOHIDEventAppendEvent;
    AiOS_IOHIDEventSetIntegerValue_t IOHIDEventSetIntegerValue;
    AiOS_IOHIDEventSetFloatValue_t IOHIDEventSetFloatValue;
    AiOS_IOHIDEventSetSenderID_t IOHIDEventSetSenderID;

    // SpringBoard & BackBoard
    AiOS_SBSSpringBoardServerPort_t SBSSpringBoardServerPort;
    AiOS_SBGetScreenLockStatus_t SBGetScreenLockStatus;
    AiOS_SBSCopyFrontmostApplicationDisplayIdentifier_t SBSCopyFrontmostApplicationDisplayIdentifier;
    AiOS_SBSLaunchApplication_t SBSLaunchApplication;
    AiOS_BKSTerminateApplication_t BKSTerminateApplication;

    // MobileGestalt
    AiOS_MGCopyAnswer_t MGCopyAnswer;

    // Persona spawn
    AiOS_posix_spawnattr_set_persona_np_t set_persona_np;
    AiOS_posix_spawnattr_set_persona_uid_np_t set_persona_uid_np;
    AiOS_posix_spawnattr_set_persona_gid_np_t set_persona_gid_np;
} AiOSPrivateAPI;

/// Returns the lazily-initialized table of dynamically loaded private symbols.
const AiOSPrivateAPI *AiOSGetPrivateAPI(void);

/// Attempts to raise Jetsam limits for the current daemon process (best-effort, non-fatal).
void AiOSBypassJetsam(void);

/// Reads exact display pixel dimensions & scale using env override -> MobileGestalt -> UIScreen fallback.
void AiOSGetDisplayMetrics(NSInteger *outPixelWidth, NSInteger *outPixelHeight, CGFloat *outScale);

/// Reads a MobileGestalt string/number value safely.
id _Nullable AiOSCopyGestaltValue(NSString *key);

NS_ASSUME_NONNULL_END
