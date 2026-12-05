#!/usr/bin/env python3
"""Relay köprüsü: Claude Code hook'ları ve açık iş sinyalleri (şartname §06).

Karar kaydı (2026-12-02):
- Yalnız izinli alanlar gider: tür, zaman, oturum kimliği, aktör, iş kimliği, kanıt referansı.
  Transkript, prompt, araç girdisi/çıktısı ASLA okunmaz ve gönderilmez (hook stdin'indeki
  transcript_path dahil).
- Canlı iş (yasin 2026-12-04, seçenek B): her araçtan sonra yalnız araç adı, repo içi dosya yolu, Bash komutunun
  ilk sözcüğü ve son commit başlığı gider; thread kendi notunu `relay.py not "..."` ile bilerek yazar. Komut metni,
  dosya içeriği ve konuşma gitmez. Yanıtta sahibin notu varsa thread'e hook bağlamı olarak verilir.
- Durma (Stop/SubagentStop) devir değildir. Devir yalnız `relay.py handoff` ile, açıkça.
- Hook hiçbir zaman oturumu bozmaz: hata sessizce yutulur, çıkış kodu 0, zaman aşımı 3 sn.
- source_event_id deterministik: aynı hook iki kez koşarsa sunucu tek olay yazar.

Ortam: RELAY_URL (https), RELAY_BRIDGE_TOKEN (tek proje ya da çalışma alanı token'ı; yoksa onayla eşleştirme), RELAY_ACTOR (ör. developer_efe).
Çalışma alanı token'ında proje, oturumun reposundan bulunur (X-Relay-Repo; RELAY_REPO ya da git remote adı, 2026-12-04).
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.request
from datetime import datetime, timezone

HOOK_TYPES = {
    "SessionStart": "session.started",
    "SessionEnd": "session.ended",
    "SubagentStart": "agent.started",
    "SubagentStop": "agent.stopped",
    "PostToolUse": None,  # olay değil: oturumun hangi repoya girdiğini anlamak için
    # Bekleme sinyali (2026-12-05, tur 1): olay değil, canlı durum. Stop = tur bitti, sıra kullanıcıda;
    # Notification = izin ya da cevap bekliyor; UserPromptSubmit = kullanıcı yazdı, bekleme kalktı.
    "Stop": None,
    "Notification": None,
    "UserPromptSubmit": None,
}

# `relay.py kur` bu listeyi ~/.claude/settings.json'a yazar; kur.sh ve sandikapp kurulum betiği onu çağırır,
# yeni sinyal eklemek için tek yer burası.
HOOK_MATCHERS = {"PostToolUse": "Bash|Edit|Write|MultiEdit|NotebookEdit"}

# Oturum başına hangi repolarda göründüğümüz. Proje thread'leri birden çok repolu klasörde
# (/home/user) açılır; açılışta repo bilinmez. İlk Bash/Edit o repoya girince oturum o projede
# "başladı" olur, kapanışta duyurulduğu her projede "bitti" olur (2026-12-04).
STATE_DIR = os.path.join(os.path.expanduser("~"), ".claude", "relay-durum")


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def repo_name(cwd=None):
    """Oturumun reposu: RELAY_REPO, yoksa origin adresinin son parçası, yoksa klasör adı. Hiçbir zaman hata vermez."""
    if os.environ.get("RELAY_REPO"):
        return os.environ["RELAY_REPO"]
    cwd = cwd or os.getcwd()
    try:
        url = subprocess.run(["git", "-C", cwd, "config", "--get", "remote.origin.url"],
                             capture_output=True, text=True, timeout=1).stdout.strip()
        if url:
            return url.rstrip("/").rsplit("/", 1)[-1].removesuffix(".git")
        top = subprocess.run(["git", "-C", cwd, "rev-parse", "--show-toplevel"],
                             capture_output=True, text=True, timeout=1).stdout.strip()
        return os.path.basename(top) if top else ""
    except Exception:
        return ""


def client_id():
    """Anahtarsız istemci kimliği: RELAY_CLIENT_ID, yoksa Claude hesabının kimliği. Gizli değildir (karar 0006)."""
    return os.environ.get("RELAY_CLIENT_ID") or os.environ.get("CLAUDE_CODE_ACCOUNT_UUID") or ""


def post(events, cwd=None, repo=None):
    return _send("/v1/ingest/bridge", {"events": events}, repo or repo_name(cwd))


def _send(path, payload, repo):
    url, token = os.environ.get("RELAY_URL", ""), os.environ.get("RELAY_BRIDGE_TOKEN", "")
    if not url.startswith("https://") and not url.startswith("http://localhost"):
        return None  # Yapılandırılmamış ya da https değil: hiçbir şey gönderme.
    headers = {"Content-Type": "application/json", "X-Relay-Repo": repo}
    if token:
        headers["Authorization"] = "Bearer " + token
    elif client_id():
        # Anahtarsız eşleştirme (akış A): sahip Relay'de bir kez onaylar. Ham hesap kimliği gönderilmez, hash'i gider.
        headers["X-Relay-Client"] = hashlib.sha256(("relay-client:" + client_id()).encode()).hexdigest()
        headers["X-Relay-Client-Label"] = "Claude (bulut)" if os.environ.get("CLAUDE_CODE_REMOTE") else "Claude Code"
    else:
        return None
    req = urllib.request.Request(
        url.rstrip("/") + path,
        data=json.dumps(payload).encode(),
        headers=headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=3) as r:
            return json.loads(r.read() or b"{}")
    except Exception:
        return None  # Ulaşılamayan sunucu oturumu bozmaz.


def _git(d, *args):
    try:
        return subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, timeout=1).stdout.strip()
    except Exception:
        return ""


def activity_of(data):
    """Araçtan yalnız adı ve hedefin adı: dosyada repo içi yol, Bash'te komutun ilk sözcüğü. İçerik okunmaz."""
    ti = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    act = {"tool": str(data.get("tool_name", ""))[:40]}
    p = ti.get("file_path") or ti.get("notebook_path")
    d = data.get("cwd") or os.getcwd()
    if isinstance(p, str) and p:
        d = os.path.dirname(p)
        while d and not os.path.isdir(d):
            d = os.path.dirname(d)
        top = _git(d, "rev-parse", "--show-toplevel") if d else ""
        act["target"] = os.path.relpath(p, top) if top else os.path.basename(p)
    elif isinstance(ti.get("command"), str):
        # Komutun ilk sözcüğü (ör. flutter, git); argümanlar sır taşıyabilir, gitmez. Ortam atamaları atlanır.
        words = [w for w in ti["command"].split() if "=" not in w]
        first = os.path.basename(words[0]) if words else ""
        if first.replace("-", "").replace("_", "").replace(".", "").isalnum():
            act["target"] = first[:40]
    commit = _git(d, "log", "-1", "--format=%s") if d else ""
    if commit:
        act["commit"] = commit[:200]
    return act


