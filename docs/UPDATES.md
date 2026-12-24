# عهدة — التحديثات الداخلية والباتشات والتوقيع

## القرار العملي للتحميل العام

- كود عهدة في ريبو خاص: `badawy-cloud/ohda`.
- ملفات APK العامة في ريبو منفصل عام: `badawy-cloud/ohda-releases`، من غير كود مصدر.
- التطبيق لا يعتمد على رابط GitHub الخاص. بيانات الإصدار الموثوقة في Supabase
  `app_releases`، وفيها رابط APK العام وSHA-256 والحجم وملاحظات الإصدار.
- Cloudflare `/api/version` بديل لو Supabase تعذّر: يقرأ أحدث صف منشور من
  Supabase بالمفتاح العام، ولو فشل يرجع لقيم `cloudflare/wrangler.toml`.
- `DOWNLOAD_URL` الثابت في Cloudflare يشاور على:
  `https://github.com/badawy-cloud/ohda-releases/releases/latest/download/ohda.apk`

## التحديث الكامل داخل التطبيق

1. عند فتح التطبيق ومن «المزيد ← الإعدادات ← التحديثات والباتشات» يفحص أحدث
   إصدار منشور في Supabase، ثم Cloudflare كبديل.
2. المقارنة بـ`version + build_number`. لا يوجد downgrade.
3. التحديث اختياري افتراضيًا ويظهر مرة لكل بناء لو المستخدم اختار «بعدين».
4. التحديث إجباري لو `force_update=true` أو النسخة الحالية أقل من
   `min_version/min_build_number`. الشاشة الإجبارية تمنع الاستخدام لحد التحديث
   أو سحب الإجبار من السوبر أدمن.
5. ملاحظات الإصدار عربية ومصنفة: إضافة / تحديث / إصلاح / تحديث أمني.
6. التحميل داخل التطبيق مع تقدم وإلغاء. بعد التحميل يتحقق الحجم وSHA-256؛
   أي اختلاف يمسح الملف ويمنع التثبيت ويعرض السبب الحقيقي.
7. التثبيت يفتح مثبت أندرويد الرسمي عبر FileProvider. لو إذن
   `REQUEST_INSTALL_PACKAGES` غير مفعّل لعهدة، التطبيق يفتح إعدادات أندرويد
   ويطلب تفعيله ثم الرجوع والضغط على تثبيت.

## إدارة الإصدارات

السوبر أدمن يدير `app_releases` من لوحة التحكم:

- إضافة/تعديل/نشر/إلغاء نشر/حذف إصدار.
- version/build، أقل نسخة مدعومة، إجباري أو اختياري.
- رابط APK العام، SHA-256، الحجم، وملاحظات مصنفة.
- RLS: قراءة عامة للمنشور فقط؛ كتابة للسوبر أدمن فقط؛ كل كتابة لها audit.
- قاعدة البيانات ترفض نشر رابط من ريبو الكود الخاص.

Workflow الإصدار يكتب الصف تلقائيًا بعد نشر APK العام لو سر
`OHDA_RELEASES_TOKEN` موجود. في v0.3.0 السر ده لسه ما كانش موجود، فالنشر العام
اتعمل بworkflow تجهيز داخل ريبو `ohda-releases` نفسه: أجزاء APK اترفعت مؤقتًا
تحت `incoming/parts/`، والworkflow جمّعها وتحقق من SHA-256 ونشر Release العام
ثم شال `incoming/` من `main`. الأجزاء لسه في تاريخ Git العام لأنها نسخة APK
العامة نفسها؛ الطريقة المفضلة بعد كده هي `OHDA_RELEASES_TOKEN` عشان ما نكررش
التجهيز ده. لو النشر العام اليدوي حصل برا workflow، شغّل workflow
**Publish release metadata** بنفس version/build/url/sha256/size.

## Shorebird patches

- الحزمة: `shorebird_code_push`.
- `shorebird.yaml` فيه `auto_update: false` عشان التطبيق يتحكم في الفحص والتحميل.
- عند فتح التطبيق: فحص الباتش، تحميله لو موجود، ثم إشعار/زر إعادة فتح لتطبيقه.
- الإعدادات تعرض الباتش الشغال والباتش الجاي وحالة الفحص والخطأ الحقيقي.
- عند tag: لو Shorebird مهيأ، workflow يبني
  `shorebird release android --artifact apk`.
