#!/usr/bin/env bash
# Uygulamanın demo varlıklarını fixture'dan üretir: fixture -> gerçek ingest yolu -> snapshot/events uçları.
# Böylece demo ekranı sunucunun reducer'ı ile aynı durumu gösterir (istemcide ikinci reducer yok).
# Önkoşul: yerel PostgreSQL (relay db) ve 5080'de koşan API (Development).
set -euo pipefail
cd "$(dirname "$0")/../server"
export ASPNETCORE_ENVIRONMENT=Development
P=$(dotnet run --project Relay.Api --no-build -- seed-demo | sed -n 's/.*project_id=\([^ ]*\).*/\1/p')
T=$(dotnet run --project Relay.Api --no-build -- dev-token)
sleep 1.5
out=../app/assets/demo
mkdir -p "$out"
curl -sf -H "Authorization: Bearer $T" "http://localhost:5080/v1/projects/$P/snapshot" | python3 -m json.tool --no-ensure-ascii > "$out/snapshot.json"
curl -sf -H "Authorization: Bearer $T" "http://localhost:5080/v1/projects/$P/events?limit=500" | python3 -m json.tool --no-ensure-ascii > "$out/events.json"
echo "demo varlıkları yazıldı ($P)"
