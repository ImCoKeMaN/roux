#!/bin/sh
exec python3 "$(dirname "$0")/tree-digest.py" "$1"
