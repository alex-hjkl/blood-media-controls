#include "../native/apple.m"
#include <assert.h>

int main() {
    @autoreleasepool {
        for (int i = 0; i < 3; ++i) {
            uintptr_t h = bmc_create(0);
            assert(h && !bmc_create(0));
            Snapshot s = {42, 60000000, 2000000, 1.5, 1, 2, 1u << Play, 2, 1, 1, 1};
            const uint8_t title[] = "Test";
            assert(!bmc_publish(h, &s, title, 4, NULL, 0, NULL, 0, NULL, 0));
            MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
            MPRemoteCommandCenter *commands = MPRemoteCommandCenter.sharedCommandCenter;
            assert(commands.playCommand.enabled && !commands.pauseCommand.enabled);
            assert([info.nowPlayingInfo[MPMediaItemPropertyTitle] isEqual:@"Test"]);
            assert([info.nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] == 2);
            assert(info.playbackState == MPNowPlayingPlaybackStatePlaying);
            BMCInbox *inbox = ((__bridge BMCSession *)(void *)h)->inbox;
            assert(deliver(inbox, Pause, nil) == MPRemoteCommandHandlerStatusCommandFailed);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                assert(deliver(inbox, Play, nil) == MPRemoteCommandHandlerStatusSuccess);
            });
            double value;
            assert(bmc_next(h, 500, &value) == Play);
            bmc_destroy(h);
            assert(deliver(inbox, Play, nil) == MPRemoteCommandHandlerStatusCommandFailed);
            assert(!info.nowPlayingInfo && !commands.playCommand.enabled);
        }
    }
}
