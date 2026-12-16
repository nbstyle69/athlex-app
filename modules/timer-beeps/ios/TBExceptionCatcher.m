#import "TBExceptionCatcher.h"

NSException *TBCatchException(void (NS_NOESCAPE ^block)(void)) {
  @try {
    block();
    return nil;
  } @catch (NSException *exception) {
    return exception;
  }
}
