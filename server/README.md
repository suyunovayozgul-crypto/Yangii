# Mirovoy API — serverga o'rnatish

Ilova o'zi ro'yxatdan o'tadi, token oladi va bitta umumiy playlist + bitta kino playlistni shu API dan oladi.

## 1. Fayllar
- `mirovoy_api.py` — butun API (Flask blueprint, SQLite). Qo'shimcha kutubxona kerak emas (faqat Flask).
- `test_mirovoy_api.py` — sinov (`python3 -m unittest test_mirovoy_api`).

## 2. Master fayllar (MUHIM)
Ikkita fayl tayyorlang va **veb-papkadan tashqarida** saqlang (nginx ularni to'g'ridan-to'g'ri bermasin):
- `/srv/mirovoy/live_master.m3u8` — barcha jonli kanallaringiz
- `/srv/mirovoy/vod_master.m3u8` — kinolar

Server har so'rovda ularni token turiga qarab filtrlaydi. Oqim manzillarida `{TOKEN}` yozsangiz,
server uni so'rovchining kirish tokeni bilan almashtiradi (nginx/token_server tekshirishi uchun).

## 3. Muhit o'zgaruvchilari
| Nomi | Izoh |
|---|---|
| `MIROVOY_SECRET` | majburiy, 16+ belgi tasodifiy qator (kirish tokenlarini imzolaydi) |
| `MIROVOY_ADMIN_KEY` | majburiy, 16+ belgi (bot/admin uchun) |
| `MIROVOY_DB` | SQLite fayl yo'li, masalan `/srv/mirovoy/api.db` |
| `MIROVOY_LIVE_MASTER`, `MIROVOY_VOD_MASTER` | yuqoridagi fayllar |
| `MIROVOY_EPG_URL` | EPG manzili (ilovaga beriladi) |
| `MIROVOY_PUBLIC_BASE` | `https://mirovoytv.uz` |
| `MIROVOY_TRIAL_DAYS` | sinov kunlari (standart 3) |
| `MIROVOY_FREE_GROUPS` | sinovda ochiq kanal guruhlari, vergul bilan: `Узбекистан,Новости`. **Bo'sh qoldirsangiz sinovda hammasi ochiq bo'ladi** |
| `MIROVOY_FREE_VOD_GROUPS` | sinovda ochiq kino guruhlari (bo'sh = hammasi) |
| `MIROVOY_REG_PER_IP_DAY` | bir IP dan kuniga yangi qurilma limiti (standart 10) |
| `MIROVOY_TRUST_PROXY=1` | nginx orqasida bo'lsa (X-Forwarded-For) |

## 4. Ishga tushirish
Mavjud Flask ilovangizga: `import mirovoy_api; mirovoy_api.init_app(app)`.
Yoki alohida: `gunicorn -b 127.0.0.1:8090 run_example:app` va nginx da:
```
location /api/v1/        { proxy_pass http://127.0.0.1:8090; proxy_set_header X-Forwarded-For $remote_addr; }
location /admin/api/v1/  { allow 127.0.0.1; deny all; proxy_pass http://127.0.0.1:8090; }
```

## 5. To'lovdan keyin obuna berish (bot yoki admin)
Foydalanuvchi ilovadagi 6 belgili kodni botga yuboradi. Siz (yoki bot) chaqiradi:
```python
import requests
requests.post("http://127.0.0.1:8090/admin/api/v1/grant",
              headers={"X-Admin-Key": ADMIN_KEY},
              json={"code": "K7M2QX", "days": 30}, timeout=10)
```
Boshqa: `POST /admin/api/v1/revoke {"code": ...}`, `GET /admin/api/v1/stats`.

## 6. Ilova tomoni
`MirovoyConfig.API_BASE` (MirovoyAuth.kt) — faqat shu bitta manzil kodda qoladi.
