# Mirovoy server — o'rnatish (bitta skript)

1. Termius → serveringiz → **SFTP** orqali `install_mirovoy.sh` ni `/root` ga tashlang.
2. Terminalda:  `bash /root/install_mirovoy.sh`
3. Skript oxirida **panel manzili va parolini** chiqaradi: `https://mirovoytv.uz/panel/`

Skript o'zi: Python muhiti, xizmat (systemd), nginx ulanishi (xato bo'lsa orqaga qaytaradi),
har 6 soatda URL manbalarni yangilash (cron). Qayta ishga tushirsangiz ham parollar o'zgarmaydi.

## Panelda
- **Kanallar / Kino / EPG** — URL dan olish (avtomatik yangilanadi), fayl yuklash yoki matn qo'yish.
- **Sozlamalar** — sinov kunlari, sinov tokeniga ochiq guruhlar (belgilab tanlanadi).
- **Qurilmalar** — kod bo'yicha qidirish, obuna berish, bloklash.

## Buyruqlar (ixtiyoriy)
`mirovoy-grant KOD 30` · `mirovoy-revoke KOD` · `mirovoy-stats` · `mirovoy-sync`

## Fayllar
`mirovoy_api.py` (API), `mirovoy_panel.py` (veb panel), `test_*.py` (sinovlar).
Parol va kalitlar: `/opt/mirovoy-api/.env`.

## Muhim
- Fayllar `/opt/mirovoy-api/data/` da, veb-papkadan tashqarida. Eski ochiq playlist havolalarini (`mirovoytv.uz/playlists/...`) yopib qo'ying, aks holda token aylanib o'tiladi.
- Oqim manzillarida `{TOKEN}` yozsangiz, server uni har so'rovchining tokeni bilan almashtiradi.
