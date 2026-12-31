#import "AiOSDataEngine.h"
#import <ImageIO/ImageIO.h>
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>
#import <sqlite3.h>

@implementation AiOSDataEngine

+ (instancetype)sharedEngine {
    static AiOSDataEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (NSError *)errorWithCode:(NSInteger)code message:(NSString *)msg {
    return [NSError errorWithDomain:@"com.aios.data"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg ?: @"unknown_error"}];
}

- (NSString *)normalizePath:(NSString *)rawPath {
    if (rawPath.length == 0) return @"/var/mobile";
    if ([rawPath isEqualToString:@"~"] || [rawPath hasPrefix:@"~/"]) {
        return [@"/var/mobile" stringByAppendingString:[rawPath substringFromIndex:1]];
    }
    return [rawPath stringByStandardizingPath];
}

- (NSDictionary *)entryMetadataForPath:(NSString *)fullPath attrs:(NSDictionary *)attrs {
    NSString *fileType = attrs[NSFileType] ?: @"";
    BOOL isDir = [fileType isEqualToString:NSFileTypeDirectory];
    BOOL isSymlink = [fileType isEqualToString:NSFileTypeSymbolicLink];
    NSDate *mtime = attrs[NSFileModificationDate];
    NSNumber *size = attrs[NSFileSize] ?: @(0);
    NSNumber *perms = attrs[NSFilePosixPermissions] ?: @(0);
    return @{
        @"name": [fullPath lastPathComponent] ?: @"",
        @"path": fullPath,
        @"isDir": @(isDir),
        @"isSymlink": @(isSymlink),
        @"size": size,
        @"mtime": mtime ? @(llround([mtime timeIntervalSince1970])) : @(0),
        @"mode": [NSString stringWithFormat:@"%04lo", (unsigned long)[perms unsignedLongValue]],
    };
}

#pragma mark - Filesystem

- (nullable NSDictionary *)listDirectoryAtPath:(NSString *)rawPath
                                     recursive:(BOOL)recursive
                                         limit:(NSUInteger)limit
                                         error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDir]) {
        if (error) *error = [self errorWithCode:404 message:@"Path not found"];
        return nil;
    }
    if (!isDir) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:error];
        if (!attrs) return nil;
        return @{
            @"path": path,
            @"entries": @[[self entryMetadataForPath:path attrs:attrs]],
            @"truncated": @NO,
        };
    }

    NSUInteger maxItems = limit > 0 ? MIN(limit, (NSUInteger)2000) : 500;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    BOOL truncated = NO;

    if (!recursive) {
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:path error:error];
        if (!names) return nil;
        NSArray<NSString *> *sorted = [names sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *name in sorted) {
            if (entries.count >= maxItems) {
                truncated = YES;
                break;
            }
            NSString *child = [path stringByAppendingPathComponent:name];
            NSDictionary *attrs = [fm attributesOfItemAtPath:child error:nil] ?: @{};
            [entries addObject:[self entryMetadataForPath:child attrs:attrs]];
        }
    } else {
        NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:path];
        NSString *rel = nil;
        while ((rel = [en nextObject]) != nil) {
            if (entries.count >= maxItems) {
                truncated = YES;
                break;
            }
            NSString *child = [path stringByAppendingPathComponent:rel];
            NSDictionary *attrs = [fm attributesOfItemAtPath:child error:nil] ?: @{};
            [entries addObject:[self entryMetadataForPath:child attrs:attrs]];
        }
    }

    return @{
        @"path": path,
        @"count": @(entries.count),
        @"truncated": @(truncated),
        @"entries": entries,
    };
}

- (nullable NSDictionary *)statPath:(NSString *)rawPath error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:error];
    if (!attrs) return nil;
    return [self entryMetadataForPath:path attrs:attrs];
}

