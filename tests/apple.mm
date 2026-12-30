#include "../native/apple.mm"
#include <cassert>

int main() {
    @autoreleasepool {
        for (int i = 0; i < 3; ++i) {
            auto h = bmc_create(0);
            assert(h && !bmc_create(0));
            Snapshot s{42, 60000000, 2000000, 1.5, 1, 2, 1u << Play, 2, 1, 1, 1};
            const uint8_t title[] = "Test";
            assert(!bmc_publish(h, &s, title, 4, nullptr, 0, nullptr, 0, nullptr, 0));
            auto info = MPNowPlayingInfoCenter.defaultCenter;
            auto commands = MPRemoteCommandCenter.sharedCommandCenter;
            assert(commands.playCommand.enabled && !commands.pauseCommand.enabled);
            assert([info.nowPlayingInfo[MPMediaItemPropertyTitle] isEqual:@"Test"]);
            assert([info.nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] == 2);
            assert(info.playbackState == MPNowPlayingPlaybackStatePlaying);
            auto inbox = reinterpret_cast<Session *>(h)->inbox;
            dispatch_async(dispatch_get_main_queue(), ^{
                assert(inbox->push(Play));
            });
            double value;
            assert(bmc_next(h, 500, &value) == Play);
            bmc_destroy(h);
            assert(!inbox->push(Play));
            assert(!info.nowPlayingInfo && !commands.playCommand.enabled);
        }
    }
}
