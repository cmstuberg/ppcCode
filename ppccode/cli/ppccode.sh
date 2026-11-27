#!/bin/sh
# ppccode: ppcCode's command-line tool. It's ppcCode itself, run with --cli (so it
# shares the app's settings, chats, folders and keychain access). `ppccode --help`.
d=$(cd "$(dirname "$0")/../../MacOS" && pwd) || exit 1
exec "$d/ppcCode" --cli "$@"
