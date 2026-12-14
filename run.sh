#!/bin/bash
# 用 Uvicorn 启动服务 (开发/手动运行)
# 生产环境请用 deploy/install_centos.sh 注册 systemd 服务, 可开机自启
# 可用环境变量覆盖: PYTHON_BIN=... PORT=33446 WORKERS=2 ./run.sh

cd "$(dirname "$0")" || exit 1

PYTHON_BIN="${PYTHON_BIN:-}"
if [ -z "$PYTHON_BIN" ]; then
    for cand in /opt/miniconda3/envs/bo/bin/python "$HOME/miniconda3/envs/bo/bin/python" .venv/bin/python; do
        if [ -x "$cand" ]; then
            PYTHON_BIN="$cand"
            break
        fi
    done
fi
if [ -z "$PYTHON_BIN" ] || [ ! -x "$PYTHON_BIN" ]; then
    echo "找不到 Python 环境, 请设置 PYTHON_BIN=/path/to/python" >&2
    exit 1
fi

PORT="${PORT:-33446}"
WORKERS="${WORKERS:-2}"

echo "打开浏览器访问: http://0.0.0.0:${PORT}"
exec "$PYTHON_BIN" -m uvicorn webapp:app --interface wsgi --host 0.0.0.0 --port "$PORT" --workers "$WORKERS"
