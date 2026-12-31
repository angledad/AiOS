#import "AiOSAccessibilityEngine.h"
#import "AiOSHIDInput.h"
#import "AiOSPrivateAPIs.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef Boolean (*AiOS_AXSGetBool_t)(void);
typedef void (*AiOS_AXSSetBool_t)(Boolean);

@interface AiOSAccessibilityEngine ()
@property (nonatomic, strong) NSLock *axLock;
@property (nonatomic, assign) BOOL initialized;
@property (nonatomic, assign) BOOL axRuntimeLoaded;
@property (nonatomic, assign) BOOL appAxEnabled;
@property (nonatomic, assign) BOOL automationEnabled;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *refToElement;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *refToMeta;
@end

@implementation AiOSAccessibilityEngine

+ (instancetype)sharedEngine {
    static AiOSAccessibilityEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _axLock = [[NSLock alloc] init];
        _refToElement = [NSMutableDictionary dictionary];
        _refToMeta = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)ensureInitialized {
    [self.axLock lock];
    @try {
        if (self.initialized) {
            return self.axRuntimeLoaded;
        }
        self.initialized = YES;

        // 1. Enable system application accessibility & automation vending via libAccessibility.dylib
        void *libAx = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW | RTLD_GLOBAL);
        if (libAx) {
            AiOS_AXSSetBool_t setAppAx = (AiOS_AXSSetBool_t)dlsym(libAx, "_AXSApplicationAccessibilitySetEnabled");
            AiOS_AXSGetBool_t getAppAx = (AiOS_AXSGetBool_t)dlsym(libAx, "_AXSApplicationAccessibilityEnabled");
            AiOS_AXSSetBool_t setAuto = (AiOS_AXSSetBool_t)dlsym(libAx, "_AXSSetAutomationEnabled");
            AiOS_AXSGetBool_t getAuto = (AiOS_AXSGetBool_t)dlsym(libAx, "_AXSAutomationEnabled");

            if (setAppAx) setAppAx(true);
            if (setAuto) setAuto(true);

            self.appAxEnabled = getAppAx ? (getAppAx() ? YES : NO) : (setAppAx != NULL);
            self.automationEnabled = getAuto ? (getAuto() ? YES : NO) : (setAuto != NULL);
        }

        // 2. Load AXRuntime.framework
        void *axrt = dlopen("/System/Library/PrivateFrameworks/AXRuntime.framework/AXRuntime", RTLD_NOW | RTLD_GLOBAL);
        self.axRuntimeLoaded = (axrt != NULL && NSClassFromString(@"AXElement") != nil);
        return self.axRuntimeLoaded;
    } @finally {
        [self.axLock unlock];
    }
}

- (NSDictionary *)setAccessibilityEnabled:(BOOL)enabled {
    [self.axLock lock];
    @try {
        void *libAx = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW | RTLD_GLOBAL);
        if (libAx) {
            AiOS_AXSSetBool_t setAppAx = (AiOS_AXSSetBool_t)dlsym(libAx, "_AXSApplicationAccessibilitySetEnabled");
            AiOS_AXSGetBool_t getAppAx = (AiOS_AXSGetBool_t)dlsym(libAx, "_AXSApplicationAccessibilityEnabled");
            AiOS_AXSSetBool_t setAuto = (AiOS_AXSSetBool_t)dlsym(libAx, "_AXSSetAutomationEnabled");
            AiOS_AXSGetBool_t getAuto = (AiOS_AXSGetBool_t)dlsym(libAx, "_AXSAutomationEnabled");

            if (setAppAx) setAppAx(enabled ? true : false);
            if (setAuto) setAuto(enabled ? true : false);

            self.appAxEnabled = getAppAx ? (getAppAx() ? YES : NO) : enabled;
            self.automationEnabled = getAuto ? (getAuto() ? YES : NO) : enabled;
            if (!enabled) {
                self.initialized = NO;
            }
        }
    } @finally {
        [self.axLock unlock];
    }
    return [self accessibilityStatus];
}

- (NSDictionary *)accessibilityStatus {
    return @{
        @"ok": @YES,
        @"axRuntimeLoaded": @(self.axRuntimeLoaded),
        @"appAxEnabled": @(self.appAxEnabled),
        @"automationEnabled": @(self.automationEnabled),
    };
}

