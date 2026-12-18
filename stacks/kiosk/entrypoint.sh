#!/bin/sh
set -eu

# FolderFrame v0.12.0 has a fixed interval list. Extend it in the installed
# assets until upstream supports 30 minutes. Check the original literals so
# an incompatible image update cannot silently fall back to another interval.
python3 - <<'PY'
from pathlib import Path


def extend(path, old, new):
    file = Path(path)
    content = file.read_text()
    if new in content:
        return
    if old not in content:
        raise SystemExit(f"FolderFrame interval compatibility patch needs updating: {path}")
    file.write_text(content.replace(old, new, 1))


extend("/srv/app/settings.js", "300, 900, 3600]", "300, 900, 1800, 3600]")
extend("/srv/app/settings.js", "300, 900, or 3600", "300, 900, 1800, or 3600")
extend("/srv/app/index.html", '<option value="3600">60m</option>', '<option value="1800">30m</option>\n                                <option value="3600">60m</option>')
extend("/usr/share/folderframe/config_editor.py", "300, 900, 3600)", "300, 900, 1800, 3600)")
PY

exec /usr/bin/folderframe-entrypoint caddy run --config /etc/caddy/Caddyfile --adapter caddyfile
