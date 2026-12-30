#!/usr/bin/env bash
set -euo pipefail
export BLOOD_NO_VERDICT_CACHE=1
python3 tools/bridge.py --check
blood pkg fetch
blood --frozen check
blood --frozen lint
blood --frozen test
python3 examples/build.py --release
cc=${BLOOD_CC:-clang}
"$cc" -Wall -Wextra -Werror -fsanitize=address,undefined tests/inbox.c -o build/inbox
build/inbox
case $(uname) in
    Linux)
        dbus-run-session -- /usr/bin/python3 tests/mpris.py
        /usr/bin/python3 tests/disconnect.py
        ;;
    Darwin)
        for sanitizer in address,undefined thread; do
            "$cc" -Wall -Wextra -Werror -fobjc-arc -fsanitize="$sanitizer" tests/apple.m \
                -framework AppKit -framework MediaPlayer -framework CoreFoundation -framework Foundation -o build/apple
            build/apple
        done
        MEDIA_SMOKE=1 build/demo
        ;;
esac
bash tests/consumer.sh
bash tests/safety.sh
