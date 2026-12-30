#!/bin/bash
set -eu
cd "$(dirname "$0")"
if /bin/bash Scripts/macos.sh; then
  /usr/bin/open -R "$PWD/build/ZAB Restore.app"
else
  echo "Сборка прервана. Проверь сообщение выше."
  exit 1
fi