- عند push على `main`: workflow الباتش يشتغل تلقائيًا لو التعديل Dart فقط في
  `lib/` وإصدار `pubspec.yaml` مطابق لأحدث tag.
- تغيير `android/` أو `ios/` أو `assets/` أو `pubspec.yaml` أو `pubspec.lock`
  أو `shorebird.yaml` يمنع الباتش؛ ده يحتاج إصدار كامل. الحارس في
  `tool/check_patchable.py` وله اختبارات.

### ما ينقص لتفعيل Shorebird فعليًا

الكود والworkflows جاهزين، لكن لا يمكن اختراع `app_id`:

1. إنشاء/دخول حساب Shorebird وتشغيل `shorebird init` لعهدة أو إنشاء التطبيق من الكونسول.
2. وضع `app_id` الحقيقي في `shorebird.yaml` أو متغير GitHub `SHOREBIRD_APP_ID`.
   الـ`app_id` ليس سرًا.
3. إنشاء مفتاح CI وحفظه في GitHub Secret باسم `SHOREBIRD_TOKEN` فقط.
4. أول إصدار بعد كده لازم يتبني بـShorebird release؛ النسخ المبنية بـFlutter
   العادي لا تستقبل باتشات، والتطبيق يقول كده صراحة في الإعدادات.

## توقيع الإنتاج

- الإصدارات الموسومة لا تُبنى بمفتاح debug؛ workflow يفشل لو أسرار التوقيع ناقصة.
- أسرار GitHub المطلوبة:
  - `ANDROID_KEYSTORE_BASE64`
  - `ANDROID_KEYSTORE_PASSWORD`
  - `ANDROID_KEY_ALIAS`
  - `ANDROID_KEY_PASSWORD`
- المفتاح وكلمات السر لا يدخلوا الريبو ولا الوثائق ولا سجل التدقيق.
- `android/key.properties` يتولد داخل CI فقط ومتجاهل في Git.
- بصمة شهادة توقيع الإنتاج الحالية SHA-256:
  `10:9F:E3:BF:DF:C7:D5:CE:3F:48:F8:50:54:3A:27:B0:3A:C6:81:EE:23:CD:88:48:21:35:F8:D1:04:EB:D2:70`
- النسخ القديمة الموقعة debug لا تتحدث فوقها نسخة الإنتاج؛ أندرويد يرفض تغيير
  مفتاح التوقيع. الحل مرة واحدة: إلغاء تثبيت نسخة debug ثم تثبيت نسخة الإنتاج.
  بعد كده كل التحديثات بنفس المفتاح تتثبت فوق بعضها والبيانات تفضل.

## أسرار/متغيرات GitHub

| الاسم | النوع | الغرض |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64` | Secret | مفتاح الإنتاج |
| `ANDROID_KEYSTORE_PASSWORD` | Secret | باسورد مخزن المفاتيح |
| `ANDROID_KEY_ALIAS` | Secret | اسم المفتاح |
| `ANDROID_KEY_PASSWORD` | Secret | باسورد المفتاح |
| `SHOREBIRD_TOKEN` | Secret | Shorebird release/patch |
| `SHOREBIRD_APP_ID` | Variable اختياري | بديل تثبيت app_id في shorebird.yaml |
| `OHDA_RELEASES_TOKEN` | Secret | نشر APK في ريبو ohda-releases العام |
| `SUPABASE_ACCESS_TOKEN` | Secret | migrations ونشر بيانات app_releases |

## حدود صريحة

- لا يوجد تثبيت صامت؛ أندرويد لازم يعرض المثبت والمستخدم يوافق.
- الباتش لا يغيّر رقم الإصدار ولا يصلح تغيير native/assets/dependencies.
- لو بيانات الإصدار ناقصة SHA-256 أو رابط HTTPS عام، التطبيق يعرض المشكلة
  ويرفض التثبيت بدل ما يثبّت ملف غير موثّق.
