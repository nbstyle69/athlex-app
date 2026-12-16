#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and returns the NSException it raised, or nil. Swift cannot
/// catch Objective-C exceptions, and AVAudioEngine raises them (connect,
/// start, scheduleBuffer with a mismatched format…): uncaught, they kill the
/// app. Own name, not RTRCatchException: both modules link into one binary.
NSException * _Nullable TBCatchException(void (NS_NOESCAPE ^block)(void));

NS_ASSUME_NONNULL_END
