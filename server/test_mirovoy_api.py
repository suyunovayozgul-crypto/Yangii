import os, tempfile, time, unittest

tmp = tempfile.mkdtemp()
LIVE = os.path.join(tmp, "live.m3u8")
VOD = os.path.join(tmp, "vod.m3u8")
open(LIVE, "w", encoding="utf-8").write(
    '#EXTM3U\n'
    '#EXTINF:-1 tvg-id="a" group-title="Ochiq",Kanal A\nhttp://s/a.m3u8?t={TOKEN}\n'
    '#EXTINF:-1 tvg-id="b" group-title="VIP",Kanal B\nhttp://s/b.m3u8\n'
    '#EXTINF:-1,Kanal C\n#EXTGRP:Ochiq\nhttp://s/c.m3u8\n')
open(VOD, "w", encoding="utf-8").write(
    '#EXTM3U\n#EXTINF:-1 group-title="Kino",Film 1\nhttp://s/f1.mp4\n')
os.environ.update(
    MIROVOY_SECRET="x" * 32, MIROVOY_ADMIN_KEY="a" * 20, MIROVOY_DB=os.path.join(tmp, "t.db"),
    MIROVOY_LIVE_MASTER=LIVE, MIROVOY_VOD_MASTER=VOD, MIROVOY_FREE_GROUPS="Ochiq",
    MIROVOY_FREE_VOD_GROUPS="", MIROVOY_REG_PER_IP_DAY="50", MIROVOY_EPG_URL="http://e/epg.xml.gz")

from flask import Flask
import mirovoy_api as m

app = Flask(__name__)
m.init_app(app)
c = app.test_client()
H = lambda t: {"Authorization": "Bearer " + t}
ADM = {"X-Admin-Key": "a" * 20}


class T(unittest.TestCase):
    def reg(self, dev="device-0001"):
        r = c.post("/api/v1/register", json={"device_id": dev, "platform": "tv"})
        return r, r.get_json()

    def test_flow(self):
        r, j = self.reg("device-flow-1")
        self.assertEqual(r.status_code, 200)
        self.assertEqual(j["tariff"], "trial")
        self.assertEqual(len(j["device_code"]), 6)
        self.assertEqual(j["urls"]["epg"], "http://e/epg.xml.gz")
        # trial: faqat ochiq guruh, {TOKEN} almashtirilgan
        p = c.get("/api/v1/live.m3u8", headers=H(j["access_token"]))
        body = p.get_data(as_text=True)
        self.assertIn("Kanal A", body); self.assertIn("Kanal C", body)
        self.assertNotIn("Kanal B", body)
        self.assertIn("t=" + j["access_token"], body)
        # ETag -> 304
        r2 = c.get("/api/v1/live.m3u8", headers={**H(j["access_token"]), "If-None-Match": p.headers["ETag"]})
        self.assertEqual(r2.status_code, 304)
        # sinovda VOD: filtr bo'sh -> hammasi (None) ; ruxsat berilgan
        self.assertEqual(c.get("/api/v1/vod.m3u8", headers=H(j["access_token"])).status_code, 200)
        # refresh
        rf = c.post("/api/v1/refresh", json={"device_token": j["device_token"]})
        self.assertEqual(rf.status_code, 200)
        self.assertEqual(rf.get_json()["device_code"], j["device_code"])
        # noto'g'ri token
        self.assertEqual(c.get("/api/v1/live.m3u8", headers=H("bad.token")).status_code, 401)
        self.assertEqual(c.post("/api/v1/refresh", json={"device_token": "nope"}).status_code, 401)
        # admin: grant -> pullik, hamma guruh
        self.assertEqual(c.post("/admin/api/v1/grant", json={"code": j["device_code"], "days": 30}).status_code, 403)
        g = c.post("/admin/api/v1/grant", headers=ADM, json={"code": j["device_code"].lower(), "days": 30})
        self.assertEqual(g.status_code, 200)
        full = c.get("/api/v1/live.m3u8", headers=H(j["access_token"])).get_data(as_text=True)
        self.assertIn("Kanal B", full)
        self.assertEqual(c.post("/api/v1/refresh", json={"device_token": j["device_token"]}).get_json()["tariff"], "paid")
        # revoke -> 403 blocked
        c.post("/admin/api/v1/revoke", headers=ADM, json={"code": j["device_code"]})
        self.assertEqual(c.get("/api/v1/live.m3u8", headers=H(j["access_token"])).status_code, 403)

    def test_reinstall_keeps_tariff_rotates_token(self):
        _, a = self.reg("device-reinst-1")
        _, b = self.reg("device-reinst-1")
        self.assertEqual(a["device_code"], b["device_code"])
        self.assertNotEqual(a["device_token"], b["device_token"])
        self.assertEqual(c.post("/api/v1/refresh", json={"device_token": a["device_token"]}).status_code, 401)

    def test_expired_and_expired_access(self):
        _, j = self.reg("device-exp-0001")
        with m._conn() as cx:
            cx.execute("UPDATE devices SET trial_until=? WHERE code=?", (int(time.time()) - 5, j["device_code"]))
        r = c.get("/api/v1/live.m3u8", headers=H(j["access_token"]))
        self.assertEqual(r.status_code, 403)
        self.assertEqual(r.get_json()["error"], "expired")
        old, _ = m.make_access(1, now=int(time.time()) - 3 * 86400)
        self.assertIsNone(m.parse_access(old))

    def test_rate_limit_and_bad_input(self):
        self.assertEqual(c.post("/api/v1/register", json={"device_id": "x"}).status_code, 400)
        with m._conn() as cx:
            cx.execute("DELETE FROM reg_log")
        os.environ["MIROVOY_REG_PER_IP_DAY"] = "3"
        try:
            codes = [c.post("/api/v1/register", json={"device_id": f"rate-dev-{i:04d}"}).status_code for i in range(5)]
        finally:
            os.environ["MIROVOY_REG_PER_IP_DAY"] = "50"
            with m._conn() as cx:
                cx.execute("DELETE FROM reg_log")
        self.assertEqual(codes, [200, 200, 200, 429, 429])

if __name__ == "__main__":
    unittest.main(verbosity=2)
