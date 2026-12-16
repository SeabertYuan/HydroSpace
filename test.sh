#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh

export SWIFTPM_WARNINGS_AS_ERRORS=1
./build-debug.sh
./swift-test.sh

./.debug/hydrospace -h > /dev/null
./.debug/hydrospace --help > /dev/null
./.debug/hydrospace -v | grep -q "0.0.0-SNAPSHOT SNAPSHOT"
./.debug/hydrospace --version | grep -q "0.0.0-SNAPSHOT SNAPSHOT"

./lint.sh
./generate.sh
./script/check-uncommitted-files.sh

echo
echo "✅ All tests have passed successfully"
