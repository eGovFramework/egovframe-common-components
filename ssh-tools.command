#!/bin/bash
set -eu
cd "$(dirname "$0")"
exec ./maru ssh terminal
