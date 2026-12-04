#!/usr/bin/env bash
# Açık bir Claude thread'ini Relay ofisine bağlar (yasin 2026-12-04: "varolan tüm thread'lerde görünmeli").
# Yeni thread'ler bunu ortam kurulumundan (sandikapp tool/bulut_kurulum.sh 5d) alır; açık thread tek satırla:
#   curl -fsSL https://raw.githubusercontent.com/yasincirali/relay/main/bridge/kur.sh | bash
# Yalnız ~/.claude/relay.py ve ~/.claude/settings.json'daki hook'lara dokunur; tekrar koşmak zararsızdır. Sır yazmaz.
set -euo pipefail
mkdir -p "$HOME/.claude"
curl -fsSL https://raw.githubusercontent.com/yasincirali/relay/main/bridge/relay.py -o "$HOME/.claude/relay.py.yeni"
python3 -m py_compile "$HOME/.claude/relay.py.yeni"
mv "$HOME/.claude/relay.py.yeni" "$HOME/.claude/relay.py"
python3 - <<'PY'
import json, os
p = os.path.expanduser("~/.claude/settings.json")
try:
    s = json.load(open(p))
except Exception:
    s = {}
komut = 'python3 "$HOME/.claude/relay.py" hook'
hooks = s.setdefault("hooks", {})
for olay, eslesme in (("SessionStart", None), ("SessionEnd", None), ("SubagentStart", None),
                      ("SubagentStop", None), ("PostToolUse", "Bash|Edit|Write|MultiEdit|NotebookEdit")):
    liste = hooks.setdefault(olay, [])
    if not any("relay.py" in h.get("command", "") for g in liste for h in g.get("hooks", [])):
        grup = {"hooks": [{"type": "command", "command": komut, "timeout": 5}]}
        if eslesme: grup["matcher"] = eslesme
        liste.append(grup)
json.dump(s, open(p, "w"), indent=2)
PY
# Önceki "duyurdum" kayıtları silinir ki thread bir sonraki adımında ofise yeniden otursun.
rm -rf "$HOME/.claude/relay-durum"
echo "Relay köprüsü kuruldu. RELAY_URL: ${RELAY_URL:-tanımsız (ortam değişkeni gerekli)}"
