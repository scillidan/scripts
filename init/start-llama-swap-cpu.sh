#!/usr/bin/env bash

set -e

exec llama-swap -config "$USERHOME/Share/dotfiles/.config/llama-swap/config-cpu.yaml" -listen 127.0.0.1:8010