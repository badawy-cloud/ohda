# عهدة — Cloudflare Worker

صفحة هبوط عربية بسيطة للتطبيق + نقطتين JSON. من غير مكتبات خارجية ومن غير أسرار.

## المسارات

| المسار         | الوصف                                                              |
| -------------- | ------------------------------------------------------------------ |
| `/`            | صفحة عربية RTL فيها اسم «عهدة» وزرار تحميل (لو الرابط متظبط)      |
| `/health`      | `{"status":"ok","service":"ohda","version":"1.0.0","time":"..."}`  |
| `/api/version` | `{"app":"عهدة","version":"1.0.0","download_url": "..." أو null}` |

## التشغيل والنشر

```bash
cd cloudflare
npm install
npm run dev      # تجربة محلية
npm run deploy   # نشر على Cloudflare (يحتاج تسجيل دخول wrangler مرة واحدة)
```

## رابط التحميل

حط رابط صفحة GitHub Releases في `wrangler.toml` تحت `[vars]`:

```toml
DOWNLOAD_URL = "https://github.com/<owner>/<repo>/releases/latest"
```

أو من لوحة Cloudflare: Workers → ohda → Settings → Variables.
لو الرابط فاضي، زرار التحميل بيختفي و`/api/version` بيرجع `download_url: null`.
