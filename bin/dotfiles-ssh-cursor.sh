#!/usr/bin/env bash
# SSH wrapper for Cursor Remote-SSH (`remote.SSH.path`).
#
# Do not share ControlMaster with rsync/theme-sync/Fain. Cursor recycles its
# tunnel (~5 min here); if it owns the mux, that tear-down drops the others.
exec /usr/bin/ssh -o ControlMaster=no -o ControlPath=none "$@"
