#!/usr/bin/env bash
# HydroSpace: names of the release artifacts. See dev-docs/hydrospace-nix-release.md
# Keep in sync with Sources/Common/appMetadata.swift and xcode/project.yml (PRODUCT_NAME, PRODUCT_BUNDLE_IDENTIFIER)

# shellcheck disable=SC2034 # The variables are used by the scripts that source this file
APP_NAME=HydroSpace # HydroSpace.app, HydroSpace.app/Contents/MacOS/HydroSpace, HydroSpace-v$version.zip
# shellcheck disable=SC2034
CLI_NAME=hydrospace # The SwiftPM product is still called `aerospace`. It's renamed when it's packed

# Replaces `aerospace` command invocations with `hydrospace` in shell completion grammar and man pages.
# Doesn't touch config paths (.aerospace.toml, aerospace/aerospace.toml) or bundle ids (bobko.aerospace)
rename-cli-in-text() {
    # The expression is applied twice, because adjacent matches share a char ("aerospace aerospace")
    # \f[BIRP] is a font switch in man pages: \fBaerospace\fP
    local expr="s/(^|[^./[:alnum:]_-]|\\\\f[BIRP])aerospace([^./[:alnum:]_]|$)/\\1$CLI_NAME\\2/g"
    sed -E "$expr; $expr"
}
