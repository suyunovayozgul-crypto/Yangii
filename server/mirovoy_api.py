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
