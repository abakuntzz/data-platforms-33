#!/usr/bin/env bash

if [[ $(id -un) != hadoop ]]; then
    echo 'Запускайте под hadoop: sudo -i -u hadoop' >&2
    return 1
fi

export HW7_PYTHON=${HW7_PYTHON:-/home/hadoop/hw4-spark/python/bin/python3.11}
export HW7_HOME=${HW7_HOME:-/home/hadoop/hw7-superset}
export HW7_PORT=${HW7_PORT:-8089}
export HW7_VENV="$HW7_HOME/venv"
export SUPERSET_HOME="$HW7_HOME"
export SUPERSET_CONFIG_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/superset_config.py"
export SUPERSET_URL="http://127.0.0.1:$HW7_PORT"
export FLASK_APP=superset
export HIVE_HOST=${HIVE_HOST:-10.33.0.11}
export HIVE_PORT=${HIVE_PORT:-10000}
