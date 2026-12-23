// Adapted for PhoneDive from PallavAg/mobile-dive & JuanQuenga/skydive-ios (Apache-2.0).
#import "SkydiveSoloAudio.h"
#import <mach/mach_time.h>

// Keep a 333 ms ScreenCaptureKit capture burst (16,000 samples @ 48 kHz) plus headroom.
enum { SkydiveRate = 48000, SkydivePacket = SkydiveRate / 100, SkydiveCapacity = SkydivePacket * 48 };

@interface SkydiveInputQueue : NSObject {
@public
    NSCondition *lock;
    RTCAudioDeviceDeliverRecordedDataBlock deliver;
    BOOL enabled, recording, stopped, signal;
    NSUInteger received, delivered, dropped;
    OSStatus status;
@private
    BOOL sending;
    __weak NSThread *sender;
    int16_t samples[SkydiveCapacity];
    NSUInteger count, head;
    double lastPush;
}
- (void)run;
- (void)discardLocked;
- (void)pushLocked:(NSData *)pcm;
@end

@implementation SkydiveInputQueue
- (instancetype)init {
    if ((self = [super init])) lock = [[NSCondition alloc] init];
    return self;
}

- (void)discardLocked {
    dropped += count;
    head = count = 0;
    lastPush = 0;
    signal = NO;
    memset(samples, 0, sizeof(samples));
    [lock broadcast];
    while (sending && NSThread.currentThread != sender)
        [lock wait];
}

- (void)pushLocked:(NSData *)pcm {
    if (!enabled || !recording || stopped || !deliver || !pcm.length) return;
    if (pcm.length % sizeof(int16_t)) { status = kAudio_ParamError; return; }
    const double now = NSProcessInfo.processInfo.systemUptime;
    // A 333 ms buffer leaves a fraction of one 10 ms packet (160 samples). Keep that
    // tail for the next buffer without extending the lifetime of a full-packet backlog.
    const double expiry = count < SkydivePacket ? 0.5 : 0.2;
    if (count && now - lastPush > expiry) {
        dropped += count;
        count = head = 0;
    }
    lastPush = now;
    NSUInteger n = pcm.length / sizeof(int16_t);
    received += n;
    const uint8_t *bytes = pcm.bytes;
    if (n > SkydiveCapacity) {
        dropped += n - SkydiveCapacity;
        bytes += (n - SkydiveCapacity) * sizeof(int16_t);
        n = SkydiveCapacity;
    }
    if (count + n > SkydiveCapacity) {
        NSUInteger excess = count + n - SkydiveCapacity;
        head = (head + excess) % SkydiveCapacity;
        count -= excess;
        dropped += excess;
    }
    NSUInteger tail = (head + count) % SkydiveCapacity;
    NSUInteger first = MIN(n, SkydiveCapacity - tail);
    memcpy(samples + tail, bytes, first * sizeof(int16_t));
    if (n > first) memcpy(samples, bytes + first * sizeof(int16_t), (n - first) * sizeof(int16_t));
    count += n;
    if (count >= SkydivePacket) [lock signal];
}

- (void)run {
    @autoreleasepool {
        int16_t frame[SkydivePacket];
        UInt64 offset = 0;

        [lock lock];
        sender = NSThread.currentThread;
        while (!stopped) {
            @autoreleasepool {
                if (!enabled || !recording || !deliver || count < SkydivePacket) {
                    [lock wait];
                    continue;
                }
                double now = NSProcessInfo.processInfo.systemUptime;
                if (now - lastPush > 0.2) {
                    [self discardLocked];
                    continue;
                }
                NSUInteger first = MIN((NSUInteger)SkydivePacket, SkydiveCapacity - head);
                memcpy(frame, samples + head, first * sizeof(int16_t));
                if (first < SkydivePacket) memcpy(frame + first, samples, (SkydivePacket - first) * sizeof(int16_t));
                head = (head + SkydivePacket) % SkydiveCapacity;
                count -= SkydivePacket;
                if (!signal) {
                    for (NSUInteger i = 0; i < SkydivePacket; i++) {
                        if (frame[i] > 3 || frame[i] < -3) { signal = YES; break; }
                    }
                }
                RTCAudioDeviceDeliverRecordedDataBlock callback = deliver;
                sending = YES;
                [lock unlock];

                AudioBufferList input = { .mNumberBuffers = 1, .mBuffers = {{1, sizeof(frame), frame}} };
                AudioTimeStamp time = {
                    .mSampleTime = (Float64)offset,
                    .mHostTime = mach_absolute_time(),
                    .mFlags = kAudioTimeStampSampleTimeValid | kAudioTimeStampHostTimeValid
                };
                AudioUnitRenderActionFlags flags = 0;
                OSStatus result = callback(&flags, &time, 1, SkydivePacket, &input, NULL, nil);
                offset += SkydivePacket;
                memset(frame, 0, sizeof(frame));
                callback = nil;

                [lock lock];
                if (result == noErr) delivered += SkydivePacket;
                else { status = result; dropped += SkydivePacket; }
                sending = NO;
                [lock broadcast];
            }
        }
        [lock unlock];
    }
}
@end

