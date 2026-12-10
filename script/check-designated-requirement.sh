#!/usr/bin/env bash
# HydroSpace: the designated requirement (DR) of the release app must never change by accident. macOS keeps the
# Accessibility permission across updates only while the DR stays the same. See dev-docs/hydrospace-nix-release.md
cd "$(dirname "$0")/.."
source ./script/setup.sh
source ./script/app-names.sh

app=".release/$APP_NAME.app"
expected="$(cat ./script/designated-requirement.txt)"
actual="$(codesign -d -r- "$app" 2>&1 | grep '^designated')"
if test "$expected" != "$actual"; then
    echo "ERROR: $app has an unexpected designated requirement" > /dev/stderr
    echo "Expected: $expected" > /dev/stderr
    echo "Actual:   $actual" > /dev/stderr
    exit 1
fi
codesign --verify --strict --deep "$app"
echo "$app: $actual"