#pragma mark - Safe Runtime Helpers

- (nullable id)callObj:(id)target sel:(NSString *)selName {
    if (!target) return nil;
    SEL s = NSSelectorFromString(selName);
    if (![target respondsToSelector:s]) return nil;
    @try {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        return fn(target, s);
    } @catch (NSException *ignored) {
        return nil;
    }
}

- (BOOL)callBool:(id)target sel:(NSString *)selName defaultVal:(BOOL)defVal {
    if (!target) return defVal;
    SEL s = NSSelectorFromString(selName);
    if (![target respondsToSelector:s]) return defVal;
    @try {
        BOOL (*fn)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        return fn(target, s);
    } @catch (NSException *ignored) {
        return defVal;
    }
}

- (int)callInt:(id)target sel:(NSString *)selName {
    if (!target) return 0;
    SEL s = NSSelectorFromString(selName);
    if (![target respondsToSelector:s]) return 0;
    @try {
        int (*fn)(id, SEL) = (int (*)(id, SEL))objc_msgSend;
        return fn(target, s);
    } @catch (NSException *ignored) {
        return 0;
    }
}

- (uint64_t)callUInt64:(id)target sel:(NSString *)selName {
    if (!target) return 0;
    SEL s = NSSelectorFromString(selName);
    if (![target respondsToSelector:s]) return 0;
    @try {
        uint64_t (*fn)(id, SEL) = (uint64_t (*)(id, SEL))objc_msgSend;
        return fn(target, s);
    } @catch (NSException *ignored) {
        return 0;
    }
}

- (CGRect)callRect:(id)target sel:(NSString *)selName {
    if (!target) return CGRectZero;
    SEL s = NSSelectorFromString(selName);
    if (![target respondsToSelector:s]) return CGRectZero;
    @try {
        CGRect (*fn)(id, SEL) = (CGRect (*)(id, SEL))objc_msgSend;
        return fn(target, s);
    } @catch (NSException *ignored) {
        return CGRectZero;
    }
}

- (nullable id)systemWideElement {
    if (![self ensureInitialized]) return nil;
    Class cls = NSClassFromString(@"AXElement");
    if (!cls) return nil;
    return [self callObj:cls sel:@"systemWideElement"];
}

