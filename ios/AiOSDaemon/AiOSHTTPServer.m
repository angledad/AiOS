#import "AiOSHTTPServer.h"
#import "AiOSAccessibilityEngine.h"
#import "AiOSAppControl.h"
#import "AiOSConfig.h"
#import "AiOSDataEngine.h"
#import "AiOSFlowRunner.h"
#import "AiOSHIDInput.h"
#import "AiOSRemoteController.h"
#import "AiOSScreenCapture.h"
#import "AiOSVisionOCR.h"
#import <arpa/inet.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

static NSUInteger const kAiOSMaxBodyBytes = 32 * 1024 * 1024;

@interface AiOSHTTPServer () <NSNetServiceDelegate>
@property (nonatomic, assign) uint16_t port;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) int listenFd;
@property (nonatomic, assign) NSTimeInterval startTime;
@property (nonatomic, strong) dispatch_queue_t acceptQueue;
@property (nonatomic, strong) dispatch_queue_t clientQueue;
@property (nonatomic, strong, nullable) NSNetService *bonjourService;
@end

@implementation AiOSHTTPServer

- (instancetype)initWithPort:(uint16_t)port {
    self = [super init];
    if (self) {
        _port = port ?: kAiOSDefaultPort;
        _listenFd = -1;
        _acceptQueue = dispatch_queue_create("com.aios.http.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("com.aios.http.clients", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

- (BOOL)startWithError:(NSError *_Nullable *_Nullable)error {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
        return NO;
    }

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons(self.port);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int savedErr = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErr userInfo:nil];
        }
        return NO;
    }

    if (listen(fd, 32) < 0) {
        int savedErr = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErr userInfo:nil];
        }
        return NO;
    }

    self.listenFd = fd;
    self.running = YES;
    self.startTime = [[NSDate date] timeIntervalSince1970];

    [self startBonjour];

    __weak typeof(self) weakSelf = self;
    dispatch_async(self.acceptQueue, ^{
        while (weakSelf && weakSelf.running) {
            struct sockaddr_in clientAddr;
            socklen_t clientLen = sizeof(clientAddr);
            int clientFd = accept(weakSelf.listenFd, (struct sockaddr *)&clientAddr, &clientLen);
            if (clientFd < 0) {
                if (!weakSelf.running) break;
                usleep(10000);
                continue;
            }
            int nosigpipe = 1;
            setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));

            struct timeval tv = { .tv_sec = 30, .tv_usec = 0 };
            setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

            BOOL isLoopback = (clientAddr.sin_addr.s_addr == htonl(INADDR_LOOPBACK));
            dispatch_async(weakSelf.clientQueue, ^{
                @autoreleasepool {
                    [weakSelf handleClientSocket:clientFd isLoopback:isLoopback];
                }
            });
        }
    });

    return YES;
}

- (void)startBonjour {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *hostName = [[NSProcessInfo processInfo] hostName] ?: @"AiOS-iPhone";
        self.bonjourService = [[NSNetService alloc] initWithDomain:@"local."
                                                              type:@"_aios._tcp."
                                                              name:hostName
                                                              port:(int)self.port];
        self.bonjourService.delegate = self;
        NSDictionary<NSString *, NSData *> *txt = @{
            @"version": [kAiOSVersion dataUsingEncoding:NSUTF8StringEncoding],
            @"protocol": [@"1" dataUsingEncoding:NSUTF8StringEncoding],
        };
        [self.bonjourService setTXTRecordData:[NSNetService dataFromTXTRecordDictionary:txt]];
        [self.bonjourService publish];
    });
}

- (void)stop {
    self.running = NO;
    if (self.listenFd >= 0) {
        shutdown(self.listenFd, SHUT_RDWR);
        close(self.listenFd);
        self.listenFd = -1;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.bonjourService stop];
        self.bonjourService = nil;
    });
}

#pragma mark - Low-Level Socket I/O

- (BOOL)sendAll:(const void *)bytes length:(size_t)length fd:(int)fd {
    const uint8_t *ptr = (const uint8_t *)bytes;
    size_t remaining = length;
    while (remaining > 0) {
        ssize_t n = send(fd, ptr, remaining, 0);
        if (n <= 0) return NO;
        ptr += n;
        remaining -= (size_t)n;
    }
    return YES;
}

- (void)sendStatus:(int)statusCode
            reason:(NSString *)reason
       contentType:(NSString *)contentType
              body:(NSData *)body
                fd:(int)fd {
    NSString *header = [NSString stringWithFormat:
        @"HTTP/1.1 %d %@\r\n"
        @"Content-Type: %@\r\n"
        @"Content-Length: %lu\r\n"
        @"Connection: close\r\n"
        @"Access-Control-Allow-Origin: *\r\n\r\n",
        statusCode, reason, contentType, (unsigned long)body.length];
    NSData *headerData = [header dataUsingEncoding:NSUTF8StringEncoding];
    if ([self sendAll:headerData.bytes length:headerData.length fd:fd] && body.length > 0) {
        [self sendAll:body.bytes length:body.length fd:fd];
    }
}