@implementation SkydiveSoloAudio {
    SkydiveInputQueue *_queue;
    id<RTCAudioDeviceDelegate> _delegate;
    BOOL _inputReady, _outputReady, _playing;
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = [[SkydiveInputQueue alloc] init];
        SkydiveInputQueue *queue = _queue;
        NSThread *worker = [[NSThread alloc] initWithBlock:^{ [queue run]; }];
        worker.name = @"PhoneDive Skydive microphone";
        worker.qualityOfService = NSQualityOfServiceUserInitiated;
        [worker start];
    }
    return self;
}

- (void)pushPCM:(NSData *)pcm {
    [_queue->lock lock];
    [_queue pushLocked:pcm];
    [_queue->lock unlock];
}
- (void)setEnabled:(BOOL)enabled {
    [_queue->lock lock];
    _queue->enabled = enabled && !_queue->stopped;
    if (!_queue->enabled) [_queue discardLocked];
    [_queue->lock unlock];
}
- (void)stop {
    [_queue->lock lock];
    _queue->enabled = NO;
    _queue->recording = NO;
    _queue->stopped = YES;
    [_queue discardLocked];
    [_queue->lock unlock];
}
- (void)dealloc { [self stop]; }

#define READ_STATE(type, name, field) \
- (type)name { [_queue->lock lock]; type value = _queue->field; [_queue->lock unlock]; return value; }
READ_STATE(BOOL, enabled, enabled)
READ_STATE(NSUInteger, inputFrames, received)
READ_STATE(NSUInteger, deliveredFrames, delivered)
READ_STATE(NSUInteger, droppedFrames, dropped)
READ_STATE(BOOL, hasSignal, signal)
READ_STATE(int32_t, lastStatus, status)
READ_STATE(BOOL, isRecording, recording)
#undef READ_STATE

- (double)deviceInputSampleRate { return SkydiveRate; }
- (double)deviceOutputSampleRate { return SkydiveRate; }
- (NSTimeInterval)inputIOBufferDuration { return (double)SkydivePacket / (double)SkydiveRate; }
- (NSTimeInterval)outputIOBufferDuration { return (double)SkydivePacket / (double)SkydiveRate; }
- (NSInteger)inputNumberOfChannels { return 1; }
- (NSInteger)outputNumberOfChannels { return 1; }
- (NSTimeInterval)inputLatency { return (double)SkydivePacket / (double)SkydiveRate; }
- (NSTimeInterval)outputLatency { return 0; }

- (BOOL)isInitialized { return _delegate != nil; }
- (BOOL)initializeWithDelegate:(id<RTCAudioDeviceDelegate>)delegate {
    RTCAudioDeviceDeliverRecordedDataBlock callback = delegate.deliverRecordedData;
    if (!callback) return NO;
    [_queue->lock lock];
    BOOL ready = !_queue->stopped;
    if (ready) {
        _delegate = delegate;
        _queue->deliver = [callback copy];
    }
    [_queue->lock unlock];
    return ready;
}
- (BOOL)terminateDevice {
    [self stopRecording];
    [_queue->lock lock];
    _queue->deliver = nil;
    [_queue->lock unlock];
    _delegate = nil;
    _inputReady = _outputReady = _playing = NO;
    return YES;
}

- (BOOL)isRecordingInitialized { return _inputReady; }
- (BOOL)initializeRecording { return _inputReady = _delegate != nil; }
- (BOOL)startRecording {
    [_queue->lock lock];
    BOOL ready = _inputReady && _queue->deliver && !_queue->stopped;
    _queue->recording = ready;
    [_queue->lock unlock];
    return ready;
}
- (BOOL)stopRecording {
    [_queue->lock lock];
    _queue->recording = NO;
    [_queue discardLocked];
    [_queue->lock unlock];
    return YES;
}

- (BOOL)isPlayoutInitialized { return _outputReady; }
- (BOOL)initializePlayout { return _outputReady = YES; }
- (BOOL)isPlaying { return _playing; }
- (BOOL)startPlayout { return _playing = YES; }
- (BOOL)stopPlayout { _playing = NO; return YES; }
@end
