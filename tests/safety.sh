#!/usr/bin/env bash
set -euo pipefail
export BLOOD_NO_VERDICT_CACHE=1
for mode in --release --asan --ubsan --tsan --guard --guard=underflow; do
    echo "$mode"
    blood test "$mode" --timeout 60
done
blood test --fuzz 500
blood test --engine native --seeds 500
