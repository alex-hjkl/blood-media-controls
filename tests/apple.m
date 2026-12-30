#include "../native/apple.m"
#include <assert.h>

int main() {
    @autoreleasepool {
        NSString *name = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"tiff"];
        NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:2 pixelsHigh:2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:8 bitsPerPixel:32];
        memset(bitmap.bitmapData, 0xff, 16);
        assert([bitmap.TIFFRepresentation writeToURL:url atomically:YES]);
        NSData *bytes = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        for (int i = 0; i < 3; ++i) {
            MPRemoteCommandCenter.sharedCommandCenter.pauseCommand.enabled = YES;
            MPRemoteCommandCenter.sharedCommandCenter.playCommand.enabled = NO;
            MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
            NSArray *intervals = center.skipForwardCommand.preferredIntervals;
            assert(!create_session(0, i * 8));
            assert(!center.playCommand.enabled && center.pauseCommand.enabled);
            assert(intervals == center.skipForwardCommand.preferredIntervals ||
                   [intervals isEqual:center.skipForwardCommand.preferredIntervals]);
            uintptr_t h = bmc_create(0);
            assert(h && !bmc_create(0));
            Snapshot s = {42, 60000000, 2000000, 1.5, 1, 2, 1u << Play, 2, 1, 1, 1, 1, 0, 0};
            const uint8_t title[] = "Test";
            assert(!bmc_publish(h, &s, title, 4, NULL, 0, NULL, 0, bytes.bytes, bytes.length));
            MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
            MPRemoteCommandCenter *commands = MPRemoteCommandCenter.sharedCommandCenter;
            assert(commands.playCommand.enabled && !commands.pauseCommand.enabled);
            assert([info.nowPlayingInfo[MPMediaItemPropertyTitle] isEqual:@"Test"]);
            assert([info.nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] == 2);
            assert(info.playbackState == MPNowPlayingPlaybackStatePlaying);
            MPMediaItemArtwork *cover = info.nowPlayingInfo[MPMediaItemPropertyArtwork];
            assert(cover && [cover imageWithSize:CGSizeMake(2, 2)]);
            BMCInbox *inbox = ((__bridge BMCSession *)(void *)h)->inbox;
            assert(deliver(inbox, Pause, nil) == MPRemoteCommandHandlerStatusCommandFailed);
            double value;
            __block BOOL ran = NO;
            CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{ ran = YES; });
            assert(!bmc_next(h, 0, &value));
            assert(deliver(inbox, Play, nil) == MPRemoteCommandHandlerStatusSuccess);
            assert(bmc_next(h, 0, &value) == Play);
            assert(!bmc_next(h, 0, &value) && !ran);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                assert(deliver(inbox, Play, nil) == MPRemoteCommandHandlerStatusSuccess);
            });
            assert(bmc_next(h, 500, &value) == Play);
            s.metadata_changed = 0;
            s.position = 3000000;
            assert(!bmc_publish(h, &s, NULL, 0, NULL, 0, NULL, 0, NULL, 0));
            assert([info.nowPlayingInfo[MPMediaItemPropertyTitle] isEqual:@"Test"]);
            assert(info.nowPlayingInfo[MPMediaItemPropertyArtwork] == cover);
            s.metadata_changed = 1;
            NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            s.embedded = 1;
            s.buffering = 1;
            assert(!bmc_publish(h, &s, title, 4, NULL, 0, NULL, 0, png.bytes, png.length));
            assert(info.playbackState == MPNowPlayingPlaybackStatePlaying);
            assert([info.nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] doubleValue] == 0);
            MPMediaItemArtwork *embedded = info.nowPlayingInfo[MPMediaItemPropertyArtwork];
            assert(embedded && embedded != cover && [embedded imageWithSize:CGSizeMake(2, 2)]);
            s.embedded = 0;
            s.buffering = 0;
            s.present = 0;
            s.playback = 0;
            assert(!bmc_publish(h, &s, NULL, 0, NULL, 0, NULL, 0, NULL, 0));
            assert(!info.nowPlayingInfo);
            dispatch_group_t callbacks = dispatch_group_create();
            dispatch_queue_t workers = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
            for (int j = 0; j < 4; ++j) {
                dispatch_group_async(callbacks, workers, ^{
                    for (int k = 0; k < 500; ++k) deliver(inbox, Play, nil);
                });
            }
            bmc_destroy(h);
            assert(!dispatch_group_wait(callbacks, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)));
            assert(deliver(inbox, Play, nil) == MPRemoteCommandHandlerStatusCommandFailed);
            assert(!info.nowPlayingInfo && !commands.playCommand.enabled && commands.pauseCommand.enabled);
        }
        assert([NSFileManager.defaultManager removeItemAtURL:url error:NULL]);
    }
}
