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
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopDefaultMode);
    }
    return self;
}
- (void)dealloc { CFRelease(source); }
@end

@interface BMCSession : NSObject {
@public
    BMCInbox *inbox;
    NSArray<MPRemoteCommand *> *commands;
    NSMutableArray *tokens;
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

uintptr_t bmc_create(uint64_t window) {
    @autoreleasepool {
        (void)window;
        if (![NSThread isMainThread] || active) return 0;
        MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
        if (!center) return 0;
        BMCSession *s = [BMCSession new];
        s->tokens = [NSMutableArray array];
        s->inbox = [BMCInbox new];
        active = true;
        s->commands = @[center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
            center.stopCommand, center.nextTrackCommand, center.previousTrackCommand,
            center.skipForwardCommand, center.skipBackwardCommand, center.changePlaybackPositionCommand,
            center.seekBackwardCommand, center.seekForwardCommand, center.changeShuffleModeCommand,
            center.changeRepeatModeCommand, center.changePlaybackRateCommand, center.likeCommand,
            center.dislikeCommand, center.bookmarkCommand];
        center.skipForwardCommand.preferredIntervals = @[@15];
        center.skipBackwardCommand.preferredIntervals = @[@15];
        BMCInbox *inbox = s->inbox;
        unsigned index = 0;
        for (MPRemoteCommand *command in s->commands) {
            Key key = (Key)++index;
            command.enabled = NO;
            id token = [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
                return deliver(inbox, key, event);
            }];
            [s->tokens addObject:token];
        }
        return (uintptr_t)CFBridgingRetain(s);
    }
}

void bmc_destroy(uintptr_t handle) {
    @autoreleasepool {
        BMCSession *s = CFBridgingRelease((void *)handle);
        @synchronized (s->inbox) { s->inbox->queue.closed = true; }
        CFRunLoopSourceInvalidate(s->inbox->source);
        NSUInteger index = 0;
        for (MPRemoteCommand *command in s->commands) {
            [command removeTarget:s->tokens[index++]];
            command.enabled = NO;
        }
        MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
        info.playbackState = MPNowPlayingPlaybackStateStopped;
        info.nowPlayingInfo = nil;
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
        NSString *url = text(art, nu);
        if (![s->artURL isEqual:url]) {
            s->artURL = url;
            s->artwork = nil;
            NSURL *file = [NSURL URLWithString:url];
            if (file.isFileURL && !file.host.length) {
                NSImage *image = [[NSImage alloc] initWithContentsOfURL:file];
                if (image && image.size.width > 0 && image.size.height > 0) {
                    s->artwork = [[MPMediaItemArtwork alloc] initWithBoundsSize:image.size
                        requestHandler:^NSImage *(CGSize size){ (void)size; return image; }];
                }
            }
        }
        @synchronized (s->inbox) { update(&s->inbox->queue, v); }
        unsigned index = 0;
        for (MPRemoteCommand *command in s->commands) command.enabled = allows(v, ++index);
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
    BMCSession *s = (__bridge BMCSession *)(void *)handle;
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
