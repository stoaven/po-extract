# PO Extract 部署说明（CentOS + Uvicorn + 开机自启）

Written for: 项目维护者本人，在装有 `/opt/miniconda3/envs/bo` 环境的 CentOS 服务器上部署。

## 服务怎么启动

Flask 应用由 Uvicorn 以 WSGI 模式启动，在项目根目录执行：

```bash
/opt/miniconda3/envs/bo/bin/python -m uvicorn webapp:app --interface wsgi --host 0.0.0.0 --port 33446 --workers 2
```

`--interface wsgi` 不能省：Flask 是 WSGI 应用，Uvicorn 靠它用 a2wsgi 做适配。
手动运行也可以直接执行 `./run.sh`（可用 `PORT=`、`WORKERS=`、`PYTHON_BIN=` 覆盖默认值）。

## 部署步骤

### 1. 提交并推送代码

部署文件（`deploy/`、新的 `requirements.txt`）需要先提交，服务器才能拉到：

```bash
cd ~/Desktop/bo
git add requirements.txt run.sh deploy
git commit -m "使用 Uvicorn 启动，增加 CentOS systemd 部署脚本"
git push
```

### 2. 把代码放到服务器

在服务器上执行：

```bash
cd /opt
git clone git@github.com:stoaven/po-extract.git
```

如果代码已经在服务器上（比如之前用 `run.sh` 跑过的那份），直接进入那个目录 `git pull` 即可，
部署脚本不要求目录名，原来的上传记录和生成结果都会保留。

### 3. 停掉正在运行的旧进程

如果之前手动执行过 `./run.sh`，它占着 33446 端口，必须先停掉，否则新服务起不来：

```bash
pkill -f "webapp.py" || true
```

### 4. 执行部署脚本

```bash
cd /opt/po-extract
sudo bash deploy/install_centos.sh
```

脚本会依次做这些事：

1. 使用 `/opt/miniconda3/envs/bo/bin/python` 作为运行环境（要求 Python >= 3.9）。
2. 把 `requirements.txt` 里缺的依赖装进这个环境（主要是 `uvicorn` 和 `a2wsgi`）。
3. 生成 `/etc/systemd/system/po-extract.service`，服务名是 `po-extract`。
4. 在 firewalld 里放行 33446/tcp（firewalld 没运行则跳过）。
5. 启动服务并设置开机自启，最后访问一次 `http://127.0.0.1:33446/` 做健康检查。

最后一屏出现 `部署成功，已开启开机自动启动！` 就完成了，浏览器打开 `http://服务器IP:33446` 可以访问。

### 5. 云服务器还要放行安全组

脚本只能改服务器本机的防火墙。阿里云、腾讯云等还需要在控制台的安全组里放行 TCP 33446。

## 日常管理

```bash
systemctl status po-extract        # 查看状态
systemctl restart po-extract       # 重启
systemctl stop po-extract          # 停止
systemctl disable po-extract       # 取消开机自启
journalctl -u po-extract -f        # 实时看日志
systemctl is-enabled po-extract    # 确认开机自启，输出 enabled
```

## 更新代码

```bash
cd /opt/po-extract
git pull
sudo bash deploy/install_centos.sh
```

脚本可以重复执行，会重新装依赖并重启服务，上传和生成的文件不受影响。

## 换一种传代码的方式（不走 git）

在没有配置 git 密钥的服务器上，可以在本机把代码直接推过去（只传程序文件，不传示例 PDF 和历史记录）：

```bash
cd ~/Desktop/bo
tar czf - --exclude=.git --exclude=.DS_Store --exclude=.claude --exclude=__pycache__ \
  --exclude='*.pdf' --exclude='*.json' --exclude='*.xlsx' \
  --exclude=webapp/uploads --exclude=webapp/outputs . \
  | ssh root@服务器IP 'mkdir -p /opt/po-extract && tar xzf - -C /opt/po-extract'
```

然后继续执行上面的第 3、4 步。

## 可选参数

在脚本前加环境变量即可覆盖默认值：

```bash
PORT=33447 WORKERS=4 SERVICE_NAME=po-extract2 sudo -E bash deploy/install_centos.sh
```

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `33446` | 监听端口 |
| `WORKERS` | `2` | Uvicorn 进程数 |
| `SERVICE_NAME` | `po-extract` | systemd 服务名 |
| `PYTHON_BIN` | 自动探测 | 指定 Python 解释器 |
| `SKIP_PIP` | `0` | 设为 `1` 跳过依赖安装 |

## 注意事项

- **服务没有登录认证**：能访问到 33446 端口的人都可以上传、下载和删除结果文件。建议在安全组里只放行办公 IP。
- **服务默认以代码目录的属主身份运行**，属主是 root 时就以 root 运行。
- **验证范围**：Uvicorn 启动和依赖安装已在本机（macOS，Python 3.9 和 3.12）实测通过；
  `install_centos.sh` 只做过语法检查，还没有在真实 CentOS 上跑过。第一次执行如果失败，把最后的日志输出发出来即可定位。
- **Python 版本**：`/opt/miniconda3/envs/bo` 里必须是 3.9 以上，脚本会检查并提示实际版本。
