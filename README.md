# blood-media-controls

Publish Now Playing information and receive system media requests from Blood.
Your player owns playback. There is no audio engine, UI dependency, background
worker or required event loop.

The package name is `media`. It pins [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
and [blood-bus 0.6.0](https://github.com/alex-hjkl/blood-bus/tree/v0.6.0).
Linux and macOS have been exercised locally. The current Windows adapter is
unverified. The Windows CI job builds and runs a separate SMTC smoke test.

## Try it

Install the pinned compiler, Git, Python 3 and Clang. Use Xcode on macOS.
Windows needs LLVM, the MSVC C tools and a Windows 10 or 11 SDK.

```sh
blood pkg fetch
python3 examples/build.py --release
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

No release is required. Use the absolute Git URL of this checkout and the
commit printed by `git rev-parse HEAD`. Replace the two placeholders below,
run `blood pkg lock` and commit the lockfile. A workspace puts the toolchain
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
        source: .Git { url: "file:///absolute/path/to/blood-media-controls", rev: "FULL_COMMIT" }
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

### Migrating an existing player

| Earlier API | Current API |
|---|---|
| `controls.next(0)` | `controls.poll()` |
| `controls.next(ms)` | `controls.wait(ms)` |
| `controls.publish(state, true)` | `controls.publish(state, .Seeked)` |
| `controls.publish(state, false)` | `controls.publish(state)` |
| `.Rewind(true)`, `.FastForward(false)` | `.Rewind(.Begin)`, `.FastForward(.End)` |
| `controls.register(mut p, token)` | `media.linux.register(controls, mut p, token)` |
| `controls.deregister(mut p)` | `media.linux.deregister(controls, mut p)` |
| `controls.needs_dispatch()` | `media.linux.needs_dispatch(controls)` |
| `.Native(code)` | `.Native { operation, code }` |

### State and requests

- Publish the initial snapshot at open. After a request, ask the engine to
  perform it, then publish the actual result. You can ignore requests. Success
  at the protocol boundary means the request was accepted for delivery.
- Times use signed **microseconds**. A zero duration means unknown. Keep a
  stable numeric ID for the current item and change it when replacing that
  item. Set `track = .None`, disable seeking and zero the position to clear it.
- `Seek(delta)` is relative and may span the full signed 64-bit range.
  `Position(target)` is absolute. Check bounds before adding a delta. See
  [the demo](examples/demo.blood) for overflow-safe arithmetic. Pass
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
  `state.validate()?` checks a snapshot before any OS call.
- Use lowercase URI schemes without a colon in `Config.schemes`. An empty list
  disables OpenUri. Treat requests, especially URIs, as untrusted. Validate the
  resource, MIME type and access policy before opening anything. Never execute
  the string as a command.

### Delivery and recovery

`wait(ms)` returns one owned request or `.None`. A positive wait services
native events. On macOS it runs the default CFRunLoop mode. On Windows it
dispatches thread messages and preserves WM_QUIT. Either can run other
application handlers. Inside a UI event loop use `poll()` to drain already
available work without a nested wait. The native adapters queue up to 64
requests. Overflow rejects the newest request and reports `Error.Overflow`
once before delivering the remaining queue. Switching tracks discards stale
position, skip, feedback and scan-start requests. Transport commands and scan
releases survive if still enabled. For example, two quick Next presses advance
twice when the new item also allows Next. Disabling an action drops pending
requests for it, even if you immediately enable it again.

On Linux, keep servicing the connection even when paused. A pass handles
up to 64 inbound steps to avoid starvation. For readiness-based integration,
[register the socket](examples/reactor.blood) on your poller, call `poll()`
until empty and check `media.linux.needs_dispatch(controls)` before sleeping. Deregister before
closing. Input timeouts preserve partial frames. D-Bus replies and publication
have separate one-second write deadlines. Opening uses a five-second deadline.

Validation errors and overflow leave the session usable. Calling `wait`,
`poll` or `publish` on a different thread returns `Error.WrongThread`.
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
| Artwork | URI | Local file URL | WinRT stream reference URI |
| Additional actions | Raise, Quit, OpenUri | Like, dislike, bookmark | Record, channel up/down |
| Multiple players | Unique names | One per process | One per HWND |

The matrix describes the adapters. OS versions, remote devices and clients
decide which controls appear. Windows entries await runtime confirmation.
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
- **Windows** accepts a top-level HWND in `Config.window` owned by the calling
  thread, or creates a hidden window for zero. Close before destroying a
  supplied window. WinRT handles artwork URI access. Some shells cannot load
  local or restricted resources. SMTC has no enable switches for every event,
  so the adapter filters unsupported requests.

## Development

```sh
blood pkg fetch
blood --frozen check
blood lint
blood test
blood map src --sig --docs
blood bench --samples 20 --min-ms 25
python3 tools/bridge.py --check
python3 examples/build.py
bash tests/ci.sh
```

The example builder creates a temporary workspace because Blood requires the
exact compiler pin at the workspace root and forbids fetched libraries from
installing host services. It copies the committed lockfile and uses frozen
builds. [The external consumer test](tests/consumer.sh) separately installs
a local Git snapshot and checks the compiler rejects leaked sessions and
use after close. Regenerate `native/types.h` with `python3 tools/bridge.py`
after editing the flat snapshot or key definitions in `src/native/bridge.blood`.

The C adapter uses checked-in COM identifiers. To regenerate them on a
Windows development machine with C++/WinRT installed, build
`tools/windows_ids.cpp` with C++17 and redirect its output to a temporary file.
Review the identifiers against `native/ids.h` before replacing it. This helper
is separate from the C runtime.

Linux groups property changes into one signal per interface. Position reads
bypass the notification path. The default build uses the published bus API.
To exercise `refresh`, `inspect_set` and `update_many` with the unpublished
blood-bus changes, run the following from the media repository on Linux.

```sh
python3 examples/build.py --bus ../blood-bus
dbus-run-session -- /usr/bin/python3 tests/mpris.py
```

This uses the local bus sources and [the new property adapter](tests/properties-next.blood.in)
inside the temporary workspace. It leaves the distribution manifest and
lockfile unchanged. Run the default example build again to switch back.

On Ubuntu install Clang, LLD, the corresponding libclang-rt development
package, dbus-daemon, libglib2.0-bin, playerctl, python3-dbus and python3-gi.
Use the distribution Python for the bus tests. Tests run only on private
buses. Negative cases intentionally launch processes that report failures.
On macOS native tests briefly publish test metadata. No audio devices or
physical keys are needed. [CI](.github/workflows/ci.yml) contains the Windows
PowerShell build and smoke commands. [Safety checks](tests/safety.sh) run
release, ASan, UBSan, TSan, both guard layouts, VM fuzzing and native seeds.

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