- (nullable id)resolveForegroundAppElement:(NSArray *_Nullable *_Nullable)outAllApps {
    id sysWide = [self systemWideElement];
    if (!sysWide) return nil;

    NSArray *apps = [self callObj:sysWide sel:@"currentApplicationsIgnoringSiri"];
    if (![apps isKindOfClass:[NSArray class]] || apps.count == 0) {
        apps = [self callObj:sysWide sel:@"currentApplications"];
    }
    if (outAllApps && [apps isKindOfClass:[NSArray class]]) {
        *outAllApps = apps;
    }

    // 1. Prefer non-SpringBoard app from currentApplications list if available.
    if ([apps isKindOfClass:[NSArray class]]) {
        for (id a in apps) {
            NSString *bid = [self callObj:a sel:@"bundleId"];
            if ([bid isKindOfClass:[NSString class]] && bid.length > 0 && ![bid isEqualToString:@"com.apple.springboard"]) {
                return a;
            }
        }
    }

    // 2. Hit-test the center of the display to grab the true foreground app window
    //    (bypasses SpringBoard status bar overlay returning pid 32 on iOS 16).
    NSInteger pxW = 0, pxH = 0;
    CGFloat scale = 3.0;
    AiOSGetDisplayMetrics(&pxW, &pxH, &scale);
    CGFloat logW = pxW / scale;
    CGFloat logH = pxH / scale;

    Class axElemCls = NSClassFromString(@"AXElement");
    Class axUiCls = NSClassFromString(@"AXUIElement");
    SEL atSel = NSSelectorFromString(@"elementAtCoordinate:withVisualPadding:");
    SEL uiAppAtSel = NSSelectorFromString(@"uiApplicationAtCoordinate:");
    SEL wrapUiSel = NSSelectorFromString(@"elementWithUIElement:");

    CGPoint probePoints[4] = {
        CGPointMake(logW * 0.5, logH * 0.5),
        CGPointMake(logW * 0.5, logH * 0.35),
        CGPointMake(pxW * 0.5, pxH * 0.5),
        CGPointMake(pxW * 0.5, pxH * 0.35),
    };

    for (int i = 0; i < 4; i++) {
        if (axElemCls && [axElemCls respondsToSelector:atSel]) {
            id (*atFn)(id, SEL, CGPoint, BOOL) = (id (*)(id, SEL, CGPoint, BOOL))objc_msgSend;
            id hit = atFn(axElemCls, atSel, probePoints[i], NO);
            if (hit) {
                id hitApp = [self callObj:hit sel:@"application"];
                NSString *bid = [self callObj:hitApp sel:@"bundleId"];
                if (hitApp && [bid isKindOfClass:[NSString class]] && bid.length > 0 &&
                    ![bid isEqualToString:@"com.apple.springboard"]) {
                    return hitApp;
                }
            }
        }
        if (axUiCls && [axUiCls respondsToSelector:uiAppAtSel] && axElemCls && [axElemCls respondsToSelector:wrapUiSel]) {
            id (*uiAppFn)(id, SEL, CGPoint) = (id (*)(id, SEL, CGPoint))objc_msgSend;
            id uiApp = uiAppFn(axUiCls, uiAppAtSel, probePoints[i]);
            if (uiApp) {
                id (*wrapFn)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
                id wrapped = wrapFn(axElemCls, wrapUiSel, uiApp);
                NSString *bid = [self callObj:wrapped sel:@"bundleId"];
                if (wrapped && [bid isKindOfClass:[NSString class]] && bid.length > 0 &&
                    ![bid isEqualToString:@"com.apple.springboard"]) {
                    return wrapped;
                }
            }
        }
    }

    // 3. Fall back to currentApplication (e.g., Home Screen / Lock Screen = SpringBoard).
    id cur = [self callObj:sysWide sel:@"currentApplication"];
    if (cur) return cur;

    if ([apps isKindOfClass:[NSArray class]] && apps.count > 0) {
        return apps.firstObject;
    }
    return [self callObj:sysWide sel:@"springBoardApplication"];
}

- (nullable NSString *)currentForegroundBundleId {
    if (![self ensureInitialized]) return nil;
    id app = [self resolveForegroundAppElement:NULL];
    if (!app) return nil;
    id bid = [self callObj:app sel:@"bundleId"];
    if ([bid isKindOfClass:[NSString class]] && [(NSString *)bid length] > 0) {
        return (NSString *)bid;
    }
    return nil;
}

#pragma mark - Trait & Frame Normalization

- (NSString *)roleForTraits:(uint64_t)traits hasTextEntry:(BOOL)hasTextEntry value:(nullable NSString *)val {
    if (traits & UIAccessibilityTraitSearchField) return @"search";
    if (hasTextEntry) return @"textfield";
    if (traits & UIAccessibilityTraitHeader) return @"header";
    if (traits & UIAccessibilityTraitLink) return @"link";
    if (traits & UIAccessibilityTraitAdjustable) return @"adjustable";
    if (traits & UIAccessibilityTraitKeyboardKey) return @"key";
    if (traits & UIAccessibilityTraitButton) {
        // iOS UISwitch reports Button trait + value "0" or "1" (or private toggle bit)
        if ([val isEqualToString:@"0"] || [val isEqualToString:@"1"] || (traits & (1ULL << 53))) {
            return @"switch";
        }
        return @"button";
    }
    if (traits & UIAccessibilityTraitTabBar) return @"tabbar";
    if (traits & UIAccessibilityTraitImage) return @"image";
    if (traits & UIAccessibilityTraitStaticText) return @"text";
    return @"element";
}

- (BOOL)isInteractiveRole:(NSString *)role traits:(uint64_t)traits canActivate:(BOOL)canActivate {
    if (canActivate) return YES;
    if ([@[@"button", @"switch", @"textfield", @"search", @"link", @"adjustable", @"key"] containsObject:role]) {
        return YES;
    }
    if (traits & (UIAccessibilityTraitButton | UIAccessibilityTraitLink | UIAccessibilityTraitSearchField | UIAccessibilityTraitAdjustable)) {
        return YES;
    }
    return NO;
}

