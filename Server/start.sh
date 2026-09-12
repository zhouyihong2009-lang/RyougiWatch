#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$script_dir"

if [ ! -f .env ]; then
    echo "Missing Server/.env; copy config.example.env and configure it first." >&2
    exit 1
fi

exec python3 server.py
