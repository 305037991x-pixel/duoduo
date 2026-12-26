#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=/opt/duoduo-gateway
etc=/etc/duoduo-gateway
rules="$etc/rules"
unit=duoduo-gateway.service
/usr/bin/python3 -B -c 'import sys
if sys.version_info < (3, 11):
    sys.exit("Python 3.11+ required")'
test -s "$etc/gateway.env" || { echo "请先配置 $etc/gateway.env" >&2; exit 1; }
install -d -m 0755 "$app" "$etc" "$rules"
chmod 0600 "$etc/gateway.env"
case "${1:-install}" in
    install)
        install -m 0644 gateway.py gemini_client.py telemetry_db.py prompt_rules.py "$app/"
        install -m 0644 "deploy/$unit" /etc/systemd/system/
        install -m 0644 deploy/Caddyfile.duoduo "$etc/"
        systemctl daemon-reload
        systemctl enable "$unit"
        ;;
    --activate)
        /usr/bin/python3 -B - "$rules" "$2" <<'PY'
import sys
from pathlib import Path
from prompt_rules import load_rules
directory = Path(sys.argv[1])
_, rules = load_rules(directory)
if sys.argv[2] not in rules:
    sys.exit("请先安装目标版本")
tmp = directory / "active.new"
tmp.write_text(sys.argv[2] + "\n", encoding="utf-8")
tmp.chmod(0o644)
tmp.replace(directory / "active")
PY
        ;;
    *) echo "用法: bash deploy.sh [--activate VERSION]" >&2; exit 2 ;;
esac
systemctl restart "$unit"
systemctl is-active "$unit"
