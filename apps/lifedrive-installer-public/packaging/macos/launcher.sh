#!/bin/bash
set -u

resources_dir=$(cd "$(dirname "$0")/../Resources" && pwd)
exec /usr/bin/open -a Terminal "$resources_dir/run-setup.command"
