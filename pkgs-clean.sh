#!/usr/bin/env bash

cargo cache --autoclean
go clean -cache -testcache -modcache
pipx cache purge
uv cache clean
bun pm cache rm
npm cache clean --force
pnpm store prune
yarn cache clean

if [ "$IS_WINDOWS" = 1 ]; then
  powershell -NoProfile -Command 'scoop cache rm *'
fi