def waiting_of(name, data):
    """Bekleme türü ve en çok araç adı. Bildirim metni, prompt ve araç girdisi gitmez."""
    if name == "UserPromptSubmit":
        return {"waiting": "none"}
    if name == "Stop":
        return {"waiting": "input"}
    kind = str(data.get("notification_type", ""))
    msg = str(data.get("message", ""))
    if kind == "permission_prompt" or (not kind and "permission" in msg):
        act = {"waiting": "permission"}
        # "Claude needs your permission to use Bash" → yalnız araç adı.
        tool = msg.rsplit(" use ", 1)[-1].strip() if " use " in msg else ""
        if tool.replace("_", "").isalnum() and len(tool) <= 40:
            act["waiting_tool"] = tool
        return act
    return {"waiting": "input"}


def install(path=None):
    """Hook'ları kullanıcı ayarına ekler; var olan relay hook'u tekrar eklenmez, başka hook'lara dokunulmaz."""
    path = path or os.path.expanduser("~/.claude/settings.json")
    try:
        s = json.load(open(path))
    except Exception:
        s = {}
    cmd = 'python3 "$HOME/.claude/relay.py" hook'
    hooks = s.setdefault("hooks", {})
    for olay in HOOK_TYPES:
        liste = hooks.setdefault(olay, [])
        if any("relay.py" in h.get("command", "") for g in liste for h in g.get("hooks", [])):
            continue
        grup = {"hooks": [{"type": "command", "command": cmd, "timeout": 5}]}
        if olay in HOOK_MATCHERS:
            grup["matcher"] = HOOK_MATCHERS[olay]
        liste.append(grup)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    json.dump(s, open(path, "w"), indent=2)


