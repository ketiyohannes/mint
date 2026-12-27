// host.Sound.Live: the chime as an NSSound made once from the samples sound.blood synthesizes.
// The test host's guard blocks NSSound, so a test there can ask for a chime and hear nothing.
#import <AppKit/AppKit.h>
#include "answer.h"

// 0 when AppKit cannot read the data as a sound.
uint64_t mint_host_sound_new(const uint8_t *wav, size_t len) {
    @autoreleasepool {
        NSSound *s = [[NSSound alloc] initWithData:[NSData dataWithBytes:wav length:len]];
        return s == nil ? 0 : (uint64_t)(uintptr_t)CFBridgingRetain(s);
    }
}

// Seconds, as AppKit read them.
double mint_host_sound_duration(uint64_t sound) {
    if (sound == 0) return 0;
    return ((__bridge NSSound *)(void *)(uintptr_t)sound).duration;
}

// 1 when it started. With no audio output NSSound declines and this answers 0: the chime is a
// courtesy, and the timer's notice still tells the learner.
int32_t mint_host_sound_play(uint64_t sound) {
    if (sound == 0) return 0;
    @autoreleasepool {
        NSSound *s = (__bridge NSSound *)(void *)(uintptr_t)sound;
        // A second chime while the first still rings starts it over instead of being dropped.
        [s stop];
        return [s play] ? 1 : 0;
    }
}

void mint_host_sound_free(uint64_t sound) {
    if (sound == 0) return;
    @autoreleasepool {
        NSSound *s = (NSSound *)CFBridgingRelease((CFTypeRef)(void *)(uintptr_t)sound);
        [s stop];
    }
}
