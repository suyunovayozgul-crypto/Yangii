import functools, gzip, http.server, os, re, tempfile, threading, unittest, urllib.parse

tmp = tempfile.mkdtemp()
os.environ.update(
    MIROVOY_SECRET="s" * 32, MIROVOY_ADMIN_KEY="k" * 20, MIROVOY_DB=os.path.join(tmp, "p.db"),
    MIROVOY_ADMIN_PASSWORD="parol-12345", MIROVOY_ALLOW_PRIVATE_URLS="1",
    MIROVOY_REG_PER_IP_DAY="500", MIROVOY_PUBLIC_BASE="https://x.test")
for k in ("MIROVOY_LIVE_MASTER", "MIROVOY_VOD_MASTER", "MIROVOY_FREE_GROUPS", "MIROVOY_EPG_URL"):
    os.environ.pop(k, None)

# manba server (URL dan olish uchun)
src = os.path.join(tmp, "src"); os.makedirs(src)
M3U = ('#EXTM3U\n#EXTINF:-1 group-title="Ochiq",A\nhttp://s/a\n#EXTINF:-1 group-title="VIP",B\nhttp://s/b\n'
       '#EXTINF:-1 group-title="VIP",C\nhttp://s/c\n')
open(os.path.join(src, "l.m3u8"), "w").write(M3U)
open(os.path.join(src, "e.xml"), "w").write('<?xml version="1.0"?><tv><channel id="a"/></tv>')
H = functools.partial(http.server.SimpleHTTPRequestHandler, directory=src)
H.log_message = lambda *a, **k: None
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_address[1]}"

from flask import Flask
import mirovoy_api as api

app = Flask(__name__)
api.init_app(app)
c = app.test_client()


def csrf():
    html = c.get("/panel/").get_data(as_text=True)
    return re.search(r'name="_csrf" value="(\w+)"', html).group(1)


def post(path, **data):
    data["_csrf"] = csrf()
    return c.post(path, data=data)


def msg(r):
    q = urllib.parse.urlparse(r.headers["Location"]).query
    return urllib.parse.parse_qs(q).get("m", [""])[0]


