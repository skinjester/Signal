#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
extern NSString *const AudioMeterUIDPrefix;
void AudioMeterSetEnabled(BOOL enabled);
// desired maps a device UID to @{@"streams": NSNumber, @"channels": NSNumber, @"rate": NSNumber}.
// Instrument keys carry @"processes" and @"outputs", one entry per output device with
// @"uid", @"streams", @"rate", @"processes" and the 1-based stereo pair @"left"/@"right".
void AudioMeterSync(NSDictionary<NSString *, NSDictionary *> *desired);
NSString *AudioMeterLevels(void);
void AudioMeterStop(void);
NS_ASSUME_NONNULL_END
