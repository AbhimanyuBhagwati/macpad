#!/bin/bash
# Build and start macpad. Pass extra flags straight through, e.g. ./run.sh --port 9000
set -e
cd "$(dirname "$0")"
swift build -c release
exec .build/release/macpad "$@"
