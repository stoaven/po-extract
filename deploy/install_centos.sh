#!/usr/bin/env bash
set -euo pipefail

# CentOS 一键部署 & 配置 systemd 开机自启脚本
# 用法:
#   sudo bash deploy/install_centos.sh
# 可选环境变量覆盖:
#   PORT=33446 WORKERS=2 SERVICE_NAME=po-extract \
#   PYTHON_BIN=/opt/miniconda3/envs/bo/bin/python SKIP_PIP=0 \
#   sudo -E bash deploy/install_centos.sh

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "[ERROR] 请使用 root 或 sudo 运行此脚本: sudo bash deploy/install_centos.sh" >&2
  exit 1
fi

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ ! -f "$APP_DIR/webapp.py" ]; then
  echo "[ERROR] 未在 $APP_DIR 找到 webapp.py" >&2
  exit 1
fi

SERVICE_NAME="${SERVICE_NAME:-po-extract}"
PORT="${PORT:-33446}"
WORKERS="${WORKERS:-2}"
SKIP_PIP="${SKIP_PIP:-0}"
PYTHON_BIN="${PYTHON_BIN:-}"

# 自动确定运行用户 (避免 macOS tar/scp 保留未知 UID 导致 systemd 启动失败)
DEFAULT_USER="$(stat -c '%U' "$APP_DIR" 2>/dev/null || echo root)"
DEFAULT_GROUP="$(stat -c '%G' "$APP_DIR" 2>/dev/null || echo root)"
SERVICE_USER="${SERVICE_USER:-$DEFAULT_USER}"
SERVICE_GROUP="${SERVICE_GROUP:-$DEFAULT_GROUP}"
if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
  SERVICE_USER="root"
fi
if ! getent group "$SERVICE_GROUP" >/dev/null 2>&1; then
  SERVICE_GROUP="root"
fi

check_python_version() {
  "$1" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' 2>/dev/null
}

# 1. 查找或创建 Python 3.9+ 运行环境
if [ -n "$PYTHON_BIN" ]; then
  if [ ! -x "$PYTHON_BIN" ]; then
    echo "[ERROR] 指定的 PYTHON_BIN 不可执行: $PYTHON_BIN" >&2
    exit 1
  fi
elif [ -x "/opt/miniconda3/envs/bo/bin/python" ]; then
  PYTHON_BIN="/opt/miniconda3/envs/bo/bin/python"
elif [ -x "$APP_DIR/.venv/bin/python" ]; then
  PYTHON_BIN="$APP_DIR/.venv/bin/python"
else
  SYS_PY=""
  for cand in python3.12 python3.11 python3.10 python3.9 python3; do
    if command -v "$cand" >/dev/null 2>&1 && check_python_version "$(command -v "$cand")"; then
      SYS_PY="$(command -v "$cand")"
      break
    fi
  done
  if [ -z "$SYS_PY" ]; then
    echo "[ERROR] 未找到 Python 3.9+，也未找到 /opt/miniconda3/envs/bo/bin/python。" >&2
    echo "请先安装 Miniconda 并创建 Python 3.12 环境，或通过 PYTHON_BIN=/path/to/python 指定解释器。" >&2
    exit 1
  fi
  echo "[INFO] 使用 $SYS_PY 创建虚拟环境: $APP_DIR/.venv"
  "$SYS_PY" -m venv "$APP_DIR/.venv"
  PYTHON_BIN="$APP_DIR/.venv/bin/python"
fi

if ! check_python_version "$PYTHON_BIN"; then
  echo "[ERROR] Python 版本过低 (需要 >= 3.9): $("$PYTHON_BIN" -V 2>&1)" >&2
  exit 1
fi
echo "[INFO] Python 环境: $PYTHON_BIN ($("$PYTHON_BIN" -V 2>&1))"