- (void)sendJSON:(id)obj status:(int)statusCode fd:(int)fd {
    NSString *reason = @"OK";
    if (statusCode == 400) reason = @"Bad Request";
    else if (statusCode == 401) reason = @"Unauthorized";
    else if (statusCode == 403) reason = @"Forbidden";
    else if (statusCode == 404) reason = @"Not Found";
    else if (statusCode == 422) reason = @"Unprocessable Entity";
    else if (statusCode == 423) reason = @"Locked";
    else if (statusCode >= 500) reason = @"Internal Server Error";

    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj ?: @{} options:0 error:&err];
    if (!data || err) {
        data = [@"{\"error\":\"serialization_failed\"}" dataUsingEncoding:NSUTF8StringEncoding];
        statusCode = 500;
        reason = @"Internal Server Error";
    }
    [self sendStatus:statusCode reason:reason contentType:@"application/json; charset=utf-8" body:data fd:fd];
}

- (NSDictionary<NSString *, NSString *> *)parseQueryString:(NSString *)query {
    NSMutableDictionary<NSString *, NSString *> *dict = [NSMutableDictionary dictionary];
    if (query.length == 0) return dict;
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[pair substringToIndex:eq.location] stringByRemovingPercentEncoding] ?: @"";
        NSString *v = [[pair substringFromIndex:eq.location + 1] stringByRemovingPercentEncoding] ?: @"";
        if (k.length > 0) dict[k] = v;
    }
    return dict;
}

- (BOOL)constantTimeEquals:(NSString *)a b:(NSString *)b {
    if (!a || !b) return NO;
    NSData *da = [a dataUsingEncoding:NSUTF8StringEncoding];
    NSData *db = [b dataUsingEncoding:NSUTF8StringEncoding];
    if (da.length != db.length || da.length == 0) return NO;
    const uint8_t *ba = da.bytes;
    const uint8_t *bb = db.bytes;
    uint8_t diff = 0;
    for (NSUInteger i = 0; i < da.length; i++) {
        diff |= (ba[i] ^ bb[i]);
    }
    return diff == 0;
}

- (BOOL)isAuthorizedWithHeaders:(NSDictionary<NSString *, NSString *> *)headers
                          query:(NSDictionary<NSString *, NSString *> *)query {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    [cfg reload];
    if (cfg.pairedToken.length == 0) {
        return NO;
    }
    NSString *auth = headers[@"authorization"];
    NSString *candidate = nil;
    if ([auth hasPrefix:@"Bearer "] || [auth hasPrefix:@"bearer "]) {
        candidate = [auth substringFromIndex:7];
    } else if (query[@"token"].length > 0) {
        candidate = query[@"token"];
    }
    return [self constantTimeEquals:candidate b:cfg.pairedToken];
}

#pragma mark - Request Handling

- (void)handleClientSocket:(int)fd isLoopback:(BOOL)isLoopback {
    NSMutableData *buffer = [NSMutableData data];
    uint8_t chunk[4096];
    NSRange headerEnd = NSMakeRange(NSNotFound, 0);
    NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];

    while (headerEnd.location == NSNotFound && buffer.length < 65536) {
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n <= 0) {
            close(fd);
            return;
        }
        [buffer appendBytes:chunk length:(size_t)n];
        headerEnd = [buffer rangeOfData:sep options:0 range:NSMakeRange(0, buffer.length)];
    }

    if (headerEnd.location == NSNotFound) {
        [self sendJSON:@{@"error": @"malformed_http_request"} status:400 fd:fd];
        close(fd);
        return;
    }

    NSData *headerData = [buffer subdataWithRange:NSMakeRange(0, headerEnd.location)];
    NSString *headerStr = [[NSString alloc] initWithData:headerData encoding:NSUTF8StringEncoding];
    NSArray<NSString *> *lines = [headerStr componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) {
        close(fd);
        return;
    }

    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) {
        close(fd);
        return;
    }
    NSString *method = reqParts[0];
    NSString *rawTarget = reqParts[1];

    NSString *path = rawTarget;
    NSString *queryStr = @"";
    NSRange qRange = [rawTarget rangeOfString:@"?"];
    if (qRange.location != NSNotFound) {
        path = [rawTarget substringToIndex:qRange.location];
        queryStr = [rawTarget substringFromIndex:qRange.location + 1];
    }
    NSDictionary<NSString *, NSString *> *query = [self parseQueryString:queryStr];

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *k = [[lines[i] substringToIndex:colon.location] lowercaseString];
        NSString *v = [[lines[i] substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        headers[k] = v;
    }

    NSUInteger contentLength = (NSUInteger)[headers[@"content-length"] integerValue];
    if (contentLength > kAiOSMaxBodyBytes) {
        [self sendJSON:@{@"error": @"payload_too_large"} status:400 fd:fd];
        close(fd);
        return;
    }

    NSUInteger bodyStart = headerEnd.location + headerEnd.length;
    NSMutableData *body = [NSMutableData dataWithData:[buffer subdataWithRange:NSMakeRange(bodyStart, buffer.length - bodyStart)]];
    while (body.length < contentLength) {
        ssize_t n = recv(fd, chunk, MIN(sizeof(chunk), contentLength - body.length), 0);
        if (n <= 0) break;
        [body appendBytes:chunk length:(size_t)n];
    }

    if ([method isEqualToString:@"OPTIONS"]) {
        NSString *cors = @"HTTP/1.1 204 No Content\r\n"
                         @"Access-Control-Allow-Origin: *\r\n"
                         @"Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
                         @"Access-Control-Allow-Headers: Authorization, Content-Type\r\n"
                         @"Connection: close\r\n\r\n";
        NSData *d = [cors dataUsingEncoding:NSUTF8StringEncoding];
        [self sendAll:d.bytes length:d.length fd:fd];
        close(fd);
        return;
    }

    [self routeMethod:method path:path query:query headers:headers body:body isLoopback:isLoopback fd:fd];
    close(fd);
}

