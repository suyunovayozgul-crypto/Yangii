#!/usr/bin/env bash
# Mirovoy API — bitta skript bilan o'rnatish (Ubuntu/Debian, root).
# Ishlatish:  sudo bash install_mirovoy.sh
# Qayta ishga tushirsangiz ham xavfsiz: parollar o'zgarmaydi, API fayli yangilanadi.
set -euo pipefail

DIR="${MIROVOY_DIR:-/opt/mirovoy-api}"
PORT="${MIROVOY_PORT:-}"
# port ko'rsatilmasa — oldingi o'rnatishdagi (.env) portni saqlaymiz, aks holda 8090
if [ -z "$PORT" ] && [ -f "${MIROVOY_DIR:-/opt/mirovoy-api}/.env" ]; then
  PORT="$(grep '^MIROVOY_PORT=' "${MIROVOY_DIR:-/opt/mirovoy-api}/.env" | cut -d= -f2)"
fi
PORT="${PORT:-8090}"
DOMAIN="${MIROVOY_DOMAIN:-mirovoytv.uz}"
DRY="${MIROVOY_DRY:-0}"          # 1 = faqat fayllar (sinov uchun), systemd/nginx/pip yo'q
BIN="${MIROVOY_BIN:-/usr/local/bin}"

say() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*"; }

if [ "$DRY" != "1" ] && [ "$(id -u)" -ne 0 ]; then
  echo "Root bilan ishga tushiring: sudo bash install_mirovoy.sh"; exit 1
fi

say "1/7 Papkalar"
mkdir -p "$DIR/data" "$BIN"

say "2/7 API fayli"
cat > "$DIR/mirovoy_api.py" << 'MIROVOY_PY_EOF'
"""
Mirovoy API — ilova uchun avtomatik token tizimi (Flask blueprint).

Oqim:
  1. Ilova birinchi ochilganda POST /api/v1/register  -> device_token (doimiy) + access_token (24 soat)
  2. Har ochilganda / har 24 soatda POST /api/v1/refresh -> yangi access_token
  3. Ilova access_token bilan GET /api/v1/live.m3u8 va /api/v1/vod.m3u8 ni oladi.
     Server tarifga qarab (sinov / pullik) ichini filtrlab beradi. Fayl BITTA (master), siz faqat shuni yangilaysiz.
  4. To'lovdan keyin bot/admin POST /admin/api/v1/grant {code, days} — qurilma "pullik" bo'ladi.

Sozlamalar muhit o'zgaruvchilari orqali (README ga qarang).
"""
import base64
import hashlib
import hmac
import json
import os
import secrets
import sqlite3
import time

from flask import Blueprint, Response, jsonify, request, send_file

bp = Blueprint("mirovoy_api", __name__)

ACCESS_TTL = 24 * 3600
CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


# ----------------------------------------------------------------- config
def _env(name, default=None):
    return os.environ.get(name, default)


def _secret() -> bytes:
    s = _env("MIROVOY_SECRET")
    if not s or len(s) < 16:
        raise RuntimeError("MIROVOY_SECRET o'rnatilmagan (kamida 16 belgi)")
    return s.encode()


def _db_path() -> str:
    return _env("MIROVOY_DB", "mirovoy_api.db")


def _csv_set(name):
    raw = _env(name)
    if raw is None or not raw.strip():
        return None  # None = filtr yo'q (hammasi ochiq)
    return {g.strip().lower() for g in raw.split(",") if g.strip()}


def _db_get(key):
    try:
        with _conn() as c:
            r = c.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return r["value"] if r else None
    except sqlite3.Error:
        return None


def set_setting(key, value):
    with _conn() as c:
        c.execute("INSERT OR REPLACE INTO settings(key, value) VALUES (?,?)", (key, str(value)))


def del_setting(key):
    with _conn() as c:
        c.execute("DELETE FROM settings WHERE key=?", (key,))


def setting(key, env=None, default=None):
    """Panelda saqlangan qiymat > muhit o'zgaruvchisi > standart."""
    v = _db_get(key)
    if v is not None:
        return v
    if env:
        e = _env(env)
        if e not in (None, ""):
            return e
    return default


def _groups(key, env):
    """None = hammasi ochiq; aks holda ochiq guruhlar to'plami (kichik harf)."""
    raw = _db_get(key)
    if raw is not None:
        try:
            v = json.loads(raw)
        except ValueError:
            v = None
        return None if v is None else {str(g).strip().lower() for g in v}
    return _csv_set(env)


def _trial_days() -> int:
    return int(setting("trial_days", "MIROVOY_TRIAL_DAYS", "3"))


def data_dir() -> str:
    return os.path.dirname(os.path.abspath(_db_path()))


def master_path(kind: str) -> str:
    env = _env("MIROVOY_LIVE_MASTER" if kind == "live" else "MIROVOY_VOD_MASTER")
    return env or os.path.join(data_dir(), f"{kind}_master.m3u8")


def epg_path() -> str:
    return os.path.join(data_dir(), "epg.xml.gz")


def package_path(pid: int) -> str:
    return os.path.join(data_dir(), "packages", f"pkg_{int(pid)}.m3u8")


def contact_urls() -> dict:
    """Panelda kiritilgan aloqa ma'lumotlari -> tayyor havolalar (bo'shlari tushirib qoldiriladi)."""
    def get(k):
        return (setting("contact_" + k, default="") or "").strip()

    def http(v):
        return v if v.lower().startswith(("http://", "https://")) else None

    out = {}
    v = get("telegram")
    if v:
        out["telegram"] = http(v) or "https://t.me/" + v.replace("t.me/", "").lstrip("@/")
    v = get("whatsapp")
    if v:
        digits = "".join(ch for ch in v if ch.isdigit())
        out["whatsapp"] = http(v) or (f"https://wa.me/{digits}" if digits else "")
    v = get("instagram")
    if v:
        out["instagram"] = http(v) or "https://instagram.com/" + v.replace("instagram.com/", "").lstrip("@/")
    v = get("youtube")
    if v:
        out["youtube"] = http(v) or "https://youtube.com/@" + v.lstrip("@/")
    v = get("phone")
    if v:
        digits = "".join(ch for ch in v if ch.isdigit())
        if digits:
            out["phone"] = "tel:+" + digits
    v = get("site")
    if v:
        out["site"] = http(v) or "https://" + v.lstrip("/")
    return {k: u for k, u in out.items() if u}


# --------------------------------------------------------------------- db
def _conn():
    c = sqlite3.connect(_db_path(), timeout=10)
    c.row_factory = sqlite3.Row
    c.execute("PRAGMA journal_mode=WAL")
    return c


def init_db():
    with _conn() as c:
        c.executescript(
            """
            CREATE TABLE IF NOT EXISTS devices (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                device_hash TEXT UNIQUE NOT NULL,
                token_hash TEXT NOT NULL,
                code TEXT UNIQUE NOT NULL,
                created_at INTEGER NOT NULL,
                last_seen INTEGER NOT NULL,
                trial_until INTEGER NOT NULL,
                paid_until INTEGER NOT NULL DEFAULT 0,
                blocked INTEGER NOT NULL DEFAULT 0,
                platform TEXT DEFAULT '',
                app_version TEXT DEFAULT ''
            );
            CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS packages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                price TEXT NOT NULL DEFAULT '',
                description TEXT NOT NULL DEFAULT '',
                source_url TEXT NOT NULL DEFAULT '',
                updated INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS login_fail (ip TEXT NOT NULL, ts INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS reg_log (ip TEXT NOT NULL, ts INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_reg_log ON reg_log(ip, ts);
            """
        )


def _sha(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def _new_code(c) -> str:
    while True:
        code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(6))
        if not c.execute("SELECT 1 FROM devices WHERE code=?", (code,)).fetchone():
            return code