def notes_context(res):
    notes = (res or {}).get("notes") or []
    if not notes:
        return None
    lines = [f"- {n.get('body', '')}" for n in notes]
    return "İş sahibi Relay'den bu thread'e not yazdı (sıradaki adımdan önce dikkate al):\n" + "\n".join(lines)


def stable_id(*parts):
    return hashlib.sha256("|".join(str(p) for p in parts).encode()).hexdigest()[:32]


def _state(session):
    path = os.path.join(STATE_DIR, hashlib.sha256(session.encode()).hexdigest()[:16] + ".json")
    try:
        with open(path) as f:
            return path, json.load(f)
    except Exception:
        return path, {"repos": []}


def _save(path, st):
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with open(path, "w") as f:
            json.dump(st, f)
    except Exception:
        pass


def _hook_repo(data):
    """Araç bir dosyaya dokunduysa o dosyanın reposu, yoksa oturumun o anki klasörü. Araç girdisinin yalnız yolu okunur."""
    ti = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    p = ti.get("file_path") or ti.get("notebook_path")
    if isinstance(p, str) and p:
        d = os.path.dirname(p)
        while d and not os.path.isdir(d):
            d = os.path.dirname(d)
        r = repo_name(d) if d else ""
        if r:
            return r
    return repo_name(data.get("cwd"))


def hook():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    name = data.get("hook_event_name", "")
    if name not in HOOK_TYPES:
        return
    session = str(data.get("session_id", ""))[:200]
    # Her thread kendi karakteri: aktör oturumdan türer (RELAY_ACTOR verilmişse o).
    actor = os.environ.get("RELAY_ACTOR") or ("claude-" + session[:6] if session else "claude")
    agent = data.get("agent_id") or data.get("agent_type")
    if agent and name.startswith("Subagent"):
        actor = f"{actor}/{str(agent)[:60]}"
    path, st = _state(session)
    repo = _hook_repo(data)

    def event(etype, r, meta=None):
        return {
            "schema_version": 1,
            "source_event_id": stable_id(etype, session, agent or "", data.get("source", ""), r),
            "type": etype,
            "occurred_at": now(),
            "source_session_id": session or None,
            "from_actor_id": actor,
            "work_item_id": os.environ.get("RELAY_WORK_ITEM") or None,
            "metadata": meta or {},
        }

    def announce(r):
        if r and r not in st["repos"]:
            res = post([event("session.started", r)], repo=r)
            # Onay bekleyen (202 pending) ya da ulaşılamayan istek duyuru sayılmaz; onaydan sonra ilk araç çağrısı yeniden dener (2026-12-04).
            if res is not None and not res.get("pending"):
                st["repos"].append(r)
        if r:
            st["last"] = r

    if name in ("SessionStart", "PostToolUse"):
        announce(repo)
        _save(path, st)
        ctx = None
        if name == "PostToolUse" and repo in st["repos"]:
            ctx = notes_context(_send("/v1/bridge/activity", {"actor": actor, "activity": activity_of(data)}, repo))
        elif name == "SessionStart" and os.environ.get("RELAY_URL"):
            ctx = ('Relay ofisi bu thread\'i gösteriyor. İşe başlayınca ve konu değişince tek satırla ne yaptığını yaz: '
                   'python3 ~/.claude/relay.py not "<ne yapıyorsun>". Sır, kişisel veri, müşteri verisi yazma.')
        if ctx:
            print(json.dumps({"hookSpecificOutput": {"hookEventName": name, "additionalContext": ctx}}, ensure_ascii=False))
        return
    if name in ("Stop", "Notification", "UserPromptSubmit"):
        target = st.get("last")
        if target in st["repos"]:
            _send("/v1/bridge/activity", {"actor": actor, "activity": waiting_of(name, data)}, target)
        return
    meta = {"outcome": "interrupted" if data.get("reason") in ("error", "interrupted") else "completed"} if name in ("SubagentStop", "SessionEnd") else {}
    if name == "SessionEnd":
        for r in st["repos"] or ([repo] if repo else []):
            post([event("session.ended", r, meta)], repo=r)
        try:
            os.remove(path)
        except Exception:
            pass
        return
    target = repo or st.get("last")
    if target:
        post([event(HOOK_TYPES[name], target, meta)], repo=target)
        st["last"] = target
        _save(path, st)


