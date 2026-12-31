#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AiOSFlowRunner : NSObject

+ (instancetype)sharedRunner;

/// Executes an ordered list of UI/app actions locally on the iPhone with fast condition polling
/// (eliminating cloud LLM round-trips between consecutive UI steps).
- (NSDictionary *)runSteps:(NSArray<NSDictionary *> *)steps
           returnFinalTree:(BOOL)returnFinalTree
                stopOnError:(BOOL)stopOnError;

@end

NS_ASSUME_NONNULL_END