- (CGRect)normalizeFrameToLogical:(CGRect)rawFrame logicalSize:(CGSize)logicalSize scale:(CGFloat)scale {
    if (CGRectIsEmpty(rawFrame) || CGRectIsNull(rawFrame)) return CGRectZero;
    // AXRuntime may return frames in either logical points or backing pixels depending on context.
    BOOL looksLikePixels = (CGRectGetMaxX(rawFrame) > logicalSize.width * 1.35) ||
                           (CGRectGetMaxY(rawFrame) > logicalSize.height * 1.35);
    if (looksLikePixels && scale > 1.0) {
        return CGRectMake(rawFrame.origin.x / scale,
                          rawFrame.origin.y / scale,
                          rawFrame.size.width / scale,
                          rawFrame.size.height / scale);
    }
    return rawFrame;
}

- (nullable NSDictionary *)serializeElement:(id)el
                                      ref:(NSString *)ref
                              logicalSize:(CGSize)logicalSize
                                    scale:(CGFloat)scale
                                 minValid:(BOOL)minValid {
    if (!el) return nil;

    NSString *label = [self callObj:el sel:@"label"];
    if (![label isKindOfClass:[NSString class]]) label = @"";
    NSString *value = [self callObj:el sel:@"value"];
    if (![value isKindOfClass:[NSString class]]) value = @"";
    NSString *hint = [self callObj:el sel:@"hint"];
    if (![hint isKindOfClass:[NSString class]]) hint = @"";
    NSString *identifier = [self callObj:el sel:@"identifier"];
    if (![identifier isKindOfClass:[NSString class]]) identifier = @"";

    uint64_t traits = [self callUInt64:el sel:@"traits"];
    BOOL hasTextEntry = [self callBool:el sel:@"hasTextEntry" defaultVal:NO];
    BOOL canActivate = [self callBool:el sel:@"canPerformActivate" defaultVal:NO];
    BOOL enabled = ((traits & UIAccessibilityTraitNotEnabled) == 0);
    BOOL selected = ((traits & UIAccessibilityTraitSelected) != 0);

    CGRect rawFrame = [self callRect:el sel:@"visibleFrame"];
    if (CGRectIsEmpty(rawFrame)) {
        rawFrame = [self callRect:el sel:@"frame"];
    }
    CGRect box = [self normalizeFrameToLogical:rawFrame logicalSize:logicalSize scale:scale];

    // Drop off-screen or zero-size ghost nodes when scanning whole UI trees.
    if (minValid) {
        if (box.size.width < 2.0 || box.size.height < 2.0) return nil;
        if (CGRectGetMaxX(box) < 0 || CGRectGetMaxY(box) < 0 ||
            box.origin.x > logicalSize.width + 4 || box.origin.y > logicalSize.height + 4) {
            return nil;
        }
    }

    NSString *role = [self roleForTraits:traits hasTextEntry:hasTextEntry value:value];
    BOOL interactive = [self isInteractiveRole:role traits:traits canActivate:canActivate];

    if (minValid && label.length == 0 && value.length == 0 && identifier.length == 0 && !interactive) {
        return nil;
    }

    CGFloat cx = box.origin.x + box.size.width * 0.5;
    CGFloat cy = box.origin.y + box.size.height * 0.5;

    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:@{
        @"ref": ref,
        @"role": role,
        @"interactive": @(interactive),
        @"enabled": @(enabled),
        @"box": @{
            @"x": @(round(box.origin.x * 10.0) / 10.0),
            @"y": @(round(box.origin.y * 10.0) / 10.0),
            @"w": @(round(box.size.width * 10.0) / 10.0),
            @"h": @(round(box.size.height * 10.0) / 10.0),
        },
        @"center": @{
            @"x": @(round(cx * 10.0) / 10.0),
            @"y": @(round(cy * 10.0) / 10.0),
        },
    }];
    if (label.length > 0) d[@"label"] = label;
    if (value.length > 0) d[@"value"] = value;
    if (hint.length > 0) d[@"hint"] = hint;
    if (identifier.length > 0) d[@"identifier"] = identifier;
    if (selected) d[@"selected"] = @YES;
    if (hasTextEntry) d[@"editable"] = @YES;

    return d;
}

