# Development

With [just](https://just.systems/) installed, run `just` to list recipes.
Use `just check`, `just test`, `just examples` and `just ci` on macOS and Linux.
On Linux, `just mpris --bus ../blood-bus` tests a local checkout on private buses.
The underlying commands work without just.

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
bypass the notification path. To test a local blood-bus checkout on Linux, run

```sh
python3 examples/build.py --bus ../blood-bus
dbus-run-session -- /usr/bin/python3 tests/mpris.py
```

This leaves the distribution manifest and lockfile unchanged. Run the default example build again to switch back.

On Ubuntu install Clang, LLD, the corresponding libclang-rt development
package, dbus-daemon, libglib2.0-bin, playerctl, python3-dbus and python3-gi.
Use the distribution Python for the bus tests. Tests run only on private
buses. Negative cases intentionally launch processes that report failures.
On macOS native tests briefly publish test metadata. No audio devices or
physical keys are needed. [CI](.github/workflows/ci.yml) contains the Windows
PowerShell build and smoke commands. [Safety checks](tests/safety.sh) run
release, ASan, UBSan, TSan, both guard layouts, VM fuzzing and native seeds.

## Releases

Run `just setup` to fetch dependencies and check the toolchain. Use
`just bump X.Y.Z` to update the manifest and README together. Review and
commit the changes, then run `just release-check` on macOS and Linux.

From a clean main branch, `just release` pushes main and the version tag
atomically. GitHub Actions creates a draft after all platform jobs pass.
Review the release notes and publish the draft on GitHub.