- (NSDictionary *)parseJSONBody:(NSData *)body {
    if (body.length == 0) return @{};
    id obj = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : @{};
}

- (void)routeMethod:(NSString *)method
               path:(NSString *)path
              query:(NSDictionary<NSString *, NSString *> *)query
            headers:(NSDictionary<NSString *, NSString *> *)headers
               body:(NSData *)body
         isLoopback:(BOOL)isLoopback
                 fd:(int)fd {
    AiOSConfig *cfg = [AiOSConfig sharedConfig];
    AiOSAppControl *appCtrl = [AiOSAppControl sharedControl];

    // --- Unauthenticated endpoints ---
    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) {
        [cfg reload];
        [self sendJSON:@{
            @"ok": @YES,
            @"version": kAiOSVersion,
            @"paired": @(cfg.pairedToken.length > 0),
            @"port": @(self.port),
            @"pid": @(getpid()),
        } status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/pair"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *pin = [json[@"pin"] isKindOfClass:[NSString class]] ? json[@"pin"] : @"";
        NSString *clientName = [json[@"clientName"] isKindOfClass:[NSString class]] ? json[@"clientName"] : @"Antigravity PC";
        NSString *token = [cfg exchangePairingPin:pin clientName:clientName];
        if (!token) {
            [cfg recordAction:@"pair" detail:@"Invalid or expired pairing PIN" status:@"denied"];
            [self sendJSON:@{@"error": @"invalid_or_expired_pin"} status:401 fd:fd];
            return;
        }
        [cfg recordAction:@"pair" detail:[NSString stringWithFormat:@"Paired with %@", clientName] status:@"ok"];
        [appCtrl postNotificationTitle:@"AiOS 已建立配对"
                                  body:[NSString stringWithFormat:@"已与 %@ 绑定控制连接", clientName]];
        [self sendJSON:@{
            @"ok": @YES,
            @"token": token,
            @"status": [appCtrl deviceStatusWithStartTime:self.startTime],
        } status:200 fd:fd];
        return;
    }

    // --- Bluetooth Remote endpoints (loopback-accessible by AiOS.app even when unpaired, or via Bearer auth) ---
    if ([path hasPrefix:@"/api/v1/remote/"]) {
        if (!isLoopback && ![self isAuthorizedWithHeaders:headers query:query]) {
            [self sendJSON:@{@"error": @"unauthorized"} status:401 fd:fd];
            return;
        }
        AiOSRemoteController *remote = [AiOSRemoteController sharedController];

        if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/remote/status"]) {
            [self sendJSON:[remote statusDictionary] status:200 fd:fd];
            return;
        }
        if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/remote/config"]) {
            NSDictionary *json = [self parseJSONBody:body];
            [cfg reload];
            if (json[@"enabled"]) cfg.remoteEnabled = [json[@"enabled"] boolValue];
            if (json[@"edgeMargin"]) {
                double v = [json[@"edgeMargin"] doubleValue];
                if (v >= 0.05 && v <= 0.30) cfg.remoteEdgeMargin = v;
            }
            if (json[@"swipeDuration"]) {
                double v = [json[@"swipeDuration"] doubleValue];
                if (v >= 0.08 && v <= 0.35) cfg.remoteSwipeDuration = v;
            }
            if (json[@"commentScrollRatio"]) {
                double v = [json[@"commentScrollRatio"] doubleValue];
                if (v >= 0.20 && v <= 0.50) cfg.remoteCommentScrollRatio = v;
            }
            [cfg save];
            [remote reloadConfig];
            [self sendJSON:[remote statusDictionary] status:200 fd:fd];
            return;
        }
        if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/remote/reconnect"]) {
            [remote triggerReconnect];
            [self sendJSON:[remote statusDictionary] status:200 fd:fd];
            return;
        }
        if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/remote/clear-logs"]) {
            [remote clearLogs];
            [self sendJSON:@{@"ok": @YES} status:200 fd:fd];
            return;
        }
        if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/remote/app-state"]) {
            NSDictionary *json = [self parseJSONBody:body];
            [remote updateAppFallbackStatus:[json[@"active"] boolValue]
                                  connected:[json[@"connected"] boolValue]
                             peripheralName:([json[@"peripheralName"] isKindOfClass:[NSString class]] ? json[@"peripheralName"] : nil)
                                 statusText:([json[@"statusText"] isKindOfClass:[NSString class]] ? json[@"statusText"] : nil)];
            [self sendJSON:@{@"ok": @YES} status:200 fd:fd];
            return;
        }
        if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/remote/key"]) {
            NSDictionary *json = [self parseJSONBody:body];
            uint8_t code = (uint8_t)[json[@"keyCode"] unsignedIntValue];
            NSString *src = [json[@"source"] isKindOfClass:[NSString class]] ? json[@"source"] : @"api";
            NSDictionary *res = [remote handleKeyCode:code source:src];
            [self sendJSON:res status:200 fd:fd];
            return;
        }
        [self sendJSON:@{@"error": @"not_found", @"path": path} status:404 fd:fd];
        return;
    }

    // --- Authenticated endpoints ---
    if (![self isAuthorizedWithHeaders:headers query:query]) {
        [self sendJSON:@{@"error": @"unauthorized"} status:401 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/status"]) {
        [self sendJSON:[appCtrl deviceStatusWithStartTime:self.startTime] status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/emergency-stop"]) {
        NSDictionary *json = [self parseJSONBody:body];
        BOOL stopped = [json[@"stopped"] boolValue];
        [cfg reload];
        cfg.emergencyStopped = stopped;
        [cfg save];
        [cfg recordAction:@"emergency_stop" detail:(stopped ? @"Activated" : @"Cleared") status:@"ok"];
        [appCtrl postNotificationTitle:(stopped ? @"AiOS 已急停" : @"AiOS 已恢复")
                                  body:(stopped ? @"已立即暂停所有 AI 控机指令" : @"已恢复接受控制指令")];
        [self sendJSON:@{@"ok": @YES, @"emergencyStopped": @(stopped)} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/actions"]) {
        [self sendJSON:@{@"actions": [cfg recentActions]} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/stream"]) {
        [self handleMJPEGStreamWithQuery:query fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/screenshot"]) {
        CGFloat scale = query[@"scale"].length > 0 ? [query[@"scale"] doubleValue] : 0.5;
        CGFloat quality = query[@"quality"].length > 0 ? [query[@"quality"] doubleValue] : 0.72;
        if (quality > 1.0) quality /= 100.0;
        BOOL wantOCR = [query[@"ocr"] isEqualToString:@"1"] || [query[@"ocr"] isEqualToString:@"true"];
        BOOL wantAnnotated = [query[@"annotated"] isEqualToString:@"1"] || [query[@"annotated"] isEqualToString:@"true"];
        BOOL rawJpeg = [query[@"format"] isEqualToString:@"jpeg"];

        AiOSScreenCapture *cap = [AiOSScreenCapture sharedCapture];
        CGSize logicalSize = [AiOSHIDInput sharedInput].logicalScreenSize;
        CGImageRef img = [cap copyScreenCGImage];
        if (!img) {
            [self sendJSON:@{@"error": @"screen_capture_failed"} status:500 fd:fd];
            return;
        }

        NSArray<NSDictionary *> *ocrItems = @[];
        NSString *ocrError = nil;
        if (wantOCR || wantAnnotated) {
            ocrItems = [[AiOSVisionOCR sharedOCR] recognizeTextInImage:img
                                                           logicalSize:logicalSize
                                                              accurate:YES
                                                              outError:&ocrError];
        }

        NSData *jpeg = nil;
        if (wantAnnotated) {
            jpeg = [cap annotateImage:img withOCRItems:ocrItems scale:scale quality:quality];
        } else {
            jpeg = [cap encodeCGImage:img scale:scale quality:quality];
        }
        CGImageRelease(img);

        if (!jpeg) {
            [self sendJSON:@{@"error": @"jpeg_encode_failed"} status:500 fd:fd];
            return;
        }

        if (rawJpeg) {
            [self sendStatus:200 reason:@"OK" contentType:@"image/jpeg" body:jpeg fd:fd];
            return;
        }

        NSMutableDictionary *respObj = [@{
            @"ok": @YES,
            @"mimeType": @"image/jpeg",
            @"imageBase64": [jpeg base64EncodedStringWithOptions:0],
            @"logicalWidth": @(logicalSize.width),
            @"logicalHeight": @(logicalSize.height),
            @"foregroundApp": [appCtrl foregroundAppBundleId] ?: @"",
            @"locked": @([appCtrl isScreenLocked:NULL]),
            @"ocr": ocrItems,
        } mutableCopy];
        if (ocrError.length > 0) {
            respObj[@"ocrError"] = ocrError;
        }
        [self sendJSON:respObj status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/ocr"]) {
        NSDictionary *json = [self parseJSONBody:body];
        BOOL accurate = json[@"accurate"] ? [json[@"accurate"] boolValue] : YES;
        CGImageRef img = [[AiOSScreenCapture sharedCapture] copyScreenCGImage];
        if (!img) {
            [self sendJSON:@{@"error": @"screen_capture_failed"} status:500 fd:fd];
            return;
        }
        CGSize logicalSize = [AiOSHIDInput sharedInput].logicalScreenSize;
        NSString *ocrError = nil;
        NSArray<NSDictionary *> *items = [[AiOSVisionOCR sharedOCR] recognizeTextInImage:img
                                                                             logicalSize:logicalSize
                                                                                accurate:accurate
                                                                                outError:&ocrError];
        CGImageRelease(img);
        NSMutableDictionary *respObj = [@{
            @"ok": @YES,
            @"logicalWidth": @(logicalSize.width),
            @"logicalHeight": @(logicalSize.height),
            @"items": items,
        } mutableCopy];
        if (ocrError.length > 0) {
            respObj[@"ocrError"] = ocrError;
        }
        [self sendJSON:respObj status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/apps"]) {
        NSArray *apps = [appCtrl listAppsWithTypeFilter:query[@"type"]];
        [self sendJSON:@{@"ok": @YES, @"apps": apps} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/clipboard"]) {
        [self sendJSON:@{@"ok": @YES, @"text": [appCtrl clipboardString]} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/notify"]) {
        NSDictionary *json = [self parseJSONBody:body];
        [appCtrl postNotificationTitle:json[@"title"] ?: @"AiOS" body:json[@"body"] ?: @""];
        [self sendJSON:@{@"ok": @YES} status:200 fd:fd];
        return;
    }

    // --- M2 Read-Only Data & System Endpoints (work silently even while locked) ---
    AiOSDataEngine *dataEng = [AiOSDataEngine sharedEngine];

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/fs/list"]) {
        NSString *p = query[@"path"] ?: @"/var/mobile";
        BOOL recursive = [query[@"recursive"] isEqualToString:@"1"] || [query[@"recursive"] isEqualToString:@"true"];
        NSUInteger limit = query[@"limit"].length > 0 ? (NSUInteger)[query[@"limit"] integerValue] : 500;
        NSError *err = nil;
        NSDictionary *res = [dataEng listDirectoryAtPath:p recursive:recursive limit:limit error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"list_failed"} status:(err.code == 404 ? 404 : 500) fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/fs/stat"]) {
        NSError *err = nil;
        NSDictionary *res = [dataEng statPath:query[@"path"] ?: @"" error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"stat_failed"} status:404 fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/fs/read"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSString *enc = [json[@"encoding"] isKindOfClass:[NSString class]] ? json[@"encoding"] : @"utf8";
        unsigned long long offset = [json[@"offset"] unsignedLongLongValue];
        NSUInteger maxBytes = json[@"maxBytes"] ? (NSUInteger)[json[@"maxBytes"] integerValue] : (4 * 1024 * 1024);
        NSError *err = nil;
        NSDictionary *res = [dataEng readFileAtPath:p encoding:enc offset:offset maxBytes:maxBytes error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"read_failed"} status:(int)(err.code >= 400 && err.code < 600 ? err.code : 500) fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/plist/read"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSError *err = nil;
        NSDictionary *res = [dataEng readPlistAtPath:p error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"plist_read_failed"} status:400 fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/sqlite/query"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSString *sql = [json[@"sql"] isKindOfClass:[NSString class]] ? json[@"sql"] : @"";
        NSUInteger maxRows = json[@"maxRows"] ? (NSUInteger)[json[@"maxRows"] integerValue] : 200;
        NSError *err = nil;
        NSDictionary *res = [dataEng querySQLiteAtPath:p sql:sql maxRows:maxRows error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"sqlite_query_failed"} status:(int)(err.code >= 400 && err.code < 600 ? err.code : 400) fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/photos"]) {
        NSUInteger limit = query[@"limit"].length > 0 ? (NSUInteger)[query[@"limit"] integerValue] : 30;
        NSDictionary *res = [dataEng listPhotosWithLimit:limit mediaType:query[@"mediaType"]];
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/photos/pull"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSInteger maxWidth = json[@"maxWidth"] ? [json[@"maxWidth"] integerValue] : 1600;
        double quality = json[@"quality"] ? [json[@"quality"] doubleValue] : 0.85;
        BOOL convert = json[@"convertToJpg"] ? [json[@"convertToJpg"] boolValue] : YES;
        NSError *err = nil;
        NSDictionary *res = [dataEng pullPhotoAtPath:p maxWidth:maxWidth quality:quality convertToJpg:convert error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"photo_pull_failed"} status:(int)(err.code >= 400 && err.code < 600 ? err.code : 500) fd:fd];
            return;
        }
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/processes"]) {
        NSUInteger limit = query[@"limit"].length > 0 ? (NSUInteger)[query[@"limit"] integerValue] : 250;
        NSArray *procs = [appCtrl listProcessesWithFilter:query[@"filter"] limit:limit];
        [self sendJSON:@{@"ok": @YES, @"count": @(procs.count), @"processes": procs} status:200 fd:fd];
        return;
    }

    // --- M3 Native Accessibility UI Tree (AXRuntime) ---
    AiOSAccessibilityEngine *axEng = [AiOSAccessibilityEngine sharedEngine];

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/ax/tree"]) {
        NSUInteger maxNodes = query[@"maxNodes"].length > 0 ? (NSUInteger)[query[@"maxNodes"] integerValue] : 120;
        BOOL onlyInteractive = [query[@"onlyInteractive"] isEqualToString:@"1"] || [query[@"onlyInteractive"] isEqualToString:@"true"];
        NSString *qFilter = query[@"query"];
        NSDictionary *tree = [axEng captureUITreeWithMaxNodes:maxNodes onlyInteractive:onlyInteractive queryFilter:qFilter];
        [self sendJSON:tree status:([tree[@"ok"] boolValue] ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/ax/at"]) {
        double x = [query[@"x"] doubleValue];
        double y = [query[@"y"] doubleValue];
        NSDictionary *res = [axEng elementAtLogicalPoint:CGPointMake(x, y)];
        [self sendJSON:res status:([res[@"ok"] boolValue] ? 200 : 404) fd:fd];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/v1/ax/config"]) {
        [self sendJSON:[axEng accessibilityStatus] status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/ax/config"]) {
        NSDictionary *json = [self parseJSONBody:body];
        BOOL enabled = json[@"enabled"] ? [json[@"enabled"] boolValue] : YES;
        NSDictionary *res = [axEng setAccessibilityEnabled:enabled];
        [cfg recordAction:@"ax_config" detail:(enabled ? @"AX enabled" : @"AX disabled") status:@"ok"];
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    // --- Mutating control actions check emergency stop ---
    [cfg reload];
    if (cfg.emergencyStopped) {
        [self sendJSON:@{
            @"error": @"emergency_stopped",
            @"message": @"AiOS is currently paused via emergency stop. Clear emergency stop before issuing control actions.",
        } status:423 fd:fd];
        return;
    }

    AiOSHIDInput *hid = [AiOSHIDInput sharedInput];

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/tap"]) {
        NSDictionary *json = [self parseJSONBody:body];
        double x = [json[@"x"] doubleValue];
        double y = [json[@"y"] doubleValue];
        NSString *cs = [json[@"coordSpace"] isKindOfClass:[NSString class]] ? json[@"coordSpace"] : @"logical";
        NSInteger durationMs = json[@"durationMs"] ? [json[@"durationMs"] integerValue] : 55;
        CGPoint pt = [hid resolvePointX:x y:y coordSpace:cs];
        BOOL ok = [hid tapAtLogicalPoint:pt durationMs:durationMs];
        [cfg recordAction:@"tap" detail:[NSString stringWithFormat:@"(%.1f, %.1f) %ldms", pt.x, pt.y, (long)durationMs] status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok), @"x": @(pt.x), @"y": @(pt.y)} status:(ok ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/tap-text"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *needle = [json[@"query"] isKindOfClass:[NSString class]] ? json[@"query"] : @"";
        NSString *matchMode = [json[@"matchMode"] isKindOfClass:[NSString class]] ? json[@"matchMode"] : @"contains";
        NSInteger matchIndex = json[@"index"] ? [json[@"index"] integerValue] : 0;
        if (needle.length == 0) {
            [self sendJSON:@{@"error": @"missing_query"} status:400 fd:fd];
            return;
        }
        CGImageRef img = [[AiOSScreenCapture sharedCapture] copyScreenCGImage];
        if (!img) {
            [self sendJSON:@{@"error": @"screen_capture_failed"} status:500 fd:fd];
            return;
        }
        NSArray<NSDictionary *> *items = [[AiOSVisionOCR sharedOCR] recognizeTextInImage:img
                                                                             logicalSize:hid.logicalScreenSize
                                                                                 accurate:YES];
        CGImageRelease(img);

        NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
        NSString *needleLower = [needle lowercaseString];
        for (NSDictionary *item in items) {
            NSString *txt = item[@"text"];
            NSString *txtLower = [txt lowercaseString];
            BOOL hit = [matchMode isEqualToString:@"exact"]
                ? [txtLower isEqualToString:needleLower]
                : [txtLower containsString:needleLower];
            if (hit) {
                [matches addObject:item];
            }
        }
        if (matches.count == 0 || matchIndex < 0 || (NSUInteger)matchIndex >= matches.count) {
            [self sendJSON:@{
                @"error": @"text_not_found",
                @"query": needle,
                @"matchCount": @(matches.count),
            } status:404 fd:fd];
            return;
        }

        NSDictionary *chosen = matches[(NSUInteger)matchIndex];
        CGPoint pt = CGPointMake([chosen[@"center"][@"x"] doubleValue], [chosen[@"center"][@"y"] doubleValue]);
        BOOL ok = [hid tapAtLogicalPoint:pt durationMs:55];
        [cfg recordAction:@"tap_text" detail:[NSString stringWithFormat:@"\"%@\" -> (%.1f, %.1f)", chosen[@"text"], pt.x, pt.y] status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{
            @"ok": @(ok),
            @"matched": chosen,
            @"matchCount": @(matches.count),
        } status:(ok ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/swipe"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *cs = [json[@"coordSpace"] isKindOfClass:[NSString class]] ? json[@"coordSpace"] : @"logical";
        CGPoint p0 = [hid resolvePointX:[json[@"fromX"] doubleValue] y:[json[@"fromY"] doubleValue] coordSpace:cs];
        CGPoint p1 = [hid resolvePointX:[json[@"toX"] doubleValue] y:[json[@"toY"] doubleValue] coordSpace:cs];
        NSInteger durationMs = json[@"durationMs"] ? [json[@"durationMs"] integerValue] : 320;
        BOOL ok = [hid swipeFromLogical:p0 toLogical:p1 durationMs:durationMs];
        [cfg recordAction:@"swipe"
                   detail:[NSString stringWithFormat:@"(%.0f,%.0f)->(%.0f,%.0f) %ldms", p0.x, p0.y, p1.x, p1.y, (long)durationMs]
                   status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok)} status:(ok ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/type"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *text = [json[@"text"] isKindOfClass:[NSString class]] ? json[@"text"] : @"";
        BOOL submit = [json[@"submit"] boolValue];
        BOOL clearFirst = [json[@"clearFirst"] boolValue];
        BOOL ok = [hid typeText:text submit:submit clearFirst:clearFirst];
        [cfg recordAction:@"type"
                   detail:[NSString stringWithFormat:@"len=%lu submit=%@", (unsigned long)text.length, submit ? @"yes" : @"no"]
                   status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok)} status:(ok ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/key"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *key = [json[@"key"] isKindOfClass:[NSString class]] ? json[@"key"] : @"";
        BOOL ok = [hid pressKey:key];
        [cfg recordAction:@"key" detail:key status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok), @"key": key} status:(ok ? 200 : 400) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/apps/open"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSError *err = nil;
        NSString *launched = [appCtrl openAppWithBundleId:json[@"bundleId"] name:json[@"name"] error:&err];
        if (!launched) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"open_failed"} status:(int)(err.code ?: 500) fd:fd];
            return;
        }
        [cfg recordAction:@"open_app" detail:launched status:@"ok"];
        [self sendJSON:@{@"ok": @YES, @"bundleId": launched} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/apps/terminate"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *bid = [json[@"bundleId"] isKindOfClass:[NSString class]] ? json[@"bundleId"] : @"";
        BOOL ok = [appCtrl terminateAppWithBundleId:bid];
        [cfg recordAction:@"terminate_app" detail:bid status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok), @"bundleId": bid} status:(ok ? 200 : 400) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/clipboard"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *text = [json[@"text"] isKindOfClass:[NSString class]] ? json[@"text"] : @"";
        [appCtrl setClipboardString:text];
        [cfg recordAction:@"set_clipboard" detail:[NSString stringWithFormat:@"len=%lu", (unsigned long)text.length] status:@"ok"];
        [self sendJSON:@{@"ok": @YES} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/wake"]) {
        BOOL ok = [hid wakeDisplay];
        [cfg recordAction:@"wake" detail:@"Display wake pulse" status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok)} status:200 fd:fd];
        return;
    }

    // --- M2 Mutating Filesystem, Photos, URL Scheme, Shortcut & Self-Update Endpoints ---
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/fs/write"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSString *content = [json[@"content"] isKindOfClass:[NSString class]] ? json[@"content"] : @"";
        NSString *enc = [json[@"encoding"] isKindOfClass:[NSString class]] ? json[@"encoding"] : @"utf8";
        BOOL append = [json[@"append"] boolValue];
        BOOL createDirs = json[@"createDirs"] ? [json[@"createDirs"] boolValue] : YES;
        NSError *err = nil;
        NSDictionary *res = [dataEng writeFileAtPath:p content:content encoding:enc append:append createDirs:createDirs error:&err];
        if (!res) {
            [cfg recordAction:@"fs_write" detail:p status:@"error"];
            [self sendJSON:@{@"error": err.localizedDescription ?: @"write_failed"} status:500 fd:fd];
            return;
        }
        [cfg recordAction:@"fs_write" detail:[NSString stringWithFormat:@"%@ (%@ bytes)", p, res[@"bytesWritten"]] status:@"ok"];
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/fs/delete"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *p = [json[@"path"] isKindOfClass:[NSString class]] ? json[@"path"] : @"";
        NSError *err = nil;
        BOOL ok = [dataEng deletePath:p error:&err];
        [cfg recordAction:@"fs_delete" detail:p status:(ok ? @"ok" : @"error")];
        if (!ok) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"delete_failed"} status:(int)(err.code == 403 ? 403 : 500) fd:fd];
            return;
        }
        [self sendJSON:@{@"ok": @YES, @"path": p} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/fs/move"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *from = [json[@"from"] isKindOfClass:[NSString class]] ? json[@"from"] : @"";
        NSString *to = [json[@"to"] isKindOfClass:[NSString class]] ? json[@"to"] : @"";
        BOOL overwrite = [json[@"overwrite"] boolValue];
        NSError *err = nil;
        BOOL ok = [dataEng moveFromPath:from toPath:to overwrite:overwrite error:&err];
        [cfg recordAction:@"fs_move" detail:[NSString stringWithFormat:@"%@ -> %@", from, to] status:(ok ? @"ok" : @"error")];
        if (!ok) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"move_failed"} status:500 fd:fd];
            return;
        }
        [self sendJSON:@{@"ok": @YES, @"from": from, @"to": to} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/photos/save"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *b64 = [json[@"dataBase64"] isKindOfClass:[NSString class]] ? json[@"dataBase64"] : @"";
        NSString *filename = [json[@"filename"] isKindOfClass:[NSString class]] ? json[@"filename"] : nil;
        NSError *err = nil;
        NSDictionary *res = [dataEng savePhotoBase64:b64 filename:filename error:&err];
        if (!res) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"photo_save_failed"} status:500 fd:fd];
            return;
        }
        [cfg recordAction:@"photos_save" detail:res[@"destination"] ?: @"saved" status:@"ok"];
        [self sendJSON:res status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/open-url"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *urlStr = [json[@"url"] isKindOfClass:[NSString class]] ? json[@"url"] : @"";
        NSError *err = nil;
        BOOL ok = [appCtrl openURLString:urlStr error:&err];
        [cfg recordAction:@"open_url" detail:urlStr status:(ok ? @"ok" : @"error")];
        if (!ok) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"open_url_failed"} status:500 fd:fd];
            return;
        }
        [self sendJSON:@{@"ok": @YES, @"url": urlStr} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/shortcut/run"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *name = [json[@"name"] isKindOfClass:[NSString class]] ? json[@"name"] : @"";
        NSString *input = [json[@"input"] isKindOfClass:[NSString class]] ? json[@"input"] : nil;
        NSError *err = nil;
        BOOL ok = [appCtrl runShortcutNamed:name input:input error:&err];
        [cfg recordAction:@"run_shortcut" detail:name status:(ok ? @"ok" : @"error")];
        if (!ok) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"shortcut_failed"} status:500 fd:fd];
            return;
        }
        [self sendJSON:@{@"ok": @YES, @"name": name} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/update/install"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *pkgUrl = [json[@"url"] isKindOfClass:[NSString class]] ? json[@"url"] : @"";
        NSError *err = nil;
        BOOL ok = [appCtrl triggerTrollStoreInstallFromURL:pkgUrl error:&err];
        [cfg recordAction:@"trollstore_install" detail:pkgUrl status:(ok ? @"ok" : @"error")];
        if (!ok) {
            [self sendJSON:@{@"error": err.localizedDescription ?: @"trollstore_install_failed"} status:500 fd:fd];
            return;
        }
        [self sendJSON:@{@"ok": @YES, @"url": pkgUrl} status:200 fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/daemon/restart"]) {
        BOOL ok = [appCtrl scheduleDaemonRestart];
        [cfg recordAction:@"daemon_restart" detail:@"Scheduled in-place restart" status:(ok ? @"ok" : @"error")];
        [self sendJSON:@{@"ok": @(ok), @"message": @"Daemon will restart cleanly in ~500ms"} status:(ok ? 200 : 500) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/ax/action"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSString *act = [json[@"action"] isKindOfClass:[NSString class]] ? json[@"action"] : @"press";
        NSString *ref = [json[@"ref"] isKindOfClass:[NSString class]] ? json[@"ref"] : nil;
        NSString *q = [json[@"query"] isKindOfClass:[NSString class]] ? json[@"query"] : nil;
        NSString *txt = [json[@"text"] isKindOfClass:[NSString class]] ? json[@"text"] : nil;
        BOOL submit = [json[@"submit"] boolValue];
        BOOL useHid = [json[@"useHid"] boolValue];
        NSDictionary *res = [axEng performAction:act onRef:ref orQuery:q text:txt submit:submit useHid:useHid];
        [cfg recordAction:@"ax_action"
                   detail:[NSString stringWithFormat:@"%@ ref=%@ q=%@", act, ref ?: @"-", q ?: @"-"]
                   status:([res[@"ok"] boolValue] ? @"ok" : @"error")];
        [self sendJSON:res status:([res[@"ok"] boolValue] ? 200 : 404) fd:fd];
        return;
    }

    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/v1/flow"]) {
        NSDictionary *json = [self parseJSONBody:body];
        NSArray *steps = [json[@"steps"] isKindOfClass:[NSArray class]] ? json[@"steps"] : @[];
        BOOL returnFinalTree = json[@"returnFinalTree"] ? [json[@"returnFinalTree"] boolValue] : YES;
        BOOL stopOnError = json[@"stopOnError"] ? [json[@"stopOnError"] boolValue] : YES;
        NSDictionary *res = [[AiOSFlowRunner sharedRunner] runSteps:steps
                                                    returnFinalTree:returnFinalTree
                                                        stopOnError:stopOnError];
        [cfg recordAction:@"run_flow"
                   detail:[NSString stringWithFormat:@"%@/%@ steps in %@ms", res[@"completedSteps"], res[@"totalSteps"], res[@"elapsedMs"]]
                   status:([res[@"ok"] boolValue] ? @"ok" : @"error")];
        [self sendJSON:res status:([res[@"ok"] boolValue] ? 200 : 422) fd:fd];
        return;
    }

    [self sendJSON:@{@"error": @"not_found", @"path": path} status:404 fd:fd];
}

