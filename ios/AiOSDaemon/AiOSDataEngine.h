#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSDataEngine : NSObject

+ (instancetype)sharedEngine;

/// Lists files/directories at `path`.
- (nullable NSDictionary *)listDirectoryAtPath:(NSString *)path
                                     recursive:(BOOL)recursive
                                         limit:(NSUInteger)limit
                                         error:(NSError *_Nullable *_Nullable)error;

/// Returns stat metadata for a file or directory.
- (nullable NSDictionary *)statPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;

/// Reads file contents as UTF-8 or base64 with offset and maxBytes limit.
- (nullable NSDictionary *)readFileAtPath:(NSString *)path
                                 encoding:(NSString *)encoding
                                   offset:(unsigned long long)offset
                                 maxBytes:(NSUInteger)maxBytes
                                    error:(NSError *_Nullable *_Nullable)error;

/// Writes UTF-8 or base64 data to `path`.
- (nullable NSDictionary *)writeFileAtPath:(NSString *)path
                                   content:(NSString *)content
                                  encoding:(NSString *)encoding
                                    append:(BOOL)append
                                createDirs:(BOOL)createDirs
                                     error:(NSError *_Nullable *_Nullable)error;

/// Deletes a file or directory at `path`.
- (BOOL)deletePath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;

/// Moves/renames `fromPath` to `toPath`.
- (BOOL)moveFromPath:(NSString *)fromPath
              toPath:(NSString *)toPath
           overwrite:(BOOL)overwrite
               error:(NSError *_Nullable *_Nullable)error;

/// Reads XML or binary .plist and converts all values to JSON-safe types.
- (nullable NSDictionary *)readPlistAtPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;

/// Executes a read-only SQLite query against any accessible .sqlite/.db file.
- (nullable NSDictionary *)querySQLiteAtPath:(NSString *)path
                                         sql:(NSString *)sql
                                     maxRows:(NSUInteger)maxRows
                                       error:(NSError *_Nullable *_Nullable)error;

/// Lists recent camera roll media directly from /var/mobile/Media/DCIM (works silently even when locked).
- (NSDictionary *)listPhotosWithLimit:(NSUInteger)limit mediaType:(nullable NSString *)mediaType;

/// Reads a photo from DCIM (optionally transcoding HEIC/PNG to JPEG and resizing).
- (nullable NSDictionary *)pullPhotoAtPath:(NSString *)path
                                  maxWidth:(NSInteger)maxWidth
                                   quality:(double)quality
                              convertToJpg:(BOOL)convertToJpg
                                     error:(NSError *_Nullable *_Nullable)error;

/// Saves base64 image data to the iPhone Photos library (or /var/mobile/Media/Downloads fallback).
- (nullable NSDictionary *)savePhotoBase64:(NSString *)base64Data
                                  filename:(nullable NSString *)filename
                                     error:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