# 若运行用户不是 root 但 Python 或代码目录位于 /root 下，非 root 无权限访问 /root
if [ "$SERVICE_USER" != "root" ]; then
  case "$APP_DIR:$PYTHON_BIN" in
    /root/*|*:/root/*)
      echo "[WARN] 检测到路径位于 /root 下，切换服务运行用户为 root"
      SERVICE_USER="root"
      SERVICE_GROUP="root"
      ;;
  esac
fi

# 2. 安装/校验依赖 (含 gunicorn)
if [ "$SKIP_PIP" != "1" ]; then
  echo "[INFO] 安装依赖 ($APP_DIR/requirements.txt)..."
  "$PYTHON_BIN" -m pip install --disable-pip-version-check -r "$APP_DIR/requirements.txt"
fi

if ! "$PYTHON_BIN" -c 'import flask, openpyxl, pdfplumber, pypdf, uvicorn, a2wsgi' 2>/dev/null; then
  echo "[ERROR] 缺少必要依赖 (flask/openpyxl/pdfplumber/pypdf/uvicorn/a2wsgi)，请检查 pip 安装结果。" >&2
  exit 1
fi

# 3. 准备运行时目录
mkdir -p "$APP_DIR/webapp/uploads" "$APP_DIR/webapp/outputs"
chown -R "$SERVICE_USER:$SERVICE_GROUP" "$APP_DIR/webapp/uploads" "$APP_DIR/webapp/outputs"

# 4. SELinux 上下文处理 (防止 CentOS Enforcing 模式下 systemd 报 203/EXEC)
if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce 2>/dev/null || true)" = "Enforcing" ]; then
  PYTHON_REAL="$(readlink -f "$PYTHON_BIN" 2>/dev/null || echo "$PYTHON_BIN")"
  if command -v chcon >/dev/null 2>&1; then
    chcon -t bin_t "$PYTHON_BIN" "$PYTHON_REAL" 2>/dev/null || true
  fi
fi

# 5. 生成 systemd unit 文件
UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
cat > "$UNIT_FILE" <<EOF
[Unit]
Description=PO Extract Web Service (PDF to Excel)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_GROUP}
WorkingDirectory=${APP_DIR}
Environment="PYTHONUNBUFFERED=1"
ExecStart=${PYTHON_BIN} -m uvicorn webapp:app --interface wsgi --host 0.0.0.0 --port ${PORT} --workers ${WORKERS}
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
chmod 644 "$UNIT_FILE"
echo "[OK] 已写入 systemd 服务配置: $UNIT_FILE"

# 6. 放行 CentOS 防火墙端口
if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
  firewall-cmd --add-port="${PORT}/tcp" --permanent >/dev/null
  firewall-cmd --reload >/dev/null
  echo "[OK] firewalld 已放行端口 ${PORT}/tcp"
else
  echo "[INFO] firewalld 未运行，跳过本地防火墙配置 (如使用云服务器，请在安全组放行 TCP ${PORT})"
fi

# 7. 启动并设置开机自启
systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
systemctl restart "$SERVICE_NAME"

# 8. 健康检查
HEALTH_OK=0
for _ in $(seq 1 20); do
  if "$PYTHON_BIN" -c "import urllib.request; opener = urllib.request.build_opener(urllib.request.ProxyHandler({})); r = opener.open('http://127.0.0.1:${PORT}/', timeout=2); exit(0 if r.status == 200 else 1)" 2>/dev/null; then
    HEALTH_OK=1
    break
  fi
  sleep 0.5
done

if [ "$HEALTH_OK" -eq 1 ] && systemctl is-active --quiet "$SERVICE_NAME"; then
  echo ""
  echo "=========================================="
  echo "部署成功，已开启开机自动启动！"
  echo "服务名:   ${SERVICE_NAME}"
  echo "开机自启: $(systemctl is-enabled "$SERVICE_NAME")"
  echo "监听地址: http://<服务器IP>:${PORT}"
  echo "------------------------------------------"
  echo "常用管理命令:"
  echo "  查看状态: systemctl status ${SERVICE_NAME}"
  echo "  查看日志: journalctl -u ${SERVICE_NAME} -f"
  echo "  重启服务: systemctl restart ${SERVICE_NAME}"
  echo "  停止服务: systemctl stop ${SERVICE_NAME}"
  echo "=========================================="
else
  echo "[ERROR] 服务启动或健康检查失败，最近日志如下:" >&2
  journalctl -u "$SERVICE_NAME" -n 30 --no-pager >&2 || true
  exit 1
fi