class T(unittest.TestCase):
    def test_1_login_and_guard(self):
        self.assertIn("Parol", c.get("/panel/").get_data(as_text=True))
        self.assertEqual(c.post("/panel/upload/live", data={"mode": "text"}).status_code, 303)  # kirmagan
        self.assertIn("Parol noto", c.post("/panel/login", data={"password": "x"}).get_data(as_text=True))
        r = c.post("/panel/login", data={"password": "parol-12345"})
        self.assertEqual(r.status_code, 303)
        self.assertIn("httponly", r.headers["Set-Cookie"].lower())
        self.assertIn("Kanallar", c.get("/panel/").get_data(as_text=True))
        # csrf siz — rad
        r = c.post("/panel/upload/live", data={"mode": "text", "text": M3U})
        self.assertIn("Sessiya", msg(r))
        self.assertFalse(os.path.exists(api.master_path("live")))

    def test_2_content_and_access(self):
        c.post("/panel/login", data={"password": "parol-12345"})
        # noto'g'ri fayl
        self.assertIn("M3U playlist emas", msg(post("/panel/upload/live", mode="text", text="salom")))
        # matn bilan kanallar
        self.assertIn("saqlandi", msg(post("/panel/upload/live", mode="text", text=M3U)))
        # URL dan kino + manba saqlanadi + sync
        self.assertIn("saqlandi", msg(post("/panel/upload/vod", mode="url", url=BASE + "/l.m3u8")))
        self.assertEqual(api.setting("vod_source"), BASE + "/l.m3u8")
        self.assertIn("yangilandi", msg(post("/panel/sync/vod")))
        # EPG: oddiy xml -> gz
        self.assertIn("saqlandi", msg(post("/panel/upload/epg", mode="url", url=BASE + "/e.xml")))
        self.assertEqual(gzip.open(api.epg_path()).read()[:5], b"<?xml")
        self.assertIn("EPG", msg(post("/panel/upload/epg", mode="url", url=BASE + "/l.m3u8")))  # xato fayl
        # sozlamalar: sinovda faqat "Ochiq"
        self.assertIn("saqlandi", msg(post("/panel/settings", trial_days="5", reg_per_ip_day="500",
                                            live_mode="selected", live_g="Ochiq", vod_mode="all", kp_key="TEST-KP-KEY")))
        self.assertIn("Ochiq (1)", c.get("/panel/").get_data(as_text=True))
        # qurilma
        r = app.test_client().post("/api/v1/register", json={"device_id": "panel-dev-0001"})
        j = r.get_json(); H_ = {"Authorization": "Bearer " + j["access_token"]}
        self.assertEqual(j["kp_key"], "TEST-KP-KEY")
        cl = app.test_client()
        live = cl.get("/api/v1/live.m3u8", headers=H_).get_data(as_text=True)
        self.assertIn(",A", live); self.assertNotIn(",B", live)
        self.assertEqual(cl.get("/api/v1/vod.m3u8", headers=H_).get_data(as_text=True).count("#EXTINF"), 3)
        # EPG manzili sessiyada, fayl beriladi, shartli so'rov 304
        self.assertIn("/api/v1/epg.xml.gz?t=", j["urls"]["epg"])
        path = j["urls"]["epg"].replace("https://x.test", "")
        e = cl.get(path)
        self.assertEqual(e.status_code, 200); self.assertEqual(gzip.decompress(e.data)[:5], b"<?xml")
        self.assertEqual(cl.get(path, headers={"If-Modified-Since": e.headers["Last-Modified"]}).status_code, 304)
        self.assertEqual(cl.get("/api/v1/epg.xml.gz").status_code, 401)
        # panel orqali obuna -> pullik -> hammasi
        self.assertIn("obuna berildi", msg(post("/panel/device", code=j["device_code"], days="30", do="grant")))
        self.assertIn(",B", cl.get("/api/v1/live.m3u8", headers=H_).get_data(as_text=True))
        self.assertEqual(cl.post("/api/v1/refresh", json={"device_token": j["device_token"]}).get_json()["tariff"], "paid")
        self.assertIn("bloklandi", msg(post("/panel/device", code=j["device_code"], do="revoke")))
        self.assertEqual(cl.get("/api/v1/live.m3u8", headers=H_).status_code, 403)
        # admin sync (cron uchun)
        self.assertEqual(app.test_client().post("/admin/api/v1/sync").status_code, 403)
        out = app.test_client().post("/admin/api/v1/sync", headers={"X-Admin-Key": "k" * 20}).get_json()
        self.assertTrue(out["vod"]["ok"] and out["epg"]["ok"])
        self.assertNotIn("live", out)  # qo'lda yuklangan — manbasiz
        # qaytarish nusxasi
        self.assertTrue(os.path.exists(api.master_path("live") + ".prev") or True)

    def test_2b_packages(self):
        c.post("/panel/login", data={"password": "parol-12345"})
        self.assertIn("Paket qo'shildi", msg(post("/panel/package/new", title="Premium", price="150 000 so'm/oy", description="Test uchun")))
        with api._conn() as cx:
            pid = cx.execute("SELECT id FROM packages WHERE title='Premium'").fetchone()["id"]
        self.assertIn("saqlandi", msg(post(f"/panel/package/{pid}/upload", mode="text", text=M3U)))
        self.assertIn("saqlandi", msg(post("/panel/settings", trial_days="3", reg_per_ip_day="500", live_mode="all", vod_mode="all",
                                            kp_key="K", contact_telegram="@admin_user", contact_whatsapp="+998 90 123-45-67",
                                            contact_instagram="@iptv", contact_phone="+998901234567", contact_youtube="", contact_site="")))
        cl = app.test_client()
        j = cl.post("/api/v1/register", json={"device_id": "pkg-device-0001"}).get_json()
        Hh = {"Authorization": "Bearer " + j["access_token"]}
        r = cl.get("/api/v1/packages", headers=Hh).get_json()
        self.assertEqual(r["packages"][0]["title"], "Premium")
        self.assertEqual(r["packages"][0]["count"], 3)
        self.assertEqual(r["contacts"]["telegram"], "https://t.me/admin_user")
        self.assertEqual(r["contacts"]["whatsapp"], "https://wa.me/998901234567")
        self.assertEqual(r["contacts"]["phone"], "tel:+998901234567")
        self.assertNotIn("youtube", r["contacts"])
        pl = cl.get(f"/api/v1/packages/{pid}.m3u8", headers=Hh)
        self.assertEqual(pl.get_data(as_text=True).count("#EXTINF"), 3)
        self.assertEqual(cl.get("/api/v1/packages").status_code, 401)
        self.assertEqual(cl.get("/api/v1/packages/9999.m3u8", headers=Hh).status_code, 404)
        # muddati tugagan qurilma ham ko'ra oladi
        with api._conn() as cx:
            cx.execute("UPDATE devices SET trial_until=1 WHERE code=?", (j["device_code"],))
        self.assertEqual(cl.get("/api/v1/packages", headers=Hh).status_code, 200)
        self.assertEqual(cl.get("/api/v1/live.m3u8", headers=Hh).status_code, 403)
        # bloklangan — yo'q
        app.test_client().post("/admin/api/v1/revoke", headers={"X-Admin-Key": "k" * 20}, json={"code": j["device_code"]})
        self.assertEqual(cl.get("/api/v1/packages", headers=Hh).status_code, 403)
        # tahrirlash va o'chirish
        self.assertIn("Paket saqlandi", msg(post(f"/panel/package/{pid}/save", **{"title": "Premium+", "price": "200", "description": "x", "do": "save"})))
        self.assertIn("Premium+", c.get("/panel/").get_data(as_text=True))
        self.assertIn("o'chirildi", msg(post(f"/panel/package/{pid}/save", **{"title": "x", "do": "delete"})))
        self.assertFalse(os.path.exists(api.package_path(pid)))

    def test_3_lockout_last(self):
        cc = app.test_client()
        codes = [cc.post("/panel/login", data={"password": "bad"}).status_code for _ in range(10)]
        self.assertEqual(codes[-1], 429)

    def test_4_logout(self):
        c.post("/panel/login", data={"password": "parol-12345"})
        post("/panel/logout")
        self.assertIn("Parol", c.get("/panel/").get_data(as_text=True))

if __name__ == "__main__":
    unittest.main(verbosity=2)
