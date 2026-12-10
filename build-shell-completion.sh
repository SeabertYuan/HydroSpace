#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh
source ./script/app-names.sh

./script/install-dep.sh --complgen

rm -rf .shell-completion && mkdir -p \
    .shell-completion/zsh \
    .shell-completion/fish \
    .shell-completion/bash

# HydroSpace: the CLI is called hydrospace in the release
rename-cli-in-text < ./grammar/commands-bnf-grammar.txt > .shell-completion/grammar.txt
./.deps/cargo-root/bin/complgen aot .shell-completion/grammar.txt \
    --zsh-script ".shell-completion/zsh/_$CLI_NAME" \
    --fish-script ".shell-completion/fish/$CLI_NAME.fish" \
    --bash-script ".shell-completion/bash/$CLI_NAME"
rm .shell-completion/grammar.txt

# Check basic syntax
zsh -c "autoload -Uz compinit; compinit; source ./.shell-completion/zsh/_$CLI_NAME"
fish -c "source ./.shell-completion/fish/$CLI_NAME.fish"
bash -c "source ./.shell-completion/bash/$CLI_NAME"
