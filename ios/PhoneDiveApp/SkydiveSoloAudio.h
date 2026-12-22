// Adapted for PhoneDive from PallavAg/mobile-dive & JuanQuenga/skydive-ios (Apache-2.0).
#import <WebRTC/RTCAudioDevice.h>

NS_ASSUME_NONNULL_BEGIN

/// Custom WebRTC RTCAudioDevice fed 48 kHz mono Int16 PCM from ScreenCaptureKit's microphone track.
/// Never opens hardware audio units or modifies AVAudioSession.
@interface SkydiveSoloAudio : NSObject <RTCAudioDevice>
@property(nonatomic) BOOL enabled;
- (void)pushPCM:(NSData *)pcm NS_SWIFT_NAME(pushPCM(_:));
- (void)stop;

@property(nonatomic, readonly) NSUInteger inputFrames;
@property(nonatomic, readonly) NSUInteger deliveredFrames;
@property(nonatomic, readonly) NSUInteger droppedFrames;
@property(nonatomic, readonly) BOOL hasSignal;
@property(nonatomic, readonly) int32_t lastStatus;
@end

NS_ASSUME_NONNULL_END
