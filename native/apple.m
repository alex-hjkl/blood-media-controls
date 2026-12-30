#import <AppKit/AppKit.h>
#import <MediaPlayer/MediaPlayer.h>
#include "bridge.h"

static bool active; // Main thread only. MediaPlayer exposes process-wide centers.

// A signalled source covers a callback racing the transition into RunInMode.
static void wake(void *context) { (void)context; }

@interface BMCInbox : NSObject {
@public
    Inbox queue;
    CFRunLoopSourceRef source;
}
@end

@implementation BMCInbox
- (instancetype)init {
    if ((self = [super init])) {
        CFRunLoopSourceContext context = {0};
        context.perform = wake;
        source = CFRunLoopSourceCreate(NULL, 0, &context);
        if (!source) return nil;
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopDefaultMode);
    }
    return self;
}
- (void)dealloc { if (source) CFRelease(source); }
@end

@interface BMCSession : NSObject {
@public
    BMCInbox *inbox;
    NSDictionary<NSNumber *, MPRemoteCommand *> *commands;
    NSMutableDictionary *savedEnabled;
    NSArray *forward, *backward, *rates;
    MPRepeatType repeat;
    MPShuffleType shuffle;
    NSDictionary *savedInfo;
    MPNowPlayingPlaybackState savedState;
    NSMutableDictionary *metadata;
    NSMutableDictionary *tokens;
    NSData *artData;
    NSString *artURL;
    MPMediaItemArtwork *artwork;
}
@end
@implementation BMCSession
@end

static double argument(Key key, MPRemoteCommandEvent *event) {
    switch (key) {
        case Forward: case Backward:
            return [(MPSkipIntervalCommandEvent *)event interval] * 1e6;
        case Position: return [(MPChangePlaybackPositionCommandEvent *)event positionTime] * 1e6;
        case Rewind: case FastForward: return [(MPSeekCommandEvent *)event type] == MPSeekCommandEventTypeBeginSeeking;
        case Rate: return [(MPChangePlaybackRateCommandEvent *)event playbackRate];
        case Shuffle: return [(MPChangeShuffleModeCommandEvent *)event shuffleType] != MPShuffleTypeOff;
        case Repeat: {
            MPRepeatType mode = [(MPChangeRepeatModeCommandEvent *)event repeatType];
            return mode == MPRepeatTypeOne ? 1 : mode == MPRepeatTypeAll ? 2 : 0;
        }
        default: return 0;
    }
}

static MPRemoteCommandHandlerStatus deliver(BMCInbox *inbox, Key key, MPRemoteCommandEvent *event) {
    double value = argument(key, event);
    @synchronized (inbox) {
        if (!push(&inbox->queue, key, value)) return MPRemoteCommandHandlerStatusCommandFailed;
    }
    CFRunLoopSourceSignal(inbox->source);
    CFRunLoopWakeUp(CFRunLoopGetMain());
    return MPRemoteCommandHandlerStatusSuccess;
}

static uintptr_t create_session(uint64_t window, unsigned targetLimit) {
    @autoreleasepool {
        (void)window;
        if (![NSThread isMainThread] || active) return 0;
        MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
        if (!center) return 0;
        BMCSession *s = [BMCSession new];
        s->tokens = [NSMutableDictionary dictionary];
        s->savedEnabled = [NSMutableDictionary dictionary];
        s->inbox = [BMCInbox new];
        if (!s->inbox) return 0;
        active = true;
        s->commands = @{
            @(Play): center.playCommand,
            @(Pause): center.pauseCommand,
            @(Toggle): center.togglePlayPauseCommand,
            @(Stop): center.stopCommand,
            @(Next): center.nextTrackCommand,
            @(Previous): center.previousTrackCommand,
            @(Forward): center.skipForwardCommand,
            @(Backward): center.skipBackwardCommand,
            @(Position): center.changePlaybackPositionCommand,
            @(Rewind): center.seekBackwardCommand,
            @(FastForward): center.seekForwardCommand,
            @(Shuffle): center.changeShuffleModeCommand,
            @(Repeat): center.changeRepeatModeCommand,
            @(Rate): center.changePlaybackRateCommand,
            @(Like): center.likeCommand,
            @(Dislike): center.dislikeCommand,
            @(Bookmark): center.bookmarkCommand,
        };
        s->forward = center.skipForwardCommand.preferredIntervals;
        s->backward = center.skipBackwardCommand.preferredIntervals;
        s->rates = center.changePlaybackRateCommand.supportedPlaybackRates;
        s->repeat = center.changeRepeatModeCommand.currentRepeatType;
        s->shuffle = center.changeShuffleModeCommand.currentShuffleType;
        s->savedInfo = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
        s->savedState = MPNowPlayingInfoCenter.defaultCenter.playbackState;
        center.skipForwardCommand.preferredIntervals = @[@15];
        center.skipBackwardCommand.preferredIntervals = @[@15];
        BMCInbox *inbox = s->inbox;
        for (NSNumber *number in s->commands) {
            MPRemoteCommand *command = s->commands[number];
            Key key = (Key)number.unsignedIntValue;
            s->savedEnabled[number] = @(command.enabled);
            command.enabled = NO;
            id token = s->tokens.count == targetLimit ? nil : [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
                return deliver(inbox, key, event);
            }];
            if (!token) {
                bmc_destroy((uintptr_t)CFBridgingRetain(s));
                return 0;
            }
            s->tokens[number] = token;
        }
        return (uintptr_t)CFBridgingRetain(s);
    }
}