- (nullable NSDictionary *)readFileAtPath:(NSString *)rawPath
                                 encoding:(NSString *)encoding
                                   offset:(unsigned long long)offset
                                 maxBytes:(NSUInteger)maxBytes
                                    error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:error];
    if (!attrs) return nil;
    if ([attrs[NSFileType] isEqualToString:NSFileTypeDirectory]) {
        if (error) *error = [self errorWithCode:400 message:@"Path is a directory"];
        return nil;
    }

    unsigned long long totalSize = [attrs[NSFileSize] unsignedLongLongValue];
    NSUInteger limit = maxBytes > 0 ? MIN(maxBytes, (NSUInteger)(20 * 1024 * 1024)) : (4 * 1024 * 1024);

    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) {
        if (error) *error = [self errorWithCode:403 message:@"Cannot open file for reading"];
        return nil;
    }
    @try {
        if (offset > 0) {
            [fh seekToFileOffset:offset];
        }
        NSData *data = [fh readDataOfLength:limit];
        [fh closeFile];

        BOOL wantBase64 = [encoding isEqualToString:@"base64"];
        NSString *outStr = nil;
        NSString *usedEnc = wantBase64 ? @"base64" : @"utf8";
        if (!wantBase64) {
            outStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!outStr) {
                usedEnc = @"base64";
                outStr = [data base64EncodedStringWithOptions:0];
            }
        } else {
            outStr = [data base64EncodedStringWithOptions:0];
        }

        return @{
            @"path": path,
            @"encoding": usedEnc,
            @"totalSize": @(totalSize),
            @"offset": @(offset),
            @"bytesRead": @(data.length),
            @"eof": @(offset + data.length >= totalSize),
            @"content": outStr ?: @"",
        };
    } @catch (NSException *ex) {
        [fh closeFile];
        if (error) *error = [self errorWithCode:500 message:ex.reason ?: @"read_failed"];
        return nil;
    }
}

- (nullable NSDictionary *)writeFileAtPath:(NSString *)rawPath
                                   content:(NSString *)content
                                  encoding:(NSString *)encoding
                                    append:(BOOL)append
                                createDirs:(BOOL)createDirs
                                     error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    NSData *data = nil;
    if ([encoding isEqualToString:@"base64"]) {
        data = [[NSData alloc] initWithBase64EncodedString:content ?: @""
                                                   options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!data) {
            if (error) *error = [self errorWithCode:400 message:@"Invalid base64 content"];
            return nil;
        }
    } else {
        data = [(content ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *parent = [path stringByDeletingLastPathComponent];
    if (createDirs && parent.length > 0 && ![fm fileExistsAtPath:parent]) {
        if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) {
            return nil;
        }
    }

    if (append && [fm fileExistsAtPath:path]) {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            if (error) *error = [self errorWithCode:403 message:@"Cannot open file for appending"];
            return nil;
        }
        [fh seekToEndOfFile];
        [fh writeData:data];
        [fh closeFile];
    } else {
        if (![data writeToFile:path options:NSDataWritingAtomic error:error]) {
            return nil;
        }
    }

    return @{
        @"ok": @YES,
        @"path": path,
        @"bytesWritten": @(data.length),
    };
}

- (BOOL)deletePath:(NSString *)rawPath error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    // Hard safety guard against wiping critical system roots.
    NSSet<NSString *> *protected = [NSSet setWithArray:@[@"/", @"/var", @"/var/mobile", @"/var/mobile/Library", @"/System", @"/Applications"]];
    if ([protected containsObject:path]) {
        if (error) *error = [self errorWithCode:403 message:@"Refusing to delete protected system root path"];
        return NO;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:path error:error];
}

- (BOOL)moveFromPath:(NSString *)rawFrom
              toPath:(NSString *)rawTo
           overwrite:(BOOL)overwrite
               error:(NSError *_Nullable *_Nullable)error {
    NSString *fromPath = [self normalizePath:rawFrom];
    NSString *toPath = [self normalizePath:rawTo];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (overwrite && [fm fileExistsAtPath:toPath]) {
        if (![fm removeItemAtPath:toPath error:error]) return NO;
    }
    return [fm moveItemAtPath:fromPath toPath:toPath error:error];
}

#pragma mark - Plist Reader