#pragma mark - Live MJPEG Stream

- (void)handleMJPEGStreamWithQuery:(NSDictionary<NSString *, NSString *> *)query fd:(int)fd {
    double fps = query[@"fps"].length > 0 ? [query[@"fps"] doubleValue] : 4.0;
    fps = fmin(15.0, fmax(1.0, fps));
    CGFloat scale = query[@"scale"].length > 0 ? [query[@"scale"] doubleValue] : 0.4;
    CGFloat quality = query[@"quality"].length > 0 ? [query[@"quality"] doubleValue] : 0.6;
    if (quality > 1.0) quality /= 100.0;

    NSString *head = @"HTTP/1.1 200 OK\r\n"
                     @"Content-Type: multipart/x-mixed-replace; boundary=aiosframe\r\n"
                     @"Cache-Control: no-cache, no-store\r\n"
                     @"Connection: close\r\n"
                     @"Access-Control-Allow-Origin: *\r\n\r\n";
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (![self sendAll:headData.bytes length:headData.length fd:fd]) {
        return;
    }

    useconds_t intervalUs = (useconds_t)(1000000.0 / fps);
    AiOSScreenCapture *cap = [AiOSScreenCapture sharedCapture];

    while (self.running) {
        @autoreleasepool {
            NSData *jpeg = [cap captureJPEGWithScale:scale quality:quality outPixelSize:NULL outLogicalSize:NULL];
            if (jpeg.length > 0) {
                NSString *partHead = [NSString stringWithFormat:
                    @"--aiosframe\r\nContent-Type: image/jpeg\r\nContent-Length: %lu\r\n\r\n",
                    (unsigned long)jpeg.length];
                NSData *partHeadData = [partHead dataUsingEncoding:NSUTF8StringEncoding];
                if (![self sendAll:partHeadData.bytes length:partHeadData.length fd:fd]) break;
                if (![self sendAll:jpeg.bytes length:jpeg.length fd:fd]) break;
                if (![self sendAll:"\r\n" length:2 fd:fd]) break;
            }
        }
        usleep(intervalUs);
    }
}

@end
