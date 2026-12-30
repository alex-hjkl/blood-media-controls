#import <AppKit/AppKit.h>
#import <MediaPlayer/MediaPlayer.h>
#include "bridge.hpp"

static bool active; // Main thread only. MediaPlayer exposes process-wide centers.

// A signalled source also covers a callback racing the transition into RunInMode.
struct Wake {
    CFRunLoopSourceRef source;
    Wake() {
        CFRunLoopSourceContext context{};
        context.perform = [](void *) {};
        source = CFRunLoopSourceCreate(nullptr, 0, &context);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopDefaultMode);
    }
    ~Wake() { CFRelease(source); }
};

struct Session {
    std::shared_ptr<Wake> wake = std::make_shared<Wake>();
    std::shared_ptr<Inbox> inbox = std::make_shared<Inbox>();
    NSArray<MPRemoteCommand *> *commands;
    NSMutableArray *tokens = [NSMutableArray array];
    NSString *artURL;
    MPMediaItemArtwork *artwork;
};

static double argument(Key key, MPRemoteCommandEvent *event) {
    switch (key) {
        case Forward: case Backward:
            return [(MPSkipIntervalCommandEvent *)event interval] * 1e6;
        case Position: return [(MPChangePlaybackPositionCommandEvent *)event positionTime] * 1e6;
        case Rewind: case FastForward: return [(MPSeekCommandEvent *)event type] == MPSeekCommandEventTypeBeginSeeking;
        case Rate: return [(MPChangePlaybackRateCommandEvent *)event playbackRate];
        case Shuffle: return [(MPChangeShuffleModeCommandEvent *)event shuffleType] != MPShuffleTypeOff;
        case Repeat: {
            auto mode = [(MPChangeRepeatModeCommandEvent *)event repeatType];
            return mode == MPRepeatTypeOne ? 1 : mode == MPRepeatTypeAll ? 2 : 0;
        }
        default: return 0;
    }
}

uintptr_t bmc_create(uint64_t) {
    @autoreleasepool {
        if (![NSThread isMainThread] || active) return 0;
        auto center = MPRemoteCommandCenter.sharedCommandCenter;
        if (!center) return 0;
        auto s = new Session();
        active = true;
        s->commands = @[center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
            center.stopCommand, center.nextTrackCommand, center.previousTrackCommand,
            center.skipForwardCommand, center.skipBackwardCommand, center.changePlaybackPositionCommand,
            center.seekBackwardCommand, center.seekForwardCommand, center.changeShuffleModeCommand,
            center.changeRepeatModeCommand, center.changePlaybackRateCommand, center.likeCommand,
            center.dislikeCommand, center.bookmarkCommand];
        center.skipForwardCommand.preferredIntervals = @[@15];
        center.skipBackwardCommand.preferredIntervals = @[@15];
        auto inbox = s->inbox;
        auto wake = s->wake;
        unsigned index = 0;
        for (MPRemoteCommand *command in s->commands) {
            Key key = static_cast<Key>(++index);
            command.enabled = NO;
            id token = [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
                if (!inbox->push(key, argument(key, event))) return MPRemoteCommandHandlerStatusCommandFailed;
                CFRunLoopSourceSignal(wake->source);
                CFRunLoopWakeUp(CFRunLoopGetMain());
                return MPRemoteCommandHandlerStatusSuccess;
            }];
            [s->tokens addObject:token];
        }
        return reinterpret_cast<uintptr_t>(s);
    }
}

void bmc_destroy(uintptr_t handle) {
    @autoreleasepool {
        auto s = reinterpret_cast<Session *>(handle);
        s->inbox->close();
        CFRunLoopSourceInvalidate(s->wake->source);
        NSUInteger index = 0;
        for (MPRemoteCommand *command in s->commands) {
            [command removeTarget:s->tokens[index++]];
            command.enabled = NO;
        }
        auto info = MPNowPlayingInfoCenter.defaultCenter;
        info.playbackState = MPNowPlayingPlaybackStateStopped;
        info.nowPlayingInfo = nil;
        delete s;
        active = false;
    }
}

static NSString *text(const uint8_t *p, size_t n) {
    return n ? [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] : @"";
}

int bmc_publish(uintptr_t handle, const Snapshot *v,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu) {
    @autoreleasepool {
        auto s = reinterpret_cast<Session *>(handle);
        auto info = MPNowPlayingInfoCenter.defaultCenter;
        auto center = MPRemoteCommandCenter.sharedCommandCenter;
        NSString *url = text(art, nu);
        if (![s->artURL isEqual:url]) {
            s->artURL = url;
            s->artwork = nil;
            NSURL *file = [NSURL URLWithString:url];
            if (file.isFileURL && !file.host.length) {
                NSImage *image = [[NSImage alloc] initWithContentsOfURL:file];
                if (image && image.size.width > 0 && image.size.height > 0) {
                    s->artwork = [[MPMediaItemArtwork alloc] initWithBoundsSize:image.size
                        requestHandler:^NSImage *(CGSize){ return image; }];
                }
            }
        }
        s->inbox->update(*v);
        unsigned index = 0;
        for (MPRemoteCommand *command in s->commands) command.enabled = v->allows(++index);
        center.changeRepeatModeCommand.currentRepeatType = v->repeat == 1 ? MPRepeatTypeOne :
            v->repeat == 2 ? MPRepeatTypeAll : MPRepeatTypeOff;
        center.changeShuffleModeCommand.currentShuffleType = v->shuffle ? MPShuffleTypeItems : MPShuffleTypeOff;
        NSMutableOrderedSet *rates = [NSMutableOrderedSet orderedSetWithObject:@(v->low)];
        for (NSNumber *x in @[@0.5, @0.75, @1, @1.25, @1.5, @2])
            if (x.doubleValue >= v->low && x.doubleValue <= v->high) [rates addObject:x];
        [rates addObject:@(v->high)];
        center.changePlaybackRateCommand.supportedPlaybackRates = rates.array;
        if (v->present) {
            NSMutableDictionary *d = [@{
                MPMediaItemPropertyTitle: text(title, nt),
                MPMediaItemPropertyArtist: text(artist, na),
                MPMediaItemPropertyAlbumTitle: text(album, nb),
                MPNowPlayingInfoPropertyExternalContentIdentifier: [@(v->id) stringValue],
                MPNowPlayingInfoPropertyElapsedPlaybackTime: @(v->position / 1e6),
                MPNowPlayingInfoPropertyPlaybackRate: @(v->playback == 2 ? v->rate : 0)
            } mutableCopy];
            if (v->duration) d[MPMediaItemPropertyPlaybackDuration] = @(v->duration / 1e6);
            if (s->artwork) d[MPMediaItemPropertyArtwork] = s->artwork;
            info.nowPlayingInfo = d;
        } else info.nowPlayingInfo = nil;
        info.playbackState = v->playback == 2 ? MPNowPlayingPlaybackStatePlaying :
            v->playback == 1 ? MPNowPlayingPlaybackStatePaused : MPNowPlayingPlaybackStateStopped;
        return 0;
    }
}

int bmc_next(uintptr_t handle, uint32_t ms, double *value) {
    auto s = reinterpret_cast<Session *>(handle);
    auto end = NSProcessInfo.processInfo.systemUptime + ms / 1000.0;
    for (;;) {
        @autoreleasepool {
            int key = s->inbox->pop(value);
            double left = end - NSProcessInfo.processInfo.systemUptime;
            if (key || left <= 0) return key;
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, left, true);
        }
    }
}
