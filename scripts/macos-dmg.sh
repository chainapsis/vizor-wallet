#!/usr/bin/env bash

# Finder can keep the volume busy briefly after its window closes.
detach_dmg() {
  local device="$1" mount_dir="$2" status retry=0 max_retries=5

  while true; do
    if hdiutil detach "$device"; then
      return 0
    else
      status=$?
    fi

    # Only retry EBUSY. Keep hdiutil's diagnostics and original exit status.
    if (( status != 16 )); then
      return "$status"
    fi
    if (( retry == max_retries )); then
      echo "DMG still busy at $mount_dir. Checking for open files:" >&2
      lsof -nP +f -- "$mount_dir" >&2 || true
      return "$status"
    fi

    retry=$((retry + 1))
    echo "DMG $device is busy. Retrying detach in 2s ($retry/$max_retries)." >&2
    sleep 2
  done
}