#pragma mark - Element Collection

- (NSArray *)collectRawElementsFromApp:(id)app
                              maxNodes:(NSUInteger)maxNodes
                           outStrategy:(NSString **)outStrategy {
    if (!app) return @[];

    // Strategy 1: visibleElements (fast, pre-flattened on-screen accessible elements)
    NSArray *visible = [self callObj:app sel:@"visibleElements"];
    if ([visible isKindOfClass:[NSArray class]] && visible.count > 0) {
        if (outStrategy) *outStrategy = @"visibleElements";
        return visible;
    }

    // Strategy 2: explorerElements (VoiceOver exploration order)
    NSArray *explorer = [self callObj:app sel:@"explorerElements"];
    if ([explorer isKindOfClass:[NSArray class]] && explorer.count > 0) {
        if (outStrategy) *outStrategy = @"explorerElements";
        return explorer;
    }

    // Strategy 3: nextElementsWithCount: traversal starting from firstElementInApplication
    SEL nextSel = NSSelectorFromString(@"nextElementsWithCount:");
    id first = [self callObj:app sel:@"firstElementInApplication"];
    if (first && [first respondsToSelector:nextSel]) {
        NSMutableArray *list = [NSMutableArray arrayWithObject:first];
        NSArray *(*nextFn)(id, SEL, unsigned long long) = (NSArray *(*)(id, SEL, unsigned long long))objc_msgSend;
        NSArray *more = nextFn(first, nextSel, (unsigned long long)MIN(maxNodes, (NSUInteger)150));
        if ([more isKindOfClass:[NSArray class]] && more.count > 0) {
            [list addObjectsFromArray:more];
        }
        if (list.count > 0) {
            if (outStrategy) *outStrategy = @"nextElements";
            return list;
        }
    }

    // Strategy 4: BFS over children
    NSMutableArray *collected = [NSMutableArray array];
    NSMutableArray *queue = [NSMutableArray array];
    NSArray *rootChildren = [self callObj:app sel:@"children"];
    if ([rootChildren isKindOfClass:[NSArray class]]) {
        [queue addObjectsFromArray:rootChildren];
    }
    NSUInteger cursor = 0;
    while (cursor < queue.count && collected.count < maxNodes * 2) {
        id node = queue[cursor++];
        [collected addObject:node];
        NSArray *kids = [self callObj:node sel:@"children"];
        if ([kids isKindOfClass:[NSArray class]] && kids.count > 0 && queue.count < maxNodes * 3) {
            [queue addObjectsFromArray:kids];
        }
    }
    if (outStrategy) *outStrategy = collected.count > 0 ? @"childrenBFS" : @"none";
    return collected;
}

