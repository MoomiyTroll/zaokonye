#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -d build/Zaokonye.app ]]; then bash scripts/build.sh; fi
open build/Zaokonye.app --args --show-settings
