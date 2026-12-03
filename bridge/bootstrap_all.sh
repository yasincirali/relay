#!/usr/bin/env bash
# Aktif tüm projeleri tek alanda açar (yasin 2026-12-03: "aktif tüm projelerimizi onda açalım").
# Sunucuda bir kez: OWNER=<kullanıcı uuid> INSTALLATION=<GitHub App kurulum id> bash bridge/bootstrap_all.sh
# Repo id'leri gizli değil; ad değişse de proje aynı kalsın diye id ile eşlenir.
# Her projenin RELAY_BRIDGE_TOKEN / RELAY_CI_TOKEN değeri bir kez ekrana yazılır: o repoya ait secret'a gir, bu çıktıyı saklama.
set -euo pipefail
: "${OWNER:?OWNER=<kullanıcı uuid>}" "${INSTALLATION:?INSTALLATION=<GitHub App kurulum id>}"
RELAY="${RELAY:-dotnet Relay.Api.dll}"

PROJECTS=(
  "Birdie-Smash|1426106845"
  "Sandık|1207393270"
  "Harçlıklarım|1419906139"
  "Rafım|1421208525"
  "Kepler Drift|1442188340"
  "Murphysoft|1449277290"
  "Relay|1480945598"
)

ws=""
for row in "${PROJECTS[@]}"; do
  name="${row%%|*}"; repo="${row##*|}"
  echo "== $name"
  out=$($RELAY bootstrap --owner "$OWNER" --project "$name" --github-installation "$INSTALLATION" --repo-id "$repo" ${ws:+--workspace "$ws"})
  echo "$out" | grep -v '^workspace_id='
  [ -n "$ws" ] || ws=$(echo "$out" | sed -n 's/^workspace_id=//p')
done
