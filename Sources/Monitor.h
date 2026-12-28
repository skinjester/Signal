#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
void SignalStart(void);
NSString *SignalSnapshot(void);
void SignalClearEvents(void);
void SignalClearRemovedUSB(void);
void SignalRefreshMIDI(void);
void SignalSetAudioMetering(BOOL enabled);
NSString *SignalAudioLevels(void);
void SignalStop(void);
NS_ASSUME_NONNULL_END