- (NSDictionary *)captureUITreeWithMaxNodes:(NSUInteger)maxNodes
                            onlyInteractive:(BOOL)onlyInteractive
                                queryFilter:(nullable NSString *)queryFilter {
    NSTimeInterval t0 = [[NSDate date] timeIntervalSince1970];
    BOOL loaded = [self ensureInitialized];
    if (!loaded) {
        return @{
            @"ok": @NO,
            @"error": @"AXRuntime.framework could not be loaded",
            @"axRuntimeLoaded": @NO,
        };
    }

    NSInteger pxW = 0, pxH = 0;
    CGFloat scale = 3.0;
    AiOSGetDisplayMetrics(&pxW, &pxH, &scale);
    CGSize logicalSize = CGSizeMake(pxW / scale, pxH / scale);

    NSArray *allApps = nil;
    id app = [self resolveForegroundAppElement:&allApps];

    NSString *fgBundle = [self callObj:app sel:@"bundleId"] ?: @"";
    int fgPid = [self callInt:app sel:@"pid"];
    NSString *fgLabel = [self callObj:app sel:@"label"] ?: @"";

    NSUInteger cap = maxNodes > 0 ? MIN(maxNodes, (NSUInteger)300) : 120;
    NSString *strategy = @"none";
    NSArray *rawElements = [self collectRawElementsFromApp:app maxNodes:cap outStrategy:&strategy];

    // If primary app yielded nothing, also check SpringBoard (Home Screen / Lock Screen / Alerts)
    if (rawElements.count == 0) {
        id sysWide = [self systemWideElement];
        id sbApp = [self callObj:sysWide sel:@"springBoardApplication"];
        if (sbApp && sbApp != app) {
            NSString *sbStrat = @"none";
            NSArray *sbElems = [self collectRawElementsFromApp:sbApp maxNodes:cap outStrategy:&sbStrat];
            if (sbElems.count > 0) {
                rawElements = sbElems;
                strategy = [@"springBoard:" stringByAppendingString:sbStrat];
                if (fgBundle.length == 0) {
                    fgBundle = [self callObj:sbApp sel:@"bundleId"] ?: @"com.apple.springboard";
                    fgPid = [self callInt:sbApp sel:@"pid"];
                }
            }
        }
    }

    NSString *filterLower = queryFilter.length > 0 ? [queryFilter lowercaseString] : nil;
    NSMutableArray<NSDictionary *> *outNodes = [NSMutableArray array];
    NSMutableSet<NSString *> *seenKeys = [NSMutableSet set];

    [self.axLock lock];
    [self.refToElement removeAllObjects];
    [self.refToMeta removeAllObjects];

    NSUInteger refCounter = 0;
    for (id el in rawElements) {
        if (outNodes.count >= cap) break;
        NSString *tempRef = [NSString stringWithFormat:@"e%lu", (unsigned long)(refCounter + 1)];
        NSDictionary *meta = [self serializeElement:el ref:tempRef logicalSize:logicalSize scale:scale minValid:YES];
        if (!meta) continue;

        if (onlyInteractive && ![meta[@"interactive"] boolValue]) continue;

        if (filterLower) {
            NSString *combined = [[NSString stringWithFormat:@"%@ %@ %@ %@ %@",
                meta[@"label"] ?: @"", meta[@"value"] ?: @"", meta[@"identifier"] ?: @"",
                meta[@"hint"] ?: @"", meta[@"role"] ?: @""] lowercaseString];
            if (![combined containsString:filterLower]) continue;
        }

        // Deduplicate identical role+label+position entries
        NSString *dedupKey = [NSString stringWithFormat:@"%@|%@|%@|%.0f|%.0f",
            meta[@"role"], meta[@"label"] ?: @"", meta[@"value"] ?: @"",
            [meta[@"box"][@"x"] doubleValue], [meta[@"box"][@"y"] doubleValue]];
        if ([seenKeys containsObject:dedupKey]) continue;
        [seenKeys addObject:dedupKey];

        refCounter++;
        NSString *ref = [NSString stringWithFormat:@"e%lu", (unsigned long)refCounter];
        NSMutableDictionary *finalMeta = [meta mutableCopy];
        finalMeta[@"ref"] = ref;

        self.refToElement[ref] = el;
        self.refToMeta[ref] = finalMeta;
        [outNodes addObject:finalMeta];
    }
    [self.axLock unlock];

    NSMutableArray<NSString *> *activeBundles = [NSMutableArray array];
    for (id a in allApps) {
        id b = [self callObj:a sel:@"bundleId"];
        if ([b isKindOfClass:[NSString class]] && [(NSString *)b length] > 0) {
            [activeBundles addObject:b];
        }
    }

    NSTimeInterval elapsedMs = round(([[NSDate date] timeIntervalSince1970] - t0) * 1000.0);

    return @{
        @"ok": @YES,
        @"elapsedMs": @(elapsedMs),
        @"axRuntimeLoaded": @(self.axRuntimeLoaded),
        @"appAxEnabled": @(self.appAxEnabled),
        @"automationEnabled": @(self.automationEnabled),
        @"strategy": strategy,
        @"foregroundApp": fgBundle,
        @"foregroundLabel": fgLabel,
        @"foregroundPid": @(fgPid),
        @"activeApps": activeBundles,
        @"logicalWidth": @(logicalSize.width),
        @"logicalHeight": @(logicalSize.height),
        @"rawCount": @(rawElements.count),
        @"count": @(outNodes.count),
        @"elements": outNodes,
    };
}