- (id)jsonSafeObject:(id)obj {
    if (!obj || obj == [NSNull null]) return [NSNull null];
    if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]]) {
        return obj;
    }
    if ([obj isKindOfClass:[NSDate class]]) {
        static NSISO8601DateFormatter *iso = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ iso = [[NSISO8601DateFormatter alloc] init]; });
        return [iso stringFromDate:(NSDate *)obj] ?: @"";
    }
    if ([obj isKindOfClass:[NSData class]]) {
        NSData *d = (NSData *)obj;
        if (d.length > 4096) {
            return @{ @"_type": @"base64_truncated", @"length": @(d.length), @"preview": [[d subdataWithRange:NSMakeRange(0, 256)] base64EncodedStringWithOptions:0] };
        }
        return @{ @"_type": @"base64", @"data": [d base64EncodedStringWithOptions:0] };
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *arr = [NSMutableArray arrayWithCapacity:[(NSArray *)obj count]];
        for (id item in (NSArray *)obj) {
            [arr addObject:[self jsonSafeObject:item]];
        }
        return arr;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id key, id val, BOOL *stop) {
            (void)stop;
            dict[[key description]] = [self jsonSafeObject:val];
        }];
        return dict;
    }
    return [obj description];
}

- (nullable NSDictionary *)readPlistAtPath:(NSString *)rawPath error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
    if (!data) return nil;

    NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListImmutable
                                                          format:&format
                                                           error:error];
    if (!plist) return nil;

    NSString *fmtStr = (format == NSPropertyListBinaryFormat_v1_0) ? @"binary" : @"xml";
    return @{
        @"path": path,
        @"format": fmtStr,
        @"data": [self jsonSafeObject:plist],
    };
}

#pragma mark - SQLite Read-Only Query

- (nullable NSDictionary *)querySQLiteAtPath:(NSString *)rawPath
                                         sql:(NSString *)sql
                                     maxRows:(NSUInteger)maxRows
                                       error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    if (sql.length == 0) {
        if (error) *error = [self errorWithCode:400 message:@"SQL query is required"];
        return nil;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = [self errorWithCode:404 message:@"SQLite database file not found"];
        return nil;
    }

    // Open strictly read-only to prevent corrupting live iOS system/app databases.
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(path.UTF8String, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || !db) {
        NSString *msg = db ? [NSString stringWithUTF8String:sqlite3_errmsg(db)] : @"Failed to open SQLite database";
        if (db) sqlite3_close(db);
        if (error) *error = [self errorWithCode:500 message:msg];
        return nil;
    }
    sqlite3_busy_timeout(db, 2000);

    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL);
    if (rc != SQLITE_OK || !stmt) {
        NSString *msg = [NSString stringWithUTF8String:sqlite3_errmsg(db)];
        sqlite3_close(db);
        if (error) *error = [self errorWithCode:400 message:msg];
        return nil;
    }

    if (!sqlite3_stmt_readonly(stmt)) {
        sqlite3_finalize(stmt);
        sqlite3_close(db);
        if (error) *error = [self errorWithCode:403 message:@"Only read-only SQLite statements (SELECT / PRAGMA / EXPLAIN) are permitted"];
        return nil;
    }

    int colCount = sqlite3_column_count(stmt);
    NSMutableArray<NSString *> *columns = [NSMutableArray arrayWithCapacity:(NSUInteger)MAX(0, colCount)];
    for (int i = 0; i < colCount; i++) {
        const char *cname = sqlite3_column_name(stmt, i);
        [columns addObject:cname ? [NSString stringWithUTF8String:cname] : [NSString stringWithFormat:@"col_%d", i]];
    }

    NSUInteger rowLimit = maxRows > 0 ? MIN(maxRows, (NSUInteger)1000) : 200;
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    BOOL truncated = NO;

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        if (rows.count >= rowLimit) {
            truncated = YES;
            break;
        }
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithCapacity:(NSUInteger)colCount];
        for (int i = 0; i < colCount; i++) {
            NSString *col = columns[(NSUInteger)i];
            int colType = sqlite3_column_type(stmt, i);
            if (colType == SQLITE_NULL) {
                row[col] = [NSNull null];
            } else if (colType == SQLITE_INTEGER) {
                row[col] = @(sqlite3_column_int64(stmt, i));
            } else if (colType == SQLITE_FLOAT) {
                row[col] = @(sqlite3_column_double(stmt, i));
            } else if (colType == SQLITE_TEXT) {
                const unsigned char *txt = sqlite3_column_text(stmt, i);
                row[col] = txt ? [NSString stringWithUTF8String:(const char *)txt] : @"";
            } else if (colType == SQLITE_BLOB) {
                int len = sqlite3_column_bytes(stmt, i);
                const void *blob = sqlite3_column_blob(stmt, i);
                if (blob && len > 0) {
                    int previewLen = MIN(len, 512);
                    NSData *d = [NSData dataWithBytes:blob length:(NSUInteger)previewLen];
                    row[col] = @{ @"_blobLength": @(len), @"base64Preview": [d base64EncodedStringWithOptions:0] };
                } else {
                    row[col] = @"";
                }
            }
        }
        [rows addObject:row];
    }

    sqlite3_finalize(stmt);
    sqlite3_close(db);

    return @{
        @"path": path,
        @"columns": columns,
        @"rowCount": @(rows.count),
        @"truncated": @(truncated),
        @"rows": rows,
    };
}

