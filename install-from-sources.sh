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

# HydroSpace: don't touch an upstream AeroSpace installation (aerospace cask). They can be installed side by side
brew list hydrospace > /dev/null 2>&1 && brew uninstall hydrospace
which brew-install-path > /dev/null 2>&1 || brew install nikitabobko/tap/brew-install-path

# Override HOMEBREW_CACHE. Otherwise, homebrew refuses to "redownload" the snapshot file
# Maybe there is a better way, I don't know
rm -rf /tmp/hydrospace-from-sources-brew-cache
HOMEBREW_CACHE=/tmp/hydrospace-from-sources-brew-cache brew install-path ./.release/hydrospace-dev.rb