uintptr_t bmc_create(uint64_t window) {
    return create_session(window, UINT_MAX);
}

void bmc_destroy(uintptr_t handle) {
    @autoreleasepool {
        BMCSession *s = CFBridgingRelease((void *)handle);
        @synchronized (s->inbox) { s->inbox->queue.closed = true; }
        CFRunLoopSourceInvalidate(s->inbox->source);
        for (NSNumber *number in s->savedEnabled) {
            MPRemoteCommand *command = s->commands[number];
            id token = s->tokens[number];
            if (token) [command removeTarget:token];
            command.enabled = [s->savedEnabled[number] boolValue];
        }
        MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
        center.skipForwardCommand.preferredIntervals = s->forward;
        center.skipBackwardCommand.preferredIntervals = s->backward;
        center.changePlaybackRateCommand.supportedPlaybackRates = s->rates;
        center.changeRepeatModeCommand.currentRepeatType = s->repeat;
        center.changeShuffleModeCommand.currentShuffleType = s->shuffle;
        MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
        info.nowPlayingInfo = s->savedInfo;
        info.playbackState = s->savedState;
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
        BMCSession *s = (__bridge BMCSession *)(void *)handle;
        MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
        MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
        Snapshot old;
        @synchronized (s->inbox) {
            old = s->inbox->queue.current;
            update(&s->inbox->queue, v);
        }
        if (old.enabled != v->enabled) {
            for (NSNumber *key in s->commands) s->commands[key].enabled = allows(v, key.unsignedIntValue);
        }
        if (!old.rate || old.repeat != v->repeat)
            center.changeRepeatModeCommand.currentRepeatType = v->repeat == 1 ? MPRepeatTypeOne :
                v->repeat == 2 ? MPRepeatTypeAll : MPRepeatTypeOff;
        if (!old.rate || old.shuffle != v->shuffle)
            center.changeShuffleModeCommand.currentShuffleType = v->shuffle ? MPShuffleTypeItems : MPShuffleTypeOff;
        if (old.low != v->low || old.high != v->high) {
            NSMutableOrderedSet *rates = [NSMutableOrderedSet orderedSetWithObject:@(v->low)];
            for (NSNumber *x in @[@0.5, @0.75, @1, @1.25, @1.5, @2])
                if (x.doubleValue >= v->low && x.doubleValue <= v->high) [rates addObject:x];
            [rates addObject:@(v->high)];
            center.changePlaybackRateCommand.supportedPlaybackRates = rates.array;
        }
        if (v->metadata_changed) {
            NSData *data = v->embedded ? [NSData dataWithBytes:art length:nu] : nil;
            NSString *url = v->embedded ? nil : text(art, nu);
            if (data ? ![data isEqual:s->artData] : ![url isEqual:s->artURL]) {
                s->artURL = url;
                s->artData = data;
                s->artwork = nil;
                NSImage *image = nil;
                if (data) image = [[NSImage alloc] initWithData:data];
                else if (url.length) {
                    NSURL *file = [NSURL URLWithString:url];
                    if (file.isFileURL && !file.host.length) image = [[NSImage alloc] initWithContentsOfURL:file];
                }
                if (image.size.width > 0 && image.size.height > 0) {
                    s->artwork = [[MPMediaItemArtwork alloc] initWithBoundsSize:image.size
                        requestHandler:^NSImage *(CGSize size){ (void)size; return image; }];
                }
            }
            s->metadata = v->present ? [@{
                MPMediaItemPropertyTitle: text(title, nt),
                MPMediaItemPropertyArtist: text(artist, na),
                MPMediaItemPropertyAlbumTitle: text(album, nb),
                MPNowPlayingInfoPropertyExternalContentIdentifier: [@(v->id) stringValue]
            } mutableCopy] : nil;
            if (v->duration) s->metadata[MPMediaItemPropertyPlaybackDuration] = @(v->duration / 1e6);
            if (s->artwork) s->metadata[MPMediaItemPropertyArtwork] = s->artwork;
        }
        if (v->metadata_changed || old.position != v->position || old.playback != v->playback ||
            old.rate != v->rate || v->playback == 2) {
            s->metadata[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(v->position / 1e6);
            s->metadata[MPNowPlayingInfoPropertyPlaybackRate] = @(v->playback == 2 && !v->buffering ? v->rate : 0);
            info.nowPlayingInfo = s->metadata;
        }
        if (!old.rate || old.playback != v->playback)
            info.playbackState = v->playback == 2 ? MPNowPlayingPlaybackStatePlaying :
                v->playback == 1 ? MPNowPlayingPlaybackStatePaused : MPNowPlayingPlaybackStateStopped;
        return 0;
    }
}

int bmc_next(uintptr_t handle, uint32_t ms, double *value) {
    BMCSession *s = (__bridge BMCSession *)(void *)handle;
    // A UI host already services the run loop. Its per-frame poll needs only the inbox.
    if (!ms) {
        @synchronized (s->inbox) { return pop(&s->inbox->queue, value); }
    }
    double end = NSProcessInfo.processInfo.systemUptime + ms / 1000.0;
    for (;;) {
        @autoreleasepool {
            int key;
            @synchronized (s->inbox) { key = pop(&s->inbox->queue, value); }
            double left = end - NSProcessInfo.processInfo.systemUptime;
            if (key || left <= 0) return key;
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, left, true);
        }
    }
}