#pragma mark - Photos (DCIM Direct + ImageIO)

- (NSDictionary *)listPhotosWithLimit:(NSUInteger)limit mediaType:(nullable NSString *)mediaType {
    NSString *dcimRoot = @"/var/mobile/Media/DCIM";
    NSFileManager *fm = [NSFileManager defaultManager];
    NSSet *imageExts = [NSSet setWithArray:@[@"jpg", @"jpeg", @"heic", @"png", @"webp", @"gif"]];
    NSSet *videoExts = [NSSet setWithArray:@[@"mov", @"mp4", @"m4v"]];

    NSString *filter = mediaType.length > 0 ? [mediaType lowercaseString] : @"all";
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];

    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:dcimRoot];
    NSString *rel = nil;
    while ((rel = [en nextObject]) != nil) {
        NSString *ext = [[rel pathExtension] lowercaseString];
        BOOL isImg = [imageExts containsObject:ext];
        BOOL isVid = [videoExts containsObject:ext];
        if (!isImg && !isVid) continue;
        if ([filter isEqualToString:@"image"] && !isImg) continue;
        if ([filter isEqualToString:@"video"] && !isVid) continue;

        NSString *fullPath = [dcimRoot stringByAppendingPathComponent:rel];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs) continue;
        NSDate *mtime = attrs[NSFileModificationDate];
        [items addObject:@{
            @"name": [fullPath lastPathComponent],
            @"path": fullPath,
            @"mediaType": isImg ? @"image" : @"video",
            @"ext": ext,
            @"size": attrs[NSFileSize] ?: @(0),
            @"mtime": mtime ? @(llround([mtime timeIntervalSince1970])) : @(0),
        }];
    }

    // Newest first
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"mtime"] compare:a[@"mtime"]];
    }];

    NSUInteger maxItems = limit > 0 ? MIN(limit, (NSUInteger)200) : 30;
    NSArray *sliced = items.count > maxItems ? [items subarrayWithRange:NSMakeRange(0, maxItems)] : items;
    return @{
        @"totalFound": @(items.count),
        @"count": @(sliced.count),
        @"photos": sliced,
    };
}

