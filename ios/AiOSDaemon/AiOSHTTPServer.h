#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSHTTPServer : NSObject

@property (nonatomic, assign, readonly) uint16_t port;
@property (nonatomic, assign, readonly) BOOL running;

- (instancetype)initWithPort:(uint16_t)port;
- (BOOL)startWithError:(NSError *_Nullable *_Nullable)error;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