def note(text):
    """Thread'in bilerek yazdığı tek satırlık "ne yapıyorum" notu (seçenek B). Ofiste karakterin altında görünür."""
    session = os.environ.get("CLAUDE_CODE_SESSION_ID", "")
    actor = os.environ.get("RELAY_ACTOR") or ("claude-" + session[:6] if session else "claude")
    res = _send("/v1/bridge/activity", {"actor": actor, "activity": {"note": text.strip()[:200]}}, repo_name())
    ctx = notes_context(res)
    print(ctx or json.dumps({"sent": res is not None}, ensure_ascii=False))


def signal(argv):
    import argparse

    ap = argparse.ArgumentParser(prog="relay.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for cmd in ("consult", "answer", "handoff", "review", "demo", "decision", "applied", "codex"):
        p = sub.add_parser(cmd)
        p.add_argument("--to")
        p.add_argument("--work-item", default=os.environ.get("RELAY_WORK_ITEM"))
        p.add_argument("--evidence")
        p.add_argument("--cause")
        p.add_argument("--summary", help="Kısa, ekranda metin olarak gösterilir; komut değildir.")
        p.add_argument("--question")
        p.add_argument("--recommendation")
        p.add_argument("--impact")
        p.add_argument("--option", action="append", help="id=Etiket (2-4 kez)")
        p.add_argument("--what-changed")
        p.add_argument("--test-steps")
        p.add_argument("--build")
        p.add_argument("--decision-id")
        p.add_argument("--link", help="codex: görev linki (https)")
        p.add_argument("--pr", help="codex: eşlenen PR numarası")
        p.add_argument("--id", help="Tekilleştirme anahtarı; yoksa üretilir.")
    a = ap.parse_args(argv)
    types = {
        "consult": "work.consult_requested", "answer": "work.consult_answered", "handoff": "work.handoff_confirmed",
        "review": "review.requested", "demo": "demo.ready", "decision": "owner.decision_requested",
        "applied": "owner.decision_applied", "codex": "session.started",
    }
    meta = {}
    if a.summary:
        meta["summary"] = a.summary[:280]
    if a.cmd == "decision":
        meta.update(question=a.question, recommendation=a.recommendation, impact=a.impact,
                    options=[{"id": o.split("=", 1)[0], "label": o.split("=", 1)[1]} for o in (a.option or [])])
    if a.cmd == "demo":
        meta.update(what_changed=a.what_changed, test_steps=a.test_steps, build_ref=a.build)
    if a.cmd == "applied":
        meta["decision_id"] = a.decision_id
    if a.cmd == "codex":
        # Codex MVP: yalnız link + PR eşlemesi (§06). Token codex_link kaynağının token'ı olmalı.
        if not (a.link or "").startswith("https://"):
            print(json.dumps({"sent": False, "reason": "--link https:// ile başlamalı"}, ensure_ascii=False))
            return
        a.evidence = a.evidence or stable_id("codex", a.link)
        meta.update(evidence_kind="session", evidence_label="Codex görevi", evidence_url=a.link, pr_number=a.pr)
    event = {
        "schema_version": 1,
        "source_event_id": a.id or stable_id(a.cmd, a.to, a.work_item, a.evidence, now()),
        "type": types[a.cmd],
        "occurred_at": now(),
        "from_actor_id": os.environ.get("RELAY_ACTOR", "claude"),
        "to_actor_id": a.to,
        "work_item_id": a.work_item,
        "evidence_ref": a.evidence,
        "causation_id": a.cause,
        "metadata": {k: v for k, v in meta.items() if v is not None},
    }
    res = post([event])
    print(json.dumps(res or {"sent": False, "reason": "RELAY_URL/RELAY_BRIDGE_TOKEN yok ya da sunucuya ulaşılamadı"}, ensure_ascii=False))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "hook":
        try:
            hook()
        except Exception:
            pass  # Hook oturumu asla bozmaz.
        sys.exit(0)
    if len(sys.argv) > 1 and sys.argv[1] == "kur":
        install()
        sys.exit(0)
    if len(sys.argv) > 2 and sys.argv[1] == "not":
        note(" ".join(sys.argv[2:]))
        sys.exit(0)
    signal(sys.argv[1:])