- (nullable NSDictionary *)pullPhotoAtPath:(NSString *)rawPath
                                  maxWidth:(NSInteger)maxWidth
                                   quality:(double)quality
                              convertToJpg:(BOOL)convertToJpg
                                     error:(NSError *_Nullable *_Nullable)error {
    NSString *path = [self normalizePath:rawPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = [self errorWithCode:404 message:@"Photo file not found"];
        return nil;
    }

    NSString *ext = [[path pathExtension] lowercaseString];
    BOOL isVideo = [@[@"mov", @"mp4", @"m4v"] containsObject:ext];
    if (isVideo || (!convertToJpg && maxWidth <= 0)) {
        NSData *raw = [NSData dataWithContentsOfFile:path options:0 error:error];
        if (!raw) return nil;
        if (raw.length > 24 * 1024 * 1024) {
            if (error) *error = [self errorWithCode:413 message:@"Media exceeds 24MB limit; use fs_read with offset/maxBytes instead"];
            return nil;
        }
        return @{
            @"path": path,
            @"mimeType": isVideo ? @"video/quicktime" : @"application/octet-stream",
            @"size": @(raw.length),
            @"dataBase64": [raw base64EncodedStringWithOptions:0],
        };
    }

    NSURL *fileURL = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)fileURL, NULL);
    if (!src) {
        if (error) *error = [self errorWithCode:500 message:@"Failed to decode image with ImageIO"];
        return nil;
    }

    CGImageRef cgImg = NULL;
    if (maxWidth > 0) {
        NSDictionary *thumbOpts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maxWidth),
        };
        cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    } else {
        cgImg = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    }
    CFRelease(src);

    if (!cgImg) {
        if (error) *error = [self errorWithCode:500 message:@"Failed to render image frame"];
        return nil;
    }

    double q = fmin(1.0, fmax(0.1, quality > 1.0 ? quality / 100.0 : quality));
    NSMutableData *jpgData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)jpgData, CFSTR("public.jpeg"), 1, NULL);
    if (!dest) {
        CGImageRelease(cgImg);
        if (error) *error = [self errorWithCode:500 message:@"Failed to create JPEG encoder"];
        return nil;
    }
    CGImageDestinationAddImage(dest, cgImg, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(q),
    });
    BOOL ok = CGImageDestinationFinalize(dest);
    size_t outW = CGImageGetWidth(cgImg);
    size_t outH = CGImageGetHeight(cgImg);
    CFRelease(dest);
    CGImageRelease(cgImg);

    if (!ok) {
        if (error) *error = [self errorWithCode:500 message:@"JPEG encoding failed"];
        return nil;
    }

    return @{
        @"path": path,
        @"mimeType": @"image/jpeg",
        @"width": @(outW),
        @"height": @(outH),
        @"size": @(jpgData.length),
        @"dataBase64": [jpgData base64EncodedStringWithOptions:0],
    };
}

- (nullable NSDictionary *)savePhotoBase64:(NSString *)base64Data
                                  filename:(nullable NSString *)filename
                                     error:(NSError *_Nullable *_Nullable)error {
    NSData *imgData = [[NSData alloc] initWithBase64EncodedString:base64Data ?: @""
                                                          options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!imgData || imgData.length == 0) {
        if (error) *error = [self errorWithCode:400 message:@"Invalid base64 image data"];
        return nil;
    }

    NSString *safeName = filename.length > 0 ? [filename lastPathComponent] : [NSString stringWithFormat:@"AiOS_%ld.jpg", (long)[[NSDate date] timeIntervalSince1970]];
    NSString *tmpPath = [@"/tmp" stringByAppendingPathComponent:safeName];
    if (![imgData writeToFile:tmpPath options:NSDataWritingAtomic error:error]) {
        return nil;
    }

    // Try saving directly to Photos library via PHPhotoLibrary.
    __block BOOL savedToPhotos = NO;
    __block NSError *phErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
        [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:[NSURL fileURLWithPath:tmpPath]];
    } completionHandler:^(BOOL success, NSError * _Nullable err) {
        savedToPhotos = success;
        phErr = err;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)));

    if (savedToPhotos) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
        return @{ @"ok": @YES, @"destination": @"PhotosLibrary", @"filename": safeName };
    }

    // Fallback: save to /var/mobile/Media/Downloads so it's immediately accessible in Files/Filza.
    NSString *downloadsDir = @"/var/mobile/Media/Downloads";
    [[NSFileManager defaultManager] createDirectoryAtPath:downloadsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dstPath = [downloadsDir stringByAppendingPathComponent:safeName];
    [[NSFileManager defaultManager] removeItemAtPath:dstPath error:nil];
    [[NSFileManager defaultManager] moveItemAtPath:tmpPath toPath:dstPath error:nil];
    return @{
        @"ok": @YES,
        @"destination": dstPath,
        @"filename": safeName,
        @"photosWarning": phErr.localizedDescription ?: @"PHPhotoLibrary unavailable from headless daemon; saved to /var/mobile/Media/Downloads",
    };
}

@end
