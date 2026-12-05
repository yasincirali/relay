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
python3 "$HOME/.claude/relay.py" kur  # hook listesi relay.py içinde, tek yerde
# Önceki "duyurdum" kayıtları silinir ki thread bir sonraki adımında ofise yeniden otursun.
rm -rf "$HOME/.claude/relay-durum"
echo "Relay köprüsü kuruldu. RELAY_URL: ${RELAY_URL:-tanımsız (ortam değişkeni gerekli)}"
