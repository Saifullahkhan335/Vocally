#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Lets Swift code catch Objective-C exceptions, which some Apple APIs raise instead of returning an error
/// (AVAudioEngine, for one). Swift can't catch them. Left alone, AppKit catches them at the top of the event
/// loop after they have unwound through Swift concurrency's bookkeeping, and the app crashes soon after.
@interface ExceptionCatcher : NSObject

/// Runs `block` and returns the Objective-C exception it raised, or nil if it raised none.
+ (nullable NSException *)catching:(NS_NOESCAPE void (^)(void))block;

@end

NS_ASSUME_NONNULL_END
