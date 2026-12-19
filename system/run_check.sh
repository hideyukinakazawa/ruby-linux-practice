#!/bin/bash

script_dir="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1

cd -- "$script_dir" || exit 1

exec ruby "$script_dir/system_check.rb" "$@"