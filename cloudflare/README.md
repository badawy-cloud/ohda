# عهدة — Cloudflare Worker

صفحة هبوط عربية + `/health` + `/api/version` كبديل لفحص التحديثات داخل التطبيق.

## المسارات

| المسار | الوصف |
|---|---|
| `/` | صفحة عربية RTL فيها زرار تحميل APK العام |
| `/health` | حالة الخدمة وإصدار التطبيق |
| `/api/version` | أحدث إصدار منشور: version/build/min/force/download_url/sha256/size/release_notes |

`/api/version` يقرأ أولًا أحدث صف منشور من Supabase `app_releases` بالمفتاح العام
`anon` (RLS يسمح بالمنشور فقط). لو Supabase ما ردش، يرجع لقيم `wrangler.toml`.
لا يوجد `service_role` أو أي سر في الوركر.

## رابط التحميل العام

الكود في ريبو خاص `badawy-cloud/ohda`، وملفات APK العامة في ريبو منفصل
`badawy-cloud/ohda-releases` من غير كود مصدر:

```toml
DOWNLOAD_URL = "https://github.com/badawy-cloud/ohda-releases/releases/latest/download/ohda.apk"
```

التطبيق نفسه يفضّل بيانات Supabase، وCloudflare بديل لو Supabase تعذّر.
لا يتم تثبيت APK من غير SHA-256 صحيح في بيانات الإصدار.

## التشغيل والنشر

```bash
cd cloudflare
npm install
npm run dev
npm run deploy
```

الريبو متصل بـCloudflare Git وroot هو `/cloudflare`، فأي push يمس
`cloudflare/**` ينشر تلقائيًا.
