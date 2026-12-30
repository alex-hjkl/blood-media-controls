# blood-media-controls

[![CI](https://github.com/alex-hjkl/blood-media-controls/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/alex-hjkl/blood-media-controls/actions/workflows/ci.yml)

Publish Now Playing information and receive system media requests from Blood.
Your player owns playback. There is no audio engine, UI dependency, background
worker or required event loop.

The package name is `media`. It pins [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
and [blood-bus 0.7.0](https://github.com/alex-hjkl/blood-bus/tree/v0.7.0).
Linux and macOS have been exercised locally. **Windows support is experimental.**
The SMTC smoke test and demo passed on Windows Server 2025 in CI. Hardware key routing and
headset behavior depend on OS policy and have not been verified.

## Try it

Install the pinned compiler, Git, Python 3 and Clang. Use Xcode on macOS.
Windows needs LLVM, the MSVC C tools and a Windows 10 or 11 SDK.

```sh
blood pkg fetch
python3 examples/build.py --only demo --release
./build/demo
```

The silent demo has two tracks, each three minutes long. Try the system's
play/pause and skip buttons. Which player gets hardware and headset commands
depends on OS focus and session policy. A silent command-line application may
not be chosen by the system. The demo logs requests to stderr. Stop the demo
with Ctrl+C or MPRIS Quit. For a finite open/publish/wait/close check set
`MEDIA_SMOKE=1`. The [minimal example](examples/minimal.blood) exits on Stop or
after ten idle seconds.

On Linux, try this isolated session instead of using the desktop bus.

```sh
dbus-run-session -- bash -ec '
    build/demo &
    pid=$!
    trap "kill $pid 2>/dev/null || true" EXIT
    name=org.mpris.MediaPlayer2.blood_demo
    gdbus wait --session --timeout 5 "$name"
    playerctl -p blood_demo play
    playerctl -p blood_demo position 12
    playerctl -p blood_demo metadata
    gdbus call --session --dest "$name" --object-path /org/mpris/MediaPlayer2 \
        --method org.mpris.MediaPlayer2.Quit
    wait "$pid"
'
```

## Use in a project

For a standalone application, start with this `package.blood`. In an existing
project, merge the dependency, capabilities and grant. Run `blood pkg lock`
and commit the lockfile. A workspace puts the toolchain
and grants in its root manifest. Blood checks transitive grants even when
building a target where the bus code is eliminated.

```blood
Package {
    name: "app"
    toolchain: "0.0.28"
    caps: [.Net, .Clock, .Env, .Fs, .Random]
    ffi: Ffi {}
    deps: [Dep {
        name: "media"
        source: .Git { url: "https://github.com/alex-hjkl/blood-media-controls.git", tag: "v0.2.0" }
        caps: [.Net, .Clock, .Env, .Fs, .Random]
        allow_ffi: true
    }]
    grants: [Grant {
        via: ["media", "bus"]
        source: .Git { url: "https://github.com/alex-hjkl/blood-bus.git" }
        caps: [.Net, .Clock, .Env, .Fs, .Random]
        allow_ffi: true
    }]
}
```

Start with [minimal.blood](examples/minimal.blood) as your main file and
run `blood run app.main`. The essential operations inside the host scope are

```blood
let state = media.State {
    track: .Some(media.Track { id: 1, title: "Signal" }),
    playback: .Paused
}
let controls = media.open(media.Config { id: "signal", identity: "Signal" }, state)?
defer media.Controls.close(move controls)
let request = controls.wait(10000)?
if request is .Some(.Play) {
    state.playback = .Playing
    controls.publish(state)?
}
```

Use `provide { media.Host }` at the application
root. If your application already provides `std.sys.Host`, add `std.os.Libc` and
`media.Native` alongside it instead. The public operations can fail with `media.Error` and `std.sys.IoError`.
Blood checks that each linear session is consumed exactly once. Keep operations
on the owning thread, on the main thread for macOS. Leave the scope normally
to run deferred cleanup, including on errors. Abrupt process termination and
Blood traps skip defers.

### State and requests

- Publish the initial snapshot at open. After a request, ask the engine to
  perform it, then publish the actual result. You can ignore requests. Success
  at the protocol boundary means the request was accepted for delivery.
- Times use signed **microseconds**. A zero duration means unknown. Keep a
  stable numeric ID for the current item and change it when replacing that
  item. Set `track = .None`, disable seeking and zero the position to clear it.
- `Seek(delta)` is relative and may span the full signed 64-bit range.
  `Position(target)` is absolute. Use `state.seek_target_us(delta)` to clamp a
  relative seek without overflow, as in [the demo](examples/demo.blood). Pass
  `controls.publish(state, .Seeked)?` after a discontinuity to emit MPRIS Seeked.
- Supply a fresh position when changing rate or playback. Linux extrapolates
  from the monotonic clock on reads, clamped to known duration. macOS and
  Windows receive the native timeline. Continuous progress updates are unnecessary.
- Play, pause and stop are enabled by default. Change `state.actions` and
  publish again to change availability. Toggle follows the action applicable
  to the current playback state. Set a positive rate interval containing
  1.0 to allow speed changes. Volume is a finite nonnegative multiplier.
- Text fields accept at most 65,535 UTF-8 bytes and no interior NUL.
  Position and duration must be in 0 through 9,007,199,254,740,991 µs.
  `state.validate()?` and `config.validate()?` work without host services.
  `Error.Invalid(field)` identifies the rejected field, for example
  `.Invalid(.Duration)` or `.Invalid(.RateRange)`.
- Supply a trusted JPEG or PNG thumbnail in `Track.artwork_bytes` (up to 512 KiB)
  or set `artwork_url`. They are mutually exclusive. The format check inspects
  signatures only. Decode and resize untrusted images before passing them in.
  Embedded artwork stays in memory. MPRIS clients vary in data URI support.
- Set `State.buffering` while a playing stream stalls. This freezes the timeline
  without changing toggle intent. Publish a fresh position when resuming. On Linux
  the resume also emits MPRIS Seeked, since clients extrapolate through the stall.
- Put an artwork URI in `Track.artwork_url`. Use a trusted local `file:///`
  URL for portability. The platform notes below cover loader restrictions.
- Use lowercase URI schemes without a colon in `Config.schemes`. An empty list
  disables OpenUri. Treat requests, especially URIs, as untrusted. Validate the
  resource, MIME type and access policy before opening anything. Never execute
  the string as a command.

### Delivery and recovery

`wait(ms)` returns one owned request or `.None`. A positive wait services
native events. On macOS it runs the default CFRunLoop mode. On Windows it
dispatches thread messages and preserves WM_QUIT. Either can run other
application handlers. Inside a UI event loop use `poll()` to drain already
available work without a nested wait. On macOS a zero-timeout poll only checks the inbox. The native adapters queue up to 64
requests. Overflow rejects the newest request and reports `Error.Overflow`
once before delivering the remaining queue. Switching tracks discards stale
position, skip, feedback and scan-start requests. Transport commands and scan
releases survive if still enabled. For example, two quick Next presses advance
twice when the new item also allows Next. Disabling an action drops pending
requests for it, even if you immediately enable it again. Narrowing the rate
range or shortening the track drops requests outside the new limits.

On Linux, keep servicing the connection even when paused. A pass handles
up to 64 inbound steps to avoid starvation. For readiness-based integration,
[register the socket](examples/reactor.blood) on your poller, call `poll()`
until empty and check `media.linux.needs_dispatch(controls)` before sleeping. Deregister before
closing. Input timeouts preserve partial frames. D-Bus replies and publication
have separate one-second write deadlines. Opening uses a five-second deadline.

Validation errors and overflow leave the session usable. Calling `wait`,
`poll`, `publish` or Linux poller registration and removal on a different thread
returns `Error.WrongThread`. Closing on a different thread violates an assertion.
Keep the deferred close in the scope that opened the session.
Transport or native failures can leave partial updates. Further operations
return `Error.Disconnected`. Close the session, apply your
own reconnect backoff and open again with the latest state. `Error.Bus`
preserves the underlying bus error. `Error.Unavailable` means native acquisition
failed. `Error.Native` identifies the failing operation and signed platform error code.

## Platform capabilities

| Feature | Linux MPRIS | macOS MediaPlayer | Windows SMTC |
|---|---|---|---|
| Play, pause, stop, next, previous | Yes | Yes | Yes |
| Toggle | PlayPause | Toggle command | Separate Play and Pause |
| Relative seek | Signed offset | Skip commands, 15 s preferred | No |
| Absolute position | Track ID checked | Scrubber | Position request |
| Rewind and fast-forward | Relative Seek | Begin and end | Button press only |
| Shuffle, repeat, speed | Writable properties | Change commands | Change requests |
| Player volume | Writable property | No | No |
| Metadata, playing state and timing | Yes | Yes | Implemented |
| Artwork | URI or embedded data URI | Local file URL or bytes | URI or in-memory stream |
| Buffering | Frozen position | Playing at zero rate | Changing |
| Additional actions | Raise, Quit, OpenUri | Like, dislike, bookmark | Record, channel up/down |
| Multiple players | Unique names | One per process | One per HWND |

The matrix describes the adapters. OS versions, remote devices and clients
decide which controls appear. Windows CI checks SMTC state and command delivery with a synthetic event.
Desktop shell behavior and physical devices still need manual testing.
`Rewind(.Begin)` and `FastForward(.Begin)` indicate a press. Only macOS supplies
the corresponding `.End` events. Feedback actions on macOS are
requests without a persistent rating or negative-feedback state.

- **Linux** uses pure Blood and blood-bus over the session bus. Choose an
  MPRIS name suffix such as `player.instance42`. Duplicate claims fail.
  The service implements the root and Player interfaces, with no TrackList,
  playlists or fullscreen management. The protocol has no per-command flags
  for several writable properties. Unsupported writes fail even when a client
  shows the control. MPRIS clients must use the current track path when seeking.
- **macOS** uses the shared command and Now Playing centers. Reserve them for
  this library while open. Closing removes its target tokens and restores
  the previous command configuration and Now Playing information. Artwork loads synchronously from a trusted
  local file URL and is cached by URL. Change the URL to refresh it.
- **Windows** creates a hidden window by default. To use an existing top-level
  window on the calling thread, set `Config.window` to `.Hwnd(handle)`. Close before destroying a
  supplied window. WinRT handles artwork URI access. Some shells cannot load
  local or restricted resources. SMTC has no enable switches for every event,
  so the adapter filters unsupported requests.

## Development

See [development and verification](DEVELOPMENT.md) for build commands, local
blood-bus testing, native declarations and CI requirements.

### Design references

The contract follows [MPRIS Player](https://specifications.freedesktop.org/mpris/latest/Player_Interface.html)
and [Root](https://specifications.freedesktop.org/mpris/latest/Media_Player.html),
Apple's [command center](https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter)
and [Now Playing center](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter),
and Microsoft's [SMTC](https://learn.microsoft.com/en-us/uwp/api/windows.media.systemmediatransportcontrols)
and [desktop interop](https://learn.microsoft.com/en-us/windows/win32/api/systemmediatransportcontrolsinterop/nf-systemmediatransportcontrolsinterop-isystemmediatransportcontrolsinterop-getforwindow).
[Souvlaki](https://github.com/Sinono3/souvlaki), [mpv](https://github.com/mpv-player/mpv/blob/master/osdep/mac/remote_command_center.swift)
and [Chromium](https://github.com/chromium/chromium/blob/main/components/system_media_controls/system_media_controls.h)
informed the split between OS requests, enabled actions and player-owned state.

## License

[MIT](LICENSE)