# ----------------------------------------------------------- access token
def _b64(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _unb64(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def make_access(device_pk: int, now: int = None) -> (str, int):
    now = now or int(time.time())
    exp = now + ACCESS_TTL
    payload = _b64(json.dumps({"d": device_pk, "e": exp}, separators=(",", ":")).encode())
    sig = _b64(hmac.new(_secret(), payload.encode(), hashlib.sha256).digest())
    return f"{payload}.{sig}", exp


def parse_access(token: str):
    """-> device_pk yoki None"""
    try:
        payload, sig = token.split(".", 1)
        good = _b64(hmac.new(_secret(), payload.encode(), hashlib.sha256).digest())
        if not hmac.compare_digest(sig, good):
            return None
        data = json.loads(_unb64(payload))
        if int(data["e"]) < time.time():
            return None
        return int(data["d"])
    except Exception:
        return None


def tariff_of(row, now: int = None) -> str:
    now = now or int(time.time())
    if row["blocked"]:
        return "blocked"
    if row["paid_until"] > now:
        return "paid"
    if row["trial_until"] > now:
        return "trial"
    return "expired"


def _until(row, tariff):
    return row["paid_until"] if tariff == "paid" else row["trial_until"]


# ------------------------------------------------------------ m3u filtering
def _attr(line: str, name: str) -> str:
    marker = f'{name}="'
    i = line.lower().find(marker.lower())
    if i < 0:
        return ""
    s = i + len(marker)
    e = line.find('"', s)
    return line[s:e] if e > s else ""


_master_cache = {}  # path -> (mtime, header, blocks)


def _load_master(path):
    mtime = os.path.getmtime(path)
    hit = _master_cache.get(path)
    if hit and hit[0] == mtime:
        return hit[1], hit[2]
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    header, blocks, cur, group = [], [], None, ""
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.upper().startswith("#EXTM3U"):
            header.append(line)
        elif line.upper().startswith("#EXTINF"):
            cur = [line]
            group = _attr(line, "group-title")
        elif line.startswith("#"):
            if cur is not None:
                cur.append(line)
                if line.upper().startswith("#EXTGRP:") and not group:
                    group = line.split(":", 1)[1].strip()
        else:
            blocks.append((group.strip().lower(), (cur or []) + [line]))
            cur, group = None, ""
    _master_cache[path] = (mtime, header, blocks)
    return header, blocks


def list_groups(path):
    """[(guruh nomi, soni)] — panelda ko'rsatish uchun (asl yozuvda)."""
    if not path or not os.path.exists(path):
        return [], 0
    _, blocks = _load_master(path)
    counts, order = {}, {}
    for key, lines in blocks:
        if not key:
            continue
        name = _attr(lines[0], "group-title") if lines and lines[0].upper().startswith("#EXTINF") else ""
        if not name:
            for ln in lines:
                if ln.upper().startswith("#EXTGRP:"):
                    name = ln.split(":", 1)[1].strip()
        name = name or key
        order.setdefault(key, name)
        counts[key] = counts.get(key, 0) + 1
    return sorted(((order[k], counts[k]) for k in counts), key=lambda x: x[0].lower()), len(blocks)


def build_playlist(path, allowed_groups, access_token) -> str:
    header, blocks = _load_master(path)
    out = [header[0] if header else "#EXTM3U"]
    for group, lines in blocks:
        if allowed_groups is not None and group not in allowed_groups:
            continue
        for ln in lines:
            out.append(ln.replace("{TOKEN}", access_token) if not ln.startswith("#") else ln)
    return "\n".join(out) + "\n"


# --------------------------------------------------------------- helpers
def _client_ip() -> str:
    if _env("MIROVOY_TRUST_PROXY") == "1":
        fwd = request.headers.get("X-Forwarded-For", "")
        if fwd:
            return fwd.split(",")[0].strip()
    return request.remote_addr or "?"


def _public_base() -> str:
    return (_env("MIROVOY_PUBLIC_BASE") or request.host_url).rstrip("/")


def _session_payload(row, access, exp, now):
    tariff = tariff_of(row, now)
    base = _public_base()
    if os.path.exists(epg_path()):
        epg = f"{base}/api/v1/epg.xml.gz?t={access}"
    else:
        epg = setting("epg_url", "MIROVOY_EPG_URL", "")
    return {
        "access_token": access,
        "access_expires_at": exp,
        "server_time": now,
        "device_code": row["code"],
        "kp_key": setting("kp_key", "MIROVOY_KP_KEY", ""),
        "tariff": tariff,
        "tariff_expires_at": _until(row, tariff),
        "urls": {
            "live": f"{base}/api/v1/live.m3u8",
            "vod": f"{base}/api/v1/vod.m3u8",
            "epg": epg,
        },
    }


def _device_from_bearer():
    auth = request.headers.get("Authorization", "")
    tok = auth[7:].strip() if auth.lower().startswith("bearer ") else request.args.get("t", "")
    pk = parse_access(tok) if tok else None
    if pk is None:
        return None, None
    with _conn() as c:
        row = c.execute("SELECT * FROM devices WHERE id=?", (pk,)).fetchone()
    return row, tok


# ------------------------------------------------------------- endpoints
@bp.post("/api/v1/register")
def register():
    body = request.get_json(silent=True) or {}
    device_id = str(body.get("device_id", "")).strip()
    if len(device_id) < 8 or len(device_id) > 128:
        return jsonify(error="bad_device_id"), 400
    now = int(time.time())
    dev_hash = _sha(device_id)
    device_token = secrets.token_urlsafe(32)

    with _conn() as c:
        row = c.execute("SELECT * FROM devices WHERE device_hash=?", (dev_hash,)).fetchone()
        if row:
            # qayta o'rnatish: tarif saqlanadi, token almashadi
            c.execute(
                "UPDATE devices SET token_hash=?, last_seen=?, platform=?, app_version=? WHERE id=?",
                (_sha(device_token), now, str(body.get("platform", ""))[:32],
                 str(body.get("app_version", ""))[:32], row["id"]),
            )
        else:
            ip = _client_ip()
            limit = int(setting("reg_per_ip_day", "MIROVOY_REG_PER_IP_DAY", "10"))
            c.execute("DELETE FROM reg_log WHERE ts < ?", (now - 86400,))
            n = c.execute("SELECT COUNT(*) FROM reg_log WHERE ip=?", (ip,)).fetchone()[0]
            if n >= limit:
                return jsonify(error="rate_limited"), 429
            c.execute("INSERT INTO reg_log(ip, ts) VALUES (?,?)", (ip, now))
            c.execute(
                "INSERT INTO devices(device_hash, token_hash, code, created_at, last_seen, trial_until, platform, app_version)"
                " VALUES (?,?,?,?,?,?,?,?)",
                (dev_hash, _sha(device_token), _new_code(c), now, now,
                 now + _trial_days() * 86400, str(body.get("platform", ""))[:32],
                 str(body.get("app_version", ""))[:32]),
            )
        row = c.execute("SELECT * FROM devices WHERE device_hash=?", (dev_hash,)).fetchone()

    access, exp = make_access(row["id"], now)
    out = _session_payload(row, access, exp, now)
    out["device_token"] = device_token
    return jsonify(out)


@bp.post("/api/v1/refresh")
def refresh():
    body = request.get_json(silent=True) or {}
    token = str(body.get("device_token", "")).strip()
    if not token:
        return jsonify(error="no_token"), 400
    now = int(time.time())
    with _conn() as c:
        row = c.execute("SELECT * FROM devices WHERE token_hash=?", (_sha(token),)).fetchone()
        if not row:
            return jsonify(error="unknown_device"), 401  # ilova qayta register qiladi
        c.execute("UPDATE devices SET last_seen=? WHERE id=?", (now, row["id"]))
    access, exp = make_access(row["id"], now)
    return jsonify(_session_payload(row, access, exp, now))


def _authorized():
    """-> (row, token, xato_javobi)"""
    row, tok = _device_from_bearer()
    if row is None:
        return None, None, (jsonify(error="unauthorized"), 401)
    tariff = tariff_of(row)
    if tariff in ("expired", "blocked"):
        return None, None, (jsonify(error=tariff, device_code=row["code"]), 403)
    return row, tok, None


def _serve(kind):
    row, tok, err = _authorized()
    if err:
        return err
    tariff = tariff_of(row)
    path = master_path(kind)
    if not os.path.exists(path):
        return jsonify(error="not_configured"), 503

    if kind == "live":
        free = _groups("free_live_groups", "MIROVOY_FREE_GROUPS")
    else:
        free = _groups("free_vod_groups", "MIROVOY_FREE_VOD_GROUPS")

    allowed = None if tariff == "paid" else free
    body = build_playlist(path, allowed, tok)
    etag = '"' + hashlib.sha1(body.encode("utf-8")).hexdigest() + '"'
    if request.headers.get("If-None-Match") == etag:
        return Response(status=304, headers={"ETag": etag})
    return Response(
        body, mimetype="application/x-mpegurl",
        headers={"ETag": etag, "Cache-Control": "private, max-age=0, must-revalidate"},
    )


@bp.get("/api/v1/epg.xml.gz")
def epg_file():
    row, tok, err = _authorized()
    if err:
        return err
    path = epg_path()
    if not os.path.exists(path):
        return jsonify(error="not_configured"), 404
    return send_file(path, mimetype="application/gzip", conditional=True, max_age=0)


@bp.get("/api/v1/live.m3u8")
def live():
    return _serve("live")


@bp.get("/api/v1/vod.m3u8")
def vod():
    return _serve("vod")


# --------------------------------------------------------- pullik paketlar
def _package_count(pid: int) -> int:
    path = package_path(pid)
    if not os.path.exists(path):
        return 0
    try:
        return len(_load_master(path)[1])
    except OSError:
        return 0


@bp.get("/api/v1/packages")
def packages_list():
    """Pullik paketlar ro'yxati + aloqa havolalari. Muddati tugagan qurilma ham ko'ra oladi (bloklanmagan bo'lsa)."""
    row, _tok = _device_from_bearer()
    if row is None:
        return jsonify(error="unauthorized"), 401
    if tariff_of(row) == "blocked":
        return jsonify(error="blocked", device_code=row["code"]), 403
    with _conn() as c:
        rows = c.execute("SELECT * FROM packages ORDER BY id").fetchall()
    items = [{"id": r["id"], "title": r["title"], "price": r["price"],
              "description": r["description"], "count": _package_count(r["id"])}
             for r in rows]
    return jsonify(packages=items, contacts=contact_urls())


@bp.get("/api/v1/packages/<int:pid>.m3u8")
def package_playlist(pid):
    """Paketning test playlisti (ko'rish uchun)."""
    row, tok = _device_from_bearer()
    if row is None:
        return jsonify(error="unauthorized"), 401
    if tariff_of(row) == "blocked":
        return jsonify(error="blocked", device_code=row["code"]), 403
    path = package_path(pid)
    if not os.path.exists(path):
        return jsonify(error="not_found"), 404
    body = build_playlist(path, None, tok)
    etag = '"' + hashlib.sha1(body.encode("utf-8")).hexdigest() + '"'
    if request.headers.get("If-None-Match") == etag:
        return Response(status=304, headers={"ETag": etag})
    return Response(body, mimetype="application/x-mpegurl",
                    headers={"ETag": etag, "Cache-Control": "private, max-age=0, must-revalidate"})


# ----------------------------------------------------------------- admin
def _admin_ok() -> bool:
    key = _env("MIROVOY_ADMIN_KEY", "")
    given = request.headers.get("X-Admin-Key", "")
    return bool(key) and len(key) >= 16 and hmac.compare_digest(key, given)


@bp.post("/admin/api/v1/grant")
def admin_grant():
    if not _admin_ok():
        return jsonify(error="forbidden"), 403
    body = request.get_json(silent=True) or {}
    code = str(body.get("code", "")).strip().upper()
    days = int(body.get("days", 0))
    if not code or days <= 0 or days > 3650:
        return jsonify(error="bad_request"), 400
    now = int(time.time())
    with _conn() as c:
        row = c.execute("SELECT * FROM devices WHERE code=?", (code,)).fetchone()
        if not row:
            return jsonify(error="code_not_found"), 404
        start = max(now, row["paid_until"])
        new_until = start + days * 86400
        c.execute("UPDATE devices SET paid_until=?, blocked=0 WHERE id=?", (new_until, row["id"]))
    return jsonify(ok=True, code=code, paid_until=new_until)


@bp.post("/admin/api/v1/revoke")
def admin_revoke():
    if not _admin_ok():
        return jsonify(error="forbidden"), 403
    body = request.get_json(silent=True) or {}
    code = str(body.get("code", "")).strip().upper()
    with _conn() as c:
        n = c.execute("UPDATE devices SET blocked=1, paid_until=0 WHERE code=?", (code,)).rowcount
    return jsonify(ok=bool(n)), (200 if n else 404)


@bp.get("/admin/api/v1/stats")
def admin_stats():
    if not _admin_ok():
        return jsonify(error="forbidden"), 403
    now = int(time.time())
    with _conn() as c:
        rows = c.execute("SELECT * FROM devices").fetchall()
    out = {"total": len(rows), "paid": 0, "trial": 0, "expired": 0, "blocked": 0}
    for r in rows:
        out[tariff_of(r, now)] += 1
    return jsonify(out)


def init_app(app):
    init_db()
    app.register_blueprint(bp)
    import mirovoy_panel  # veb admin panel (/panel/)
    app.register_blueprint(mirovoy_panel.bp)
MIROVOY_PY_EOF
cat > "$DIR/mirovoy_panel.py" << 'PANEL_PY_EOF'
"""
Mirovoy veb admin panel  —  /panel/

Parol bilan himoyalangan BITTA sahifa: kanallar, kino va EPG ni shu yerga joylaysiz
(fayl yuklab, matn qo'yib yoki URL dan olib), sinovda ochiq guruhlarni tanlaysiz,
qurilmalarga obuna berasiz. Ilova hammasini avtomatik oladi.
Parol: MIROVOY_ADMIN_PASSWORD (kamida 8 belgi).
"""
import functools
import gzip
import hashlib
import hmac
import html
import io
import ipaddress
import json
import os
import shutil
import socket
import time
import urllib.parse
import urllib.request
from datetime import datetime

from flask import Blueprint, Response, jsonify, redirect, request

import mirovoy_api as api

bp = Blueprint("mirovoy_panel", __name__)

COOKIE = "mv_admin"
SESSION_SECONDS = 7 * 86400
MAX_M3U = 25 * 1024 * 1024
MAX_EPG = 200 * 1024 * 1024
KINDS = {"live": "Kanallar", "vod": "Kino", "epg": "EPG (teleprogramma)"}
h = html.escape


# ------------------------------------------------------------------ auth
def _password() -> str:
    pw = os.environ.get("MIROVOY_ADMIN_PASSWORD", "")
    return pw if len(pw) >= 8 else ""


def _sig(msg: str) -> str:
    return hmac.new(api._secret(), msg.encode(), hashlib.sha256).hexdigest()


def _new_cookie() -> str:
    exp = int(time.time()) + SESSION_SECONDS
    return f"{exp}.{_sig('adm|' + str(exp))}"


def _logged_in() -> bool:
    val = request.cookies.get(COOKIE, "")
    try:
        exp, sig = val.split(".", 1)
        return int(exp) > time.time() and hmac.compare_digest(sig, _sig("adm|" + exp))
    except ValueError:
        return False


def _csrf() -> str:
    return _sig("csrf|" + request.cookies.get(COOKIE, ""))[:32]


def _is_https() -> bool:
    return request.is_secure or request.headers.get("X-Forwarded-Proto", "") == "https"


def _back(msg="", ok=True):
    q = f"?m={urllib.parse.quote(msg)}&ok={1 if ok else 0}" if msg else ""
    return redirect("/panel/" + q, code=303)


def _guard(fn):
    @functools.wraps(fn)
    def wrapper(*a, **kw):
        if not _password():
            return Response("Panel o'chirilgan", 503)
        if not _logged_in():
            return _back("Avval kiring", False)
        if not hmac.compare_digest(request.form.get("_csrf", ""), _csrf()):
            return _back("Sessiya eskirgan, sahifani yangilang", False)
        return fn(*a, **kw)
    return wrapper


# -------------------------------------------------------------- ingestion
def _check_host(host: str):
    if os.environ.get("MIROVOY_ALLOW_PRIVATE_URLS") == "1":
        return
    try:
        infos = socket.getaddrinfo(host, None)
    except socket.gaierror:
        raise ValueError("Manzil topilmadi")
    for info in infos:
        ip = ipaddress.ip_address(info[4][0])
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast:
            raise ValueError("Ichki tarmoq manziliga ruxsat yo'q")


def fetch_url(url: str, cap: int) -> bytes:
    u = urllib.parse.urlparse(url.strip())
    if u.scheme not in ("http", "https") or not u.hostname:
        raise ValueError("URL noto'g'ri (http:// yoki https:// bilan boshlansin)")
    _check_host(u.hostname)
    req = urllib.request.Request(url.strip(), headers={"User-Agent": "MirovoyPanel/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=40) as r:
            final = urllib.parse.urlparse(r.geturl())
            if final.hostname:
                _check_host(final.hostname)
            buf = bytearray()
            while True:
                chunk = r.read(1 << 20)
                if not chunk:
                    break
                buf += chunk
                if len(buf) > cap:
                    raise ValueError("Fayl juda katta")
            return bytes(buf)
    except ValueError:
        raise
    except Exception as e:
        raise ValueError(f"Yuklab bo'lmadi: {e}")


def _atomic_write(path: str, data: bytes):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        shutil.copy2(path, path + ".prev")
    tmp = path + ".tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, path)


def _ingest_m3u(kind: str, data: bytes) -> str:
    return _ingest_m3u_to(api.master_path(kind), data)


def _ingest_m3u_to(path: str, data: bytes) -> str:
    if not data:
        raise ValueError("Fayl bo'sh")
    if len(data) > MAX_M3U:
        raise ValueError("Fayl juda katta (25 MB gacha)")
    text = data.decode("utf-8-sig", errors="replace")
    streams = sum(1 for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("#"))
    if streams == 0 or "#EXTINF" not in text.upper():
        raise ValueError("Bu M3U playlist emas (#EXTINF va oqim manzillari topilmadi)")
    _atomic_write(path, text.encode("utf-8"))
    api._master_cache.pop(path, None)
    return f"{streams} ta yozuv"


def _ingest_epg(data: bytes) -> str:
    if not data:
        raise ValueError("Fayl bo'sh")
    if len(data) > MAX_EPG:
        raise ValueError("Fayl juda katta (200 MB gacha)")
    if data[:2] != b"\x1f\x8b":
        if not data.lstrip()[:1] == b"<":
            raise ValueError("Bu EPG (XMLTV) fayli emas")
        data = gzip.compress(data, 6)
    try:
        head = gzip.GzipFile(fileobj=io.BytesIO(data)).read(4096)
    except Exception:
        raise ValueError("gzip fayl buzilgan")
    if b"<tv" not in head and b"<?xml" not in head:
        raise ValueError("Bu EPG (XMLTV) fayli emas")
    _atomic_write(api.epg_path(), data)
    return f"{len(data) // 1024} KB"


def ingest(kind: str, data: bytes) -> str:
    info = _ingest_epg(data) if kind == "epg" else _ingest_m3u(kind, data)
    api.set_setting(f"{kind}_updated", int(time.time()))
    return info


def sync_kind(kind: str) -> str:
    src = api.setting(f"{kind}_source")
    if not src:
        raise ValueError("URL manbasi yo'q")
    return ingest(kind, fetch_url(src, MAX_EPG if kind == "epg" else MAX_M3U))


def ingest_package(pid: int, data: bytes, source: str = "") -> str:
    info = _ingest_m3u_to(api.package_path(pid), data)
    with api._conn() as c:
        c.execute("UPDATE packages SET source_url=?, updated=? WHERE id=?", (source, int(time.time()), pid))
    return info


def sync_all() -> dict:
    out = {}
    with api._conn() as c:
        pkgs = c.execute("SELECT id, source_url FROM packages WHERE source_url != ''").fetchall()
    for r in pkgs:
        try:
            out[f"package_{r['id']}"] = {"ok": True, "info": ingest_package(r["id"], fetch_url(r["source_url"], MAX_M3U), r["source_url"])}
        except Exception as e:
            out[f"package_{r['id']}"] = {"ok": False, "error": str(e)}
    for kind in KINDS:
        if api.setting(f"{kind}_source"):
            try:
                out[kind] = {"ok": True, "info": sync_kind(kind)}
            except Exception as e:
                out[kind] = {"ok": False, "error": str(e)}
    return out


# ------------------------------------------------------------------ pages
CSS = """
*{box-sizing:border-box}body{margin:0;background:#0b1020;color:#e2e8f0;font:15px/1.45 system-ui,Segoe UI,Roboto,sans-serif}
.w{max-width:980px;margin:0 auto;padding:14px}h1{font-size:20px;margin:6px 0 14px}h2{font-size:16px;margin:0 0 10px}
.card{background:#111a2e;border:1px solid #1e293b;border-radius:12px;padding:14px;margin-bottom:14px}
.row{display:flex;gap:8px;flex-wrap:wrap;align-items:center}.grow{flex:1;min-width:140px}
input,textarea,select{background:#0b1020;color:#e2e8f0;border:1px solid #334155;border-radius:8px;padding:9px;font:inherit;max-width:100%}
input[type=text],input[type=password],input[type=url],input[type=number],textarea{width:100%}textarea{min-height:110px}
button{background:#2563eb;color:#fff;border:0;border-radius:8px;padding:9px 14px;font:inherit;cursor:pointer}
button.g{background:#334155}button.r{background:#b91c1c}button.s{padding:6px 10px;font-size:13px}
.m{padding:10px 12px;border-radius:8px;margin-bottom:12px}.ok{background:#052e16;border:1px solid #166534}.er{background:#450a0a;border:1px solid #991b1b}
.chips{display:flex;gap:8px;flex-wrap:wrap;margin-bottom:14px}.chip{background:#111a2e;border:1px solid #1e293b;border-radius:20px;padding:5px 12px;font-size:13px}
.muted{color:#94a3b8;font-size:13px}details{margin:8px 0}summary{cursor:pointer;color:#93c5fd}
table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:6px 4px;border-bottom:1px solid #1e293b;text-align:left;vertical-align:middle}
.tag{padding:2px 8px;border-radius:10px;font-size:12px}.paid{background:#14532d}.trial{background:#713f12}.expired,.blocked{background:#7f1d1d}
.grp{display:grid;grid-template-columns:repeat(auto-fill,minmax(200px,1fr));gap:4px;margin:8px 0;max-height:260px;overflow:auto}
.grp label{font-size:13px}
"""


def _page(body: str) -> Response:
    doc = ('<!doctype html><html lang="uz"><head><meta charset="utf-8">'
           '<meta name="viewport" content="width=device-width,initial-scale=1">'
           '<title>Mirovoy panel</title><style>' + CSS + '</style></head><body><div class="w">'
           + body + '</div></body></html>')
    return Response(doc, mimetype="text/html", headers={"Cache-Control": "no-store"})


def _fmt(ts) -> str:
    try:
        ts = int(ts)
    except (TypeError, ValueError):
        return "—"
    return datetime.fromtimestamp(ts).strftime("%Y-%m-%d %H:%M") if ts > 0 else "—"


def _login_page(msg=""):
    note = f'<div class="m er">{h(msg)}</div>' if msg else ""
    return _page(f"""<h1>Mirovoy TV — admin</h1>{note}
<div class="card"><form method="post" action="/panel/login">
<p><input type="password" name="password" placeholder="Parol" autofocus></p>
<button>Kirish</button></form></div>""")


def _csrf_field() -> str:
    return f'<input type="hidden" name="_csrf" value="{_csrf()}">'


def _source_card(kind: str) -> str:
    title = KINDS[kind]
    upd = api.setting(f"{kind}_updated")
    src = api.setting(f"{kind}_source", default="")
    if kind == "epg":
        p = api.epg_path()
        exists = os.path.exists(p)
        info = f"{os.path.getsize(p) // 1024} KB" if exists else "yuklanmagan"
    else:
        p = api.master_path(kind)
        exists = os.path.exists(p)
        groups, total = api.list_groups(p)
        info = f"{total} ta yozuv, {len(groups)} guruh" if exists and total else "yuklanmagan"
    src_line = (f'<div class="muted">Manba: {h(src)}</div>' if src else "")
    text_form = "" if kind == "epg" else f"""
<details><summary>Matn qo'yish</summary><form method="post" action="/panel/upload/{kind}">{_csrf_field()}
<input type="hidden" name="mode" value="text"><textarea name="text" placeholder="#EXTM3U ..."></textarea>
<p><button>Saqlash</button></p></form></details>"""
    sync = (f'<form method="post" action="/panel/sync/{kind}" style="display:inline">{_csrf_field()}'
            f'<button class="g s">URL dan hozir yangilash</button></form>') if src else ""
    accept = ".xml,.gz" if kind == "epg" else ".m3u,.m3u8,.txt"
    return f"""<div class="card"><h2>{h(title)}</h2>
<div class="muted">Holat: {h(info)} · yangilangan: {_fmt(upd)}</div>{src_line}
<details open><summary>URL dan olish (keyin avtomatik yangilanadi)</summary>
<form method="post" action="/panel/upload/{kind}">{_csrf_field()}<input type="hidden" name="mode" value="url">
<div class="row"><input class="grow" type="url" name="url" placeholder="https://..." value="{h(src)}"><button>Olish</button></div></form>
{sync}</details>
<details><summary>Fayl yuklash</summary><form method="post" action="/panel/upload/{kind}" enctype="multipart/form-data">{_csrf_field()}
<input type="hidden" name="mode" value="file"><div class="row"><input class="grow" type="file" name="file" accept="{accept}"><button>Yuklash</button></div></form></details>
{text_form}</div>"""


def _packages_card() -> str:
    with api._conn() as c:
        rows = c.execute("SELECT * FROM packages ORDER BY id").fetchall()
    items = []
    for r in rows:
        pid = r["id"]
        cnt = api._package_count(pid)
        src = r["source_url"]
        items.append(f"""<div class="card" style="background:#0d1426">
<form method="post" action="/panel/package/{pid}/save">{_csrf_field()}
<div class="row"><input class="grow" type="text" name="title" value="{h(r['title'])}" placeholder="Paket nomi">
<input type="text" name="price" value="{h(r['price'])}" placeholder="Narxi (masalan 150 000 so'm/oy)" style="max-width:260px"></div>
<p><textarea name="description" placeholder="Tavsif: bu test, sotib olish uchun admin bilan bog'laning...">{h(r['description'])}</textarea></p>
<div class="row"><button name="do" value="save">Saqlash</button>
<button class="r" name="do" value="delete" onclick="return confirm('Paket o\'chirilsinmi?')">O'chirish</button>
<span class="muted">Test playlist: {cnt} ta yozuv · yangilangan: {_fmt(r['updated'])}</span></div></form>
{('<div class="muted">Manba: ' + h(src) + '</div>') if src else ''}
<details><summary>Test playlist (URL / fayl / matn)</summary>
<form method="post" action="/panel/package/{pid}/upload">{_csrf_field()}<input type="hidden" name="mode" value="url">
<div class="row"><input class="grow" type="url" name="url" placeholder="https://..." value="{h(src)}"><button>URL dan olish</button></div></form>
<form method="post" action="/panel/package/{pid}/upload" enctype="multipart/form-data" style="margin-top:8px">{_csrf_field()}<input type="hidden" name="mode" value="file">
<div class="row"><input class="grow" type="file" name="file" accept=".m3u,.m3u8,.txt"><button>Yuklash</button></div></form>
<form method="post" action="/panel/package/{pid}/upload" style="margin-top:8px">{_csrf_field()}<input type="hidden" name="mode" value="text">
<textarea name="text" placeholder="#EXTM3U ..."></textarea><p><button>Matn bilan saqlash</button></p></form></details>
</div>""")
    body = "".join(items) or '<div class="muted">Hali paket yo\'q. Pastdan qo\'shing.</div>'
    return f"""<div class="card"><h2>Pullik paketlar</h2>
<div class="muted">Ilovada "Pullik paketlar" bo'limida chiqadi: har birining narxi, tavsifi va test playlisti (ko'rish uchun).</div>
{body}
<details {"open" if not rows else ""}><summary>+ Yangi paket qo'shish</summary>
<form method="post" action="/panel/package/new">{_csrf_field()}
<div class="row"><input class="grow" type="text" name="title" placeholder="Paket nomi" required>
<input type="text" name="price" placeholder="Narxi" style="max-width:260px"></div>
<p><textarea name="description" placeholder="Tavsif"></textarea></p><button>Qo'shish</button></form></details></div>"""


def _groups_block(kind: str, label: str, setting_key: str, env: str) -> str:
    groups, total = api.list_groups(api.master_path(kind))
    current = api._groups(setting_key, env)
    all_open = current is None
    boxes = "".join(
        f'<label><input type="checkbox" name="{kind}_g" value="{h(n)}" '
        f'{"checked" if (current and n.strip().lower() in current) else ""}> {h(n)} ({c})</label>'
        for n, c in groups
    ) or '<span class="muted">Avval playlist yuklang</span>'
    return f"""<div style="margin-top:10px"><b>{h(label)}</b> — sinov tokeniga ochiq:
<div><label><input type="radio" name="{kind}_mode" value="all" {"checked" if all_open else ""}> hammasi</label>
&nbsp; <label><input type="radio" name="{kind}_mode" value="selected" {"" if all_open else "checked"}> faqat tanlanganlar</label></div>
<div class="grp">{boxes}</div></div>"""


def _devices_block(q: str) -> str:
    conn = api._conn()
    try:
        if q:
            rows = conn.execute("SELECT * FROM devices WHERE code LIKE ? ORDER BY last_seen DESC LIMIT 100",
                                (f"%{q.upper()}%",)).fetchall()
        else:
            rows = conn.execute("SELECT * FROM devices ORDER BY last_seen DESC LIMIT 100").fetchall()
    finally:
        conn.close()
    now = int(time.time())
    trs = []
    for r in rows:
        t = api.tariff_of(r, now)
        until = api._until(r, t) if t in ("paid", "trial") else 0
        trs.append(f"""<tr><td><b>{h(r['code'])}</b></td><td><span class="tag {t}">{t}</span></td>
<td>{_fmt(until)}</td><td>{_fmt(r['last_seen'])}</td><td>{h(r['platform'] or '')}</td>
<td><form method="post" action="/panel/device" class="row" style="flex-wrap:nowrap">{_csrf_field()}
<input type="hidden" name="code" value="{h(r['code'])}">
<input type="number" name="days" value="30" min="1" max="3650" style="width:70px">
<button class="s" name="do" value="grant">Obuna</button>
<button class="s r" name="do" value="revoke">Blok</button></form></td></tr>""")
    body = "".join(trs) or '<tr><td colspan="6" class="muted">Hali qurilma yo\'q</td></tr>'
    return f"""<table><tr><th>Kod</th><th>Tarif</th><th>Muddat</th><th>Oxirgi kirish</th><th>Qurilma</th><th></th></tr>{body}</table>"""


def _dashboard(msg: str, ok: bool, q: str) -> Response:
    conn = api._conn()
    try:
        allrows = conn.execute("SELECT * FROM devices").fetchall()
    finally:
        conn.close()
    now = int(time.time())
    st = {"paid": 0, "trial": 0, "expired": 0, "blocked": 0}
    for r in allrows:
        st[api.tariff_of(r, now)] += 1
    note = f'<div class="m {"ok" if ok else "er"}">{h(msg)}</div>' if msg else ""
    chips = (f'<span class="chip">Jami: {len(allrows)}</span><span class="chip">Pullik: {st["paid"]}</span>'
             f'<span class="chip">Sinov: {st["trial"]}</span><span class="chip">Tugagan: {st["expired"]}</span>'
             f'<span class="chip">Blok: {st["blocked"]}</span>')
    settings = f"""<div class="card"><h2>Sozlamalar</h2>
<form method="post" action="/panel/settings">{_csrf_field()}
<div class="row"><label>Sinov kunlari <input type="number" name="trial_days" min="0" max="365" value="{h(str(api._trial_days()))}" style="width:90px"></label>
<label>Bir IP dan kuniga yangi qurilma <input type="number" name="reg_per_ip_day" min="1" max="1000" value="{h(api.setting('reg_per_ip_day', 'MIROVOY_REG_PER_IP_DAY', '10'))}" style="width:90px"></label></div>
<p class="muted" style="margin-bottom:4px"><b>Aloqa</b> — "Sotib olish" tugmasida chiqadi (bo'sh qoldirilsa chiqmaydi)</p>
<div class="row">
<input class="grow" type="text" name="contact_telegram" value="{h(api.setting('contact_telegram', default=''))}" placeholder="Telegram: @username yoki havola">
<input class="grow" type="text" name="contact_whatsapp" value="{h(api.setting('contact_whatsapp', default=''))}" placeholder="WhatsApp raqam: 998901234567">
</div><div class="row" style="margin-top:6px">
<input class="grow" type="text" name="contact_instagram" value="{h(api.setting('contact_instagram', default=''))}" placeholder="Instagram: @username">
<input class="grow" type="text" name="contact_youtube" value="{h(api.setting('contact_youtube', default=''))}" placeholder="YouTube: @kanal yoki havola">
</div><div class="row" style="margin-top:6px">
<input class="grow" type="text" name="contact_phone" value="{h(api.setting('contact_phone', default=''))}" placeholder="Telefon: +998901234567">
<input class="grow" type="text" name="contact_site" value="{h(api.setting('contact_site', default=''))}" placeholder="Sayt: mirovoytv.uz">
</div>
<p><label>Kinopoisk API kaliti (film posteri, tavsifi, janri uchun — kinopoiskapiunofficial.tech)<br>
<input type="text" name="kp_key" value="{h(api.setting('kp_key', 'MIROVOY_KP_KEY', ''))}" placeholder="kalit"></label></p>
{_groups_block("live", "Kanallar", "free_live_groups", "MIROVOY_FREE_GROUPS")}
{_groups_block("vod", "Kino", "free_vod_groups", "MIROVOY_FREE_VOD_GROUPS")}
<p><button>Saqlash</button></p></form></div>"""
    body = f"""<div class="row"><h1 class="grow">Mirovoy TV — admin</h1>
<form method="post" action="/panel/logout">{_csrf_field()}<button class="g s">Chiqish</button></form></div>
{note}<div class="chips">{chips}</div>
{_source_card("live")}{_source_card("vod")}{_source_card("epg")}{_packages_card()}{settings}
<div class="card"><h2>Qurilmalar</h2>
<form method="get" action="/panel/" class="row" style="margin-bottom:8px"><input class="grow" type="text" name="q" placeholder="Kod bo'yicha qidirish" value="{h(q)}"><button class="g s">Qidirish</button></form>
{_devices_block(q)}</div>"""
    return _page(body)


# ----------------------------------------------------------------- routes
@bp.get("/panel")
@bp.get("/panel/")
def home():
    if not _password():
        return Response("Panel o'chirilgan: .env da MIROVOY_ADMIN_PASSWORD (8+ belgi) o'rnating", 503)
    msg = request.args.get("m", "")
    if not _logged_in():
        return _login_page(msg)
    return _dashboard(msg, request.args.get("ok", "1") == "1", request.args.get("q", "").strip())


@bp.post("/panel/login")
def login():
    if not _password():
        return Response("Panel o'chirilgan", 503)
    ip = api._client_ip()
    now = int(time.time())
    with api._conn() as c:
        c.execute("DELETE FROM login_fail WHERE ts < ?", (now - 900,))
        n = c.execute("SELECT COUNT(*) FROM login_fail WHERE ip=?", (ip,)).fetchone()[0]
        if n >= 8:
            return _login_page("Juda ko'p urinish. 15 daqiqadan keyin qayta urining."), 429
        if hmac.compare_digest(request.form.get("password", ""), _password()):
            c.execute("DELETE FROM login_fail WHERE ip=?", (ip,))
            resp = redirect("/panel/", code=303)
            resp.set_cookie(COOKIE, _new_cookie(), max_age=SESSION_SECONDS, httponly=True,
                            samesite="Lax", secure=_is_https(), path="/panel")
            return resp
        c.execute("INSERT INTO login_fail(ip, ts) VALUES (?,?)", (ip, now))
    return _login_page("Parol noto'g'ri")


@bp.post("/panel/logout")
@_guard
def logout():
    resp = redirect("/panel/", code=303)
    resp.delete_cookie(COOKIE, path="/panel")
    return resp


@bp.post("/panel/upload/<kind>")
@_guard
def upload(kind):
    if kind not in KINDS:
        return _back("Noma'lum bo'lim", False)
    mode = request.form.get("mode", "")
    cap = MAX_EPG if kind == "epg" else MAX_M3U
    try:
        src = None
        if mode == "file":
            f = request.files.get("file")
            data = f.read(cap + 1) if f else b""
        elif mode == "text" and kind != "epg":
            data = request.form.get("text", "").encode("utf-8")
        elif mode == "url":
            src = request.form.get("url", "").strip()
            data = fetch_url(src, cap)
        else:
            return _back("Usul tanlanmadi", False)
        info = ingest(kind, data)
        if src:
            api.set_setting(f"{kind}_source", src)
        else:
            api.del_setting(f"{kind}_source")  # qo'lda yuklangan — avtomatik yangilanmasin
        return _back(f"{KINDS[kind]}: saqlandi ({info})")
    except ValueError as e:
        return _back(f"{KINDS[kind]}: {e}", False)
    except Exception as e:
        return _back(f"{KINDS[kind]}: xato — {e}", False)


@bp.post("/panel/sync/<kind>")
@_guard
def sync(kind):
    if kind not in KINDS:
        return _back("Noma'lum bo'lim", False)
    try:
        return _back(f"{KINDS[kind]}: yangilandi ({sync_kind(kind)})")
    except Exception as e:
        return _back(f"{KINDS[kind]}: {e}", False)


@bp.post("/panel/package/new")
@_guard
def package_new():
    title = request.form.get("title", "").strip()[:120]
    if not title:
        return _back("Paket nomini kiriting", False)
    with api._conn() as c:
        c.execute("INSERT INTO packages(title, price, description) VALUES (?,?,?)",
                  (title, request.form.get("price", "").strip()[:80],
                   request.form.get("description", "").strip()[:2000]))
    return _back(f"Paket qo'shildi: {title}")


@bp.post("/panel/package/<int:pid>/save")
@_guard
def package_save(pid):
    with api._conn() as c:
        row = c.execute("SELECT id FROM packages WHERE id=?", (pid,)).fetchone()
        if not row:
            return _back("Paket topilmadi", False)
        if request.form.get("do") == "delete":
            c.execute("DELETE FROM packages WHERE id=?", (pid,))
            try:
                os.remove(api.package_path(pid))
            except OSError:
                pass
            return _back("Paket o'chirildi")
        title = request.form.get("title", "").strip()[:120]
        if not title:
            return _back("Paket nomi bo'sh bo'lmasin", False)
        c.execute("UPDATE packages SET title=?, price=?, description=? WHERE id=?",
                  (title, request.form.get("price", "").strip()[:80],
                   request.form.get("description", "").strip()[:2000], pid))
    return _back("Paket saqlandi")


@bp.post("/panel/package/<int:pid>/upload")
@_guard
def package_upload(pid):
    with api._conn() as c:
        if not c.execute("SELECT id FROM packages WHERE id=?", (pid,)).fetchone():
            return _back("Paket topilmadi", False)
    mode = request.form.get("mode", "")
    try:
        src = ""
        if mode == "file":
            f = request.files.get("file")
            data = f.read(MAX_M3U + 1) if f else b""
        elif mode == "text":
            data = request.form.get("text", "").encode("utf-8")
        elif mode == "url":
            src = request.form.get("url", "").strip()
            data = fetch_url(src, MAX_M3U)
        else:
            return _back("Usul tanlanmadi", False)
        info = ingest_package(pid, data, src)
        return _back(f"Paket playlisti saqlandi ({info})")
    except ValueError as e:
        return _back(f"Paket: {e}", False)
    except Exception as e:
        return _back(f"Paket: xato — {e}", False)


@bp.post("/panel/settings")
@_guard
def settings():
    try:
        td = max(0, min(365, int(request.form.get("trial_days", "3"))))
        rl = max(1, min(1000, int(request.form.get("reg_per_ip_day", "10"))))
    except ValueError:
        return _back("Raqam kiriting", False)
    api.set_setting("trial_days", td)
    api.set_setting("reg_per_ip_day", rl)
    api.set_setting("kp_key", request.form.get("kp_key", "").strip()[:100])
    for k in ("telegram", "whatsapp", "instagram", "youtube", "phone", "site"):
        api.set_setting("contact_" + k, request.form.get("contact_" + k, "").strip()[:200])
    for kind, key in (("live", "free_live_groups"), ("vod", "free_vod_groups")):
        if request.form.get(f"{kind}_mode") == "selected":
            api.set_setting(key, json.dumps(request.form.getlist(f"{kind}_g"), ensure_ascii=False))
        else:
            api.set_setting(key, "null")
    return _back("Sozlamalar saqlandi")


@bp.post("/panel/device")
@_guard
def device():
    code = request.form.get("code", "").strip().upper()
    now = int(time.time())
    with api._conn() as c:
        row = c.execute("SELECT * FROM devices WHERE code=?", (code,)).fetchone()
        if not row:
            return _back("Kod topilmadi", False)
        if request.form.get("do") == "revoke":
            c.execute("UPDATE devices SET blocked=1, paid_until=0 WHERE id=?", (row["id"],))
            return _back(f"{code}: bloklandi")
        try:
            days = max(1, min(3650, int(request.form.get("days", "30"))))
        except ValueError:
            return _back("Kun raqam bo'lishi kerak", False)
        until = max(now, row["paid_until"]) + days * 86400
        c.execute("UPDATE devices SET paid_until=?, blocked=0 WHERE id=?", (until, row["id"]))
    return _back(f"{code}: {days} kunlik obuna berildi")


@bp.post("/admin/api/v1/sync")
def admin_sync():
    if not api._admin_ok():
        return jsonify(error="forbidden"), 403
    return jsonify(sync_all())
PANEL_PY_EOF
cat > "$DIR/wsgi.py" << 'WSGI_EOF'
from flask import Flask
import mirovoy_api

app = Flask(__name__)
mirovoy_api.init_app(app)
WSGI_EOF

say "3/7 Python muhiti"
if [ "$DRY" != "1" ]; then
  if ! python3 -m venv "$DIR/venv" 2>/dev/null; then
    apt-get update -y && apt-get install -y python3-venv
    python3 -m venv "$DIR/venv"
  fi
  "$DIR/venv/bin/pip" install --quiet --upgrade pip flask gunicorn
else
  echo "(DRY: o'tkazib yuborildi)"
fi

say "4/7 Sozlamalar (.env)"
rnd() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
if [ ! -f "$DIR/.env" ]; then
  cat > "$DIR/.env" << ENV_EOF
MIROVOY_SECRET=$(rnd)
MIROVOY_ADMIN_KEY=$(rnd)
MIROVOY_ADMIN_PASSWORD=$(rnd | head -c 14)
MIROVOY_DB=$DIR/data/api.db
MIROVOY_PUBLIC_BASE=https://$DOMAIN
MIROVOY_TRUST_PROXY=1
MIROVOY_PORT=$PORT
ENV_EOF
  chmod 600 "$DIR/.env"
  echo "Yangi .env yaratildi: $DIR/.env"
else
  echo ".env bor — parollar o'zgartirilmadi"
  if ! grep -q '^MIROVOY_ADMIN_PASSWORD=' "$DIR/.env"; then
    echo "MIROVOY_ADMIN_PASSWORD=$(rnd | head -c 14)" >> "$DIR/.env"
    echo "Panel paroli qo'shildi"
  fi
fi
# port o'zgargan bo'lsa .env ham yangilansin (yordamchi buyruqlar shundan o'qiydi)
sed -i "s/^MIROVOY_PORT=.*/MIROVOY_PORT=$PORT/" "$DIR/.env"
for f in live_master vod_master; do
  if [ ! -f "$DIR/data/$f.m3u8" ]; then
    printf '#EXTM3U\n' > "$DIR/data/$f.m3u8"
    warn "$DIR/data/$f.m3u8 bo'sh — haqiqiy ro'yxatingizni shu nomga qo'ying"
  fi
done

say "5/7 Yordamchi buyruqlar"
cat > "$BIN/mirovoy-grant" << 'GRANT_EOF'
#!/usr/bin/env bash
# mirovoy-grant KOD [KUN]   — to'lovdan keyin obuna berish (standart 30 kun)
set -euo pipefail
set -a; . __DIR__/.env; set +a
CODE="${1:-}"; DAYS="${2:-30}"
[[ "$CODE" =~ ^[A-Za-z0-9]{6}$ ]] || { echo "Ishlatish: mirovoy-grant KOD(6 belgi) [KUN]"; exit 1; }
[[ "$DAYS" =~ ^[0-9]{1,4}$ ]] || { echo "KUN raqam bo'lishi kerak"; exit 1; }
curl -s -X POST "http://127.0.0.1:$MIROVOY_PORT/admin/api/v1/grant" \
  -H "X-Admin-Key: $MIROVOY_ADMIN_KEY" -H 'Content-Type: application/json' \
  -d "{\"code\":\"$CODE\",\"days\":$DAYS}"; echo
GRANT_EOF
cat > "$BIN/mirovoy-revoke" << 'REVOKE_EOF'
#!/usr/bin/env bash
# mirovoy-revoke KOD   — qurilmani bloklash
set -euo pipefail
set -a; . __DIR__/.env; set +a
CODE="${1:-}"
[[ "$CODE" =~ ^[A-Za-z0-9]{6}$ ]] || { echo "Ishlatish: mirovoy-revoke KOD"; exit 1; }
curl -s -X POST "http://127.0.0.1:$MIROVOY_PORT/admin/api/v1/revoke" \
  -H "X-Admin-Key: $MIROVOY_ADMIN_KEY" -H 'Content-Type: application/json' \
  -d "{\"code\":\"$CODE\"}"; echo
REVOKE_EOF
cat > "$BIN/mirovoy-stats" << 'STATS_EOF'
#!/usr/bin/env bash
# mirovoy-stats   — nechta qurilma, sinov/pullik/tugagan
set -euo pipefail
set -a; . __DIR__/.env; set +a
curl -s "http://127.0.0.1:$MIROVOY_PORT/admin/api/v1/stats" -H "X-Admin-Key: $MIROVOY_ADMIN_KEY"; echo
STATS_EOF
cat > "$BIN/mirovoy-sync" << 'SYNC_EOF'
#!/usr/bin/env bash
# mirovoy-sync   — URL manbali playlist/EPG larni hozir yangilash (cron har 6 soatda chaqiradi)
set -euo pipefail
set -a; . __DIR__/.env; set +a
curl -s -m 600 -X POST "http://127.0.0.1:$MIROVOY_PORT/admin/api/v1/sync" -H "X-Admin-Key: $MIROVOY_ADMIN_KEY"; echo
SYNC_EOF
sed -i "s#__DIR__#$DIR#g" "$BIN/mirovoy-grant" "$BIN/mirovoy-revoke" "$BIN/mirovoy-stats" "$BIN/mirovoy-sync"
chmod +x "$BIN/mirovoy-grant" "$BIN/mirovoy-revoke" "$BIN/mirovoy-stats" "$BIN/mirovoy-sync"

if [ "$DRY" = "1" ]; then
  say "DRY rejim tugadi (systemd/nginx tegilmadi)"; exit 0
fi

say "6/7 Xizmat (systemd)"
if ss -ltn "( sport = :$PORT )" 2>/dev/null | grep -q LISTEN && ! systemctl is-active --quiet mirovoy-api; then
  echo "Port $PORT band. Boshqa port bilan qayta ishga tushiring: MIROVOY_PORT=8091 bash install_mirovoy.sh"; exit 1
fi
cat > /etc/systemd/system/mirovoy-api.service << UNIT_EOF
[Unit]
Description=Mirovoy API
After=network.target

[Service]
WorkingDirectory=$DIR
EnvironmentFile=$DIR/.env
ExecStart=$DIR/venv/bin/gunicorn -w 2 -b 127.0.0.1:$PORT wsgi:app
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT_EOF
echo "0 */6 * * * root $BIN/mirovoy-sync >/dev/null 2>&1" > /etc/cron.d/mirovoy-sync
chmod 644 /etc/cron.d/mirovoy-sync
systemctl daemon-reload
systemctl enable mirovoy-api >/dev/null 2>&1
systemctl restart mirovoy-api
sleep 2
systemctl is-active --quiet mirovoy-api || { journalctl -u mirovoy-api -n 30 --no-pager; echo "Xizmat ishga tushmadi"; exit 1; }

say "7/7 nginx"
mkdir -p /etc/nginx/snippets
cat > /etc/nginx/snippets/mirovoy_api.conf << NGX_EOF
location /api/v1/ {
    proxy_pass http://127.0.0.1:$PORT;
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_read_timeout 60s;
}
location /panel {
    client_max_body_size 250m;
    proxy_pass http://127.0.0.1:$PORT;
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_read_timeout 180s;
}
location /admin/api/v1/ { return 404; }
NGX_EOF

NGX_OK=0
if command -v nginx >/dev/null 2>&1; then
  BK="/root/mirovoy-nginx-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BK"
  CHANGED=$(DOMAIN="$DOMAIN" BK="$BK" python3 - << 'NGX_PY'
import glob, os, re, shutil
dom = re.escape(os.environ["DOMAIN"])
pat = re.compile(r"^(\s*server_name\s[^;]*(?<![\w.\-])(?:www\.)?" + dom + r"(?![\w.\-])[^;]*;)\s*$")
inc = "    include /etc/nginx/snippets/mirovoy_api.conf;"
changed = []
for path in glob.glob("/etc/nginx/sites-enabled/*") + glob.glob("/etc/nginx/conf.d/*.conf"):
    real = os.path.realpath(path)
    if not os.path.isfile(real):
        continue
    lines = open(real, encoding="utf-8", errors="replace").read().split("\n")
    out, touched = [], False
    for i, ln in enumerate(lines):
        out.append(ln)
        if pat.match(ln) and "mirovoy_api.conf" not in "\n".join(lines[i:i + 3]):
            out.append(inc)
            touched = True
    if touched:
        shutil.copy2(real, os.path.join(os.environ["BK"], os.path.basename(real)))
        open(real, "w", encoding="utf-8").write("\n".join(out))
        changed.append(real)
print(" ".join(changed))
NGX_PY
)
  if [ -z "$CHANGED" ] && grep -rqs "mirovoy_api.conf" /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null; then
    echo "nginx allaqachon ulangan"; NGX_OK=1
  elif [ -z "$CHANGED" ]; then
    warn "nginx da $DOMAIN uchun server_name topilmadi."
    echo "   Qo'lda: kerakli server { } ichiga shu qatorni qo'shing:"
    echo "   include /etc/nginx/snippets/mirovoy_api.conf;"
    echo "   so'ng:  nginx -t && systemctl reload nginx"
  elif nginx -t >/dev/null 2>&1; then
    systemctl reload nginx; NGX_OK=1; echo "nginx ulandi: $CHANGED (zaxira: $BK)"
  else
    warn "nginx -t xato berdi — o'zgarish qaytarildi"
    for f in $CHANGED; do cp -f "$BK/$(basename "$f")" "$f"; done
    nginx -t || true
  fi
else
  warn "nginx topilmadi — API faqat 127.0.0.1:$PORT da ishlayapti"
fi

say "Tekshiruv"
R=$(curl -s -X POST "http://127.0.0.1:$PORT/api/v1/register" -H 'Content-Type: application/json' \
  -d '{"device_id":"install-selftest-0001","platform":"selftest"}' || true)
if echo "$R" | grep -q access_token; then echo "API ishlayapti ✔"; else warn "API javobi: $R"; fi
if [ "$NGX_OK" = "1" ]; then
  C=$(curl -s -o /dev/null -w '%{http_code}' -X POST "https://$DOMAIN/api/v1/refresh" -H 'Content-Type: application/json' -d '{"device_token":"x"}' || true)
  [ "$C" = "401" ] && echo "https://$DOMAIN/api/v1 tashqaridan ochiladi ✔" || warn "Tashqaridan javob kodi: $C (kutilgan: 401)"
fi

PANEL_PW=$(grep '^MIROVOY_ADMIN_PASSWORD=' "$DIR/.env" | cut -d= -f2)
cat << DONE_EOF

================ TAYYOR ================
ADMIN PANEL:  https://$DOMAIN/panel/
Parol:        $PANEL_PW
(parolni o'zgartirish: nano $DIR/.env  ->  systemctl restart mirovoy-api)

Panelda: Kanallar / Kino / EPG ni fayl, matn yoki URL orqali joylaysiz,
sinovda ochiq guruhlarni belgilaysiz, qurilmalarga obuna berasiz.
URL qo'yilgan bo'lsa, har 6 soatda o'zi yangilanadi.

Buyruqlar (ixtiyoriy):  mirovoy-grant KOD 30 | mirovoy-revoke KOD | mirovoy-stats | mirovoy-sync
Jurnal:  journalctl -u mirovoy-api -f
========================================
DONE_EOF
