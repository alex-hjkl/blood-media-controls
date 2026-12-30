set positional-arguments

default:
    @just --list

# Verify the locked package and native declarations.
check:
    blood --frozen check
    blood --frozen lint
    python3 tools/bridge.py --check

# Run Blood tests with optional filters.
test *args:
    blood --frozen test "$@"

# Build the standalone players. Pass --release or --bus PATH as needed.
examples *args:
    python3 examples/build.py "$@"

# Run the silent player with system controls.
demo:
    python3 examples/build.py --only demo
    ./build/demo

# Test MPRIS on a private session bus, optionally with --bus PATH.
[linux]
mpris *args:
    python3 examples/build.py "$@"
    dbus-run-session -- /usr/bin/python3 tests/mpris.py
    /usr/bin/python3 tests/disconnect.py

# Run all Unix checks, including native interop, sanitizers and fuzzing.
ci:
    bash tests/ci.sh
