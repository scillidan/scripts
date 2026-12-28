#!/usr/bin/env bash
set -e

dir="$USERHOME/Share/dotfiles/.config/llama-swap"
listen=127.0.0.1:8080
preset=""

while (( $# )); do
  case "$1" in
    --config) preset="$2"; shift 2 ;;
    --listen) listen="$2"; shift 2 ;;
    *)        preset="$1"; shift ;;
  esac
done

if [[ -z "$preset" ]]; then
  PS3='Preset (number or name, ^D to quit): '
  select p in gpu-4070ti-12g gpu-1060-5g cpu; do
    preset="${p:-$REPLY}"
    [[ -n "$preset" ]] && break
  done
fi

[[ -n "$preset" ]] || exit 1
exec llama-swap -config "$dir/config-${preset}.yaml" -listen "$listen"