- (NSDictionary *)elementAtLogicalPoint:(CGPoint)point {
    if (![self ensureInitialized]) {
        return @{ @"ok": @NO, @"error": @"AXRuntime not available" };
    }
    Class cls = NSClassFromString(@"AXElement");
    SEL atSel = NSSelectorFromString(@"elementAtCoordinate:withVisualPadding:");
    if (!cls || ![cls respondsToSelector:atSel]) {
        return @{ @"ok": @NO, @"error": @"elementAtCoordinate unavailable" };
    }

    NSInteger pxW = 0, pxH = 0;
    CGFloat scale = 3.0;
    AiOSGetDisplayMetrics(&pxW, &pxH, &scale);
    CGSize logicalSize = CGSizeMake(pxW / scale, pxH / scale);

    id (*atFn)(id, SEL, CGPoint, BOOL) = (id (*)(id, SEL, CGPoint, BOOL))objc_msgSend;
    id el = atFn(cls, atSel, point, NO);
    if (!el) {
        // Retry with pixel coordinates in case AXRuntime expects screen pixels on this display
        el = atFn(cls, atSel, CGPointMake(point.x * scale, point.y * scale), NO);
    }
    if (!el) {
        return @{ @"ok": @NO, @"error": @"no_element_at_point" };
    }

    NSDictionary *meta = [self serializeElement:el ref:@"hit" logicalSize:logicalSize scale:scale minValid:NO];
    return @{ @"ok": @YES, @"element": meta ?: @{} };
}

- (nullable NSDictionary *)findElementMatchingQuery:(NSString *)query
                                               role:(nullable NSString *)role
                                          matchMode:(nullable NSString *)matchMode
                                              index:(NSInteger)index
                                               maxY:(double)maxY
                                            outElem:(id _Nullable *_Nullable)outElem {
    if (query.length == 0 && role.length == 0) return nil;
    NSDictionary *tree = [self captureUITreeWithMaxNodes:140 onlyInteractive:NO queryFilter:nil];
    if (![tree[@"ok"] boolValue]) return nil;

    NSArray<NSDictionary *> *elems = tree[@"elements"];
    NSString *qLower = [query lowercaseString] ?: @"";
    NSString *roleLower = [role lowercaseString] ?: @"";
    BOOL exact = [matchMode isEqualToString:@"exact"];

    NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
    for (NSDictionary *m in elems) {
        if (maxY > 0 && [m[@"center"][@"y"] doubleValue] > maxY) continue;
        if (roleLower.length > 0 && ![[m[@"role"] lowercaseString] isEqualToString:roleLower]) continue;

        if (qLower.length > 0) {
            NSString *lbl = [m[@"label"] lowercaseString] ?: @"";
            NSString *val = [m[@"value"] lowercaseString] ?: @"";
            NSString *ident = [m[@"identifier"] lowercaseString] ?: @"";
            BOOL hit = exact
                ? ([lbl isEqualToString:qLower] || [val isEqualToString:qLower] || [ident isEqualToString:qLower])
                : ([lbl containsString:qLower] || [val containsString:qLower] || [ident containsString:qLower]);
            if (!hit) continue;
        }
        [matches addObject:m];
    }

    if (matches.count == 0) return nil;
    NSUInteger idx = (index >= 0 && (NSUInteger)index < matches.count) ? (NSUInteger)index : 0;
    NSDictionary *chosen = matches[idx];
    if (outElem) {
        [self.axLock lock];
        *outElem = self.refToElement[chosen[@"ref"]];
        [self.axLock unlock];
    }
    return chosen;
}

#pragma mark - Semantic Actions

- (NSDictionary *)performAction:(NSString *)action
                          onRef:(nullable NSString *)ref
                        orQuery:(nullable NSString *)query
                           text:(nullable NSString *)text
                         submit:(BOOL)submit
                         useHid:(BOOL)useHid {
    if (![self ensureInitialized]) {
        return @{ @"ok": @NO, @"error": @"AXRuntime not available" };
    }

    id targetEl = nil;
    NSDictionary *targetMeta = nil;

    // Refresh tree automatically if searching by query or ref cache is empty
    if (query.length > 0 && ref.length == 0) {
        [self captureUITreeWithMaxNodes:150 onlyInteractive:NO queryFilter:nil];
    }

    [self.axLock lock];
    if (ref.length > 0) {
        targetEl = self.refToElement[ref];
        targetMeta = self.refToMeta[ref];
    } else if (query.length > 0) {
        NSString *qLower = [query lowercaseString];
        // Exact match first, then contains match
        for (NSString *k in self.refToMeta) {
            NSDictionary *m = self.refToMeta[k];
            NSString *lbl = [m[@"label"] lowercaseString] ?: @"";
            NSString *ident = [m[@"identifier"] lowercaseString] ?: @"";
            if ([lbl isEqualToString:qLower] || [ident isEqualToString:qLower]) {
                targetEl = self.refToElement[k];
                targetMeta = m;
                break;
            }
        }
        if (!targetEl) {
            for (NSString *k in self.refToMeta) {
                NSDictionary *m = self.refToMeta[k];
                NSString *lbl = [m[@"label"] lowercaseString] ?: @"";
                NSString *ident = [m[@"identifier"] lowercaseString] ?: @"";
                NSString *val = [m[@"value"] lowercaseString] ?: @"";
                if ([lbl containsString:qLower] || [ident containsString:qLower] || [val containsString:qLower]) {
                    targetEl = self.refToElement[k];
                    targetMeta = m;
                    break;
                }
            }
        }
    }
    [self.axLock unlock];

    if (!targetEl || !targetMeta) {
        return @{
            @"ok": @NO,
            @"error": @"element_not_found",
            @"detail": @"Call iphone_ui_tree first to refresh element refs, or verify label/query.",
        };
    }

    NSString *act = [action lowercaseString] ?: @"press";
    CGPoint center = CGPointMake([targetMeta[@"center"][@"x"] doubleValue],
                                 [targetMeta[@"center"][@"y"] doubleValue]);
    BOOL ok = NO;
    NSString *methodUsed = @"ax";

    if ([act isEqualToString:@"press"] || [act isEqualToString:@"tap"] || [act isEqualToString:@"click"]) {
        if (useHid) {
            methodUsed = @"hid_direct";
            ok = [[AiOSHIDInput sharedInput] tapAtLogicalPoint:center durationMs:55];
        } else {
            ok = [self callBool:targetEl sel:@"press" defaultVal:NO];
            if (!ok) {
                methodUsed = @"hid_fallback";
                ok = [[AiOSHIDInput sharedInput] tapAtLogicalPoint:center durationMs:55];
            }
        }
    } else if ([act isEqualToString:@"long_press"]) {
        if (useHid) {
            methodUsed = @"hid_direct";
            ok = [[AiOSHIDInput sharedInput] tapAtLogicalPoint:center durationMs:800];
        } else {
            ok = [self callBool:targetEl sel:@"longPress" defaultVal:NO];
            if (!ok) {
                methodUsed = @"hid_fallback";
                ok = [[AiOSHIDInput sharedInput] tapAtLogicalPoint:center durationMs:800];
            }
        }
    } else if ([act isEqualToString:@"type"] || [act isEqualToString:@"set_value"]) {
        // Focus element via tap first, then insert text
        [[AiOSHIDInput sharedInput] tapAtLogicalPoint:center durationMs:55];
        usleep(180000);
        ok = [[AiOSHIDInput sharedInput] typeText:(text ?: @"") submit:submit clearFirst:NO];
        methodUsed = @"tap_and_type";
    } else if ([act isEqualToString:@"scroll_to_visible"]) {
        ok = [self callBool:targetEl sel:@"scrollToVisible" defaultVal:NO];
    } else if ([act isEqualToString:@"increment"] || [act isEqualToString:@"decrement"]) {
        SEL perfSel = NSSelectorFromString(@"performAction:");
        if ([targetEl respondsToSelector:perfSel]) {
            BOOL (*perfFn)(id, SEL, int) = (BOOL (*)(id, SEL, int))objc_msgSend;
            // kAXIncrementAction = 2004, kAXDecrementAction = 2005
            ok = perfFn(targetEl, perfSel, [act isEqualToString:@"increment"] ? 2004 : 2005);
        }
    } else {
        return @{ @"ok": @NO, @"error": @"unsupported_action", @"action": act };
    }

    return @{
        @"ok": @(ok),
        @"action": act,
        @"method": methodUsed,
        @"element": targetMeta,
    };
}

@end
