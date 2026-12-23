#!/bin/bash
# Exercise SkydiveSoloAudio's actual SkydiveInputQueue with synthetic 333 ms ScreenCaptureKit bursts.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/phonedive-audio.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
cat <<'OBJC'
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <assert.h>
static double captureTime = 1;
typedef OSStatus (^RTCAudioDeviceDeliverRecordedDataBlock)(AudioUnitRenderActionFlags*,AudioTimeStamp*,int,int,AudioBufferList*,void*,id);
OBJC
sed 's/NSProcessInfo.processInfo.systemUptime/captureTime/g; /SkydiveSoloAudio.h/d; /^@implementation SkydiveSoloAudio /,$d' PhoneDiveApp/SkydiveSoloAudio.m
cat <<'OBJC'
int main(void) {
    @autoreleasepool {
        SkydiveInputQueue *q = [SkydiveInputQueue new];
        q->enabled = q->recording = YES;
        q->deliver = ^OSStatus(AudioUnitRenderActionFlags *flags, AudioTimeStamp *time, int bus, int n, AudioBufferList *data, void *unused, id x) {
            assert(n == SkydivePacket);
            return noErr;
        };
        [q->lock lock];
        // One 333 ms burst (16,000 samples @ 48 kHz) fits with zero drops.
        [q pushLocked:[NSMutableData dataWithLength:SkydiveRate * 2 / 3]];
        assert(q->received == 16000 && q->dropped == 0);
        // Back-to-back 333 ms bursts (32,000 samples) overflow cleanly at 480 ms capacity.
        [q pushLocked:[NSMutableData dataWithLength:SkydiveRate * 2 / 3]];
        assert(q->dropped == 32000 - SkydiveCapacity);
        [q discardLocked];
        assert(q->dropped == 32000);
        // Three live 333 ms bursts (48,000 samples total) must yield exactly 100 10 ms packets with 0 burst loss.
        [q pushLocked:[NSMutableData dataWithLength:SkydiveRate * 2 / 3]];
        NSThread *thread = [[NSThread alloc] initWithBlock:^{ [q run]; }];
        [thread start];
        for (NSUInteger burst = 1; burst <= 3; burst++) {
            if (burst > 1) {
                captureTime += 1.0 / 3;
                [q pushLocked:[NSMutableData dataWithLength:SkydiveRate * 2 / 3]];
            }
            NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:3];
            NSUInteger expected = (burst * 16000 / SkydivePacket) * SkydivePacket;
            while (q->delivered < expected && [q->lock waitUntilDate:limit]) {}
            assert(q->delivered == expected && q->dropped == 32000);
        }
        // Stale partial packet (>0.5s) expires, and stale full packet (>0.2s) expires.
        [q pushLocked:[NSMutableData dataWithLength:160 * 2]];
        captureTime += 0.6;
        [q pushLocked:[NSMutableData dataWithLength:SkydivePacket * 2]];
        assert(q->dropped == 32160);
        captureTime += 0.3;
        [q pushLocked:[NSMutableData dataWithLength:SkydivePacket * 2]];
        assert(q->dropped == 32160 + SkydivePacket);
        q->stopped = YES;
        [q discardLocked];
        [q pushLocked:[NSMutableData dataWithLength:SkydivePacket * 2]];
        assert(q->received == 80000 + 160 + 2 * SkydivePacket);
        assert(q->dropped == 32160 + 2 * SkydivePacket);
        [q->lock unlock];
        puts("Passed SkydiveSoloAudio 333 ms burst, bounded overflow, partial-tail carry, drain and stop");
    }
}
OBJC
} > "$work/check.m"
xcrun clang -fobjc-arc -fblocks -framework Foundation -framework AudioToolbox "$work/check.m" -o "$work/check"
"$work/check"
