#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh

rebuild=1
while test $# -gt 0; do
    case $1 in
        --dont-rebuild) rebuild=0; shift ;;
        *) echo "Unknown option $1"; exit 1 ;;
    esac
done

if test $rebuild == 1; then
    ./build-release.sh
fi

PATH="$PATH:$(brew --prefix)/bin"
export PATH

# Install only this fork's generated cask; never uninstall upstream packages.
brew list --cask hydrospace > /dev/null 2>&1 && brew uninstall --cask hydrospace

# Override HOMEBREW_CACHE. Otherwise, homebrew refuses to "redownload" the snapshot file
# Maybe there is a better way, I don't know
rm -rf /tmp/hydrospace-from-sources-brew-cache
# Use a local tap rather than a third-party install-path helper.
tap=seabertyuan/hydrospace-local
brew tap-new "$tap" 2>/dev/null || brew tap "$tap"
tap_path="$(brew --repository "$tap")"
mkdir -p "$tap_path/Casks"
cp ./.release/hydrospace-dev.rb "$tap_path/Casks/hydrospace-dev.rb"
if brew list --cask hydrospace-dev > /dev/null 2>&1; then
    HOMEBREW_CACHE=/tmp/hydrospace-from-sources-brew-cache brew reinstall --cask "$tap/hydrospace-dev"
else
    HOMEBREW_CACHE=/tmp/hydrospace-from-sources-brew-cache brew install --cask "$tap/hydrospace-dev"
fi
