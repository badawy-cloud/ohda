# عهدة

تطبيق Flutter عربي (RTL) يربط **المورد** بـ**المندوب** بدل كراسة السجلات:

- المورد ينشئ نشاطه ومنتجاته ويدعو المندوبين بكود دعوة.
- المورد يحمّل عربية المندوب بأنواع وكميات، والتحميل يظهر عند المندوب.
- المندوب يؤكد الاستلام، فتدخل البضاعة في عهدته (المعلّقة لا تُحسب).
- المندوب يسجل البيع (نقدي/آجل)، مرتجع العميل، المرتجع للمورد، التالف، وتحصيل الديون.
- رصيد العربية يتحسب لحظيًا للطرفين، والبيع فوق المتاح ممنوع.
- إقفال يومية: محمّل، مباع، مرتجع، باقي، نقدي، آجل، تحصيل — والمورد يعتمد أو يرجّع بملاحظة.
- سجل حركات لا يُحذف؛ الإلغاء بحركة عكسية ظاهرة.
- الدخول بـGoogle أو الإيميل والباسورد فقط.
- تحديثات داخلية: فحص عند الفتح ومن الإعدادات، تحديث اختياري/إجباري، تحميل APK مع تقدم وإلغاء، تحقق SHA-256، ثم مثبت أندرويد.
- باتشات Shorebird لتعديلات Dart فقط، مع حالة الباتش وإعادة فتح التطبيق لتطبيقه.
- دون اتصال: الحركات (بيع/مرتجع/تحصيل) تُحفظ محليًا في طابور وتتزامن عند رجوع النت، مع عدّاد ظاهر. التحميلات والإقفال تحتاج اتصالًا في هذه النسخة.

## التشغيل محليًا

```bash
flutter pub get
flutter run
```

للربط الحقيقي بـSupabase:

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR-ANON-KEY
```

> مفتاح `anon` عام وآمن للعميل مع RLS. لا تضع `service_role` في التطبيق أو الريبو أبدًا.

## إنشاء Supabase

1. اعمل مشروع جديد على [supabase.com](https://supabase.com) (الخطة المجانية تكفي للبداية).
2. من **SQL Editor** الصق محتوى `supabase/ohda-all.sql` وشغّله مرة واحدة، أو شغّل workflow **Apply Supabase migration**. الملفات idempotent ودايمًا بترتيب أسمائها.
3. من **Authentication → Providers** فعّل **Email** و**Google**.
   - في Google Cloud اعمل OAuth Web client، وحط Authorized redirect URI:
     `https://eobjjkjxxkgsjmankesz.supabase.co/auth/v1/callback`
   - في Supabase → Authentication → URL Configuration ضيف Redirect URLs:
     `ohda://login-callback`
     و`https://eobjjkjxxkgsjmankesz.supabase.co/auth/v1/callback`
   - Client ID/Secret يتحطوا في Supabase بس، مش في التطبيق أو الريبو.
4. من **Project Settings → API** خد `Project URL` و`anon public key`.
5. حطهم في أسرار GitHub (تحت) أو مرّرهم بـ`--dart-define` محليًا.

الجداول: `profiles`, `businesses`, `business_members`, `products`, `loads`, `load_items`,
`movements`, `day_closings`, `app_releases` — كلها بـRLS حسب النشاط والدور، وRealtime مفعّل للجداول الأساسية.
`app_releases` قراءته العامة للمنشور فقط، وكتابته للسوبر أدمن فقط.

## أسرار GitHub

في الريبو: **Settings → Secrets and variables → Actions** ضيف:

| السر | القيمة |
|---|---|
| `SUPABASE_URL` | رابط مشروع Supabase (اختياري، فيه افتراضي عام) |
| `SUPABASE_ANON_KEY` | مفتاح anon العام (اختياري، فيه افتراضي عام) |
| `SUPABASE_ACCESS_TOKEN` | تطبيق migrations ونشر بيانات الإصدار في Supabase |
| `ANDROID_KEYSTORE_BASE64` | مفتاح توقيع الإنتاج بصيغة base64 |
| `ANDROID_KEYSTORE_PASSWORD` | باسورد مخزن المفاتيح |
| `ANDROID_KEY_ALIAS` | اسم مفتاح التوقيع |
| `ANDROID_KEY_PASSWORD` | باسورد مفتاح التوقيع |
| `SHOREBIRD_TOKEN` | مفتاح Shorebird CI للريليز والباتش |
| `OHDA_RELEASES_TOKEN` | توكن بصلاحية contents:write على ريبو `ohda-releases` العام فقط |
| `CLOUDFLARE_API_TOKEN` | (اختياري) توكن Cloudflare لنشر الوركر |
| `CLOUDFLARE_ACCOUNT_ID` | (اختياري) رقم حساب Cloudflare |

متغير GitHub اختياري: `SHOREBIRD_APP_ID` لو مش عاوز تثبّت `app_id` الحقيقي في
`shorebird.yaml`. الـ`app_id` نفسه مش سر، لكن `SHOREBIRD_TOKEN` سر ولا يدخل الكود.

رابط Supabase والمفتاح العام مضبوطين افتراضيًا في التطبيق، وأسرار GitHub تقدر تتجاوزهم.
ومن غير أسرار Cloudflare خطوة نشر الوركر تتخطى نفسها من غير ما تكسر البناء.

## بناء APK

- تلقائيًا: كل push على `main` يشغّل GitHub Actions (analyze + test + بناء APK موقّع ورفعه كـartifact).
- إصدار رسمي: اعمل tag مثل `v0.3.0` وادفعه. لو Shorebird مهيأ، البناء يكون
  `shorebird release android --artifact apk`؛ غير كده Flutter build موقّع بتوقيع الإنتاج.
- الكود في ريبو خاص، وAPK العام يتنشر في `badawy-cloud/ohda-releases`.
  الطريقة التلقائية المفضلة بسر `OHDA_RELEASES_TOKEN`؛ وv0.3.0 اتنشر بworkflow
  تجهيز داخل ريبو الإصدارات العام لحد ما السر يتوفر. بعد النشر العام، بيانات
  الإصدار وSHA-256 بتتكتب في Supabase `app_releases` عشان التحديث الداخلي يشتغل.
- أي push على `main` فيه تعديل Dart فقط في `lib/` يشغّل Shorebird patch تلقائيًا
  لو الإصدار الحالي موسوم وShorebird مهيأ. تغيير native/assets/dependencies
  يمنع الباتش ويحتاج إصدار كامل.
- محليًا:

```bash
flutter build apk --release \
  --dart-define=SUPABASE_URL=... \
  --dart-define=SUPABASE_ANON_KEY=...
# الناتج: build/app/outputs/flutter-apk/app-release.apk
```

> الإصدارات الموسومة لازم تتوقّع بمفتاح الإنتاج من أسرار GitHub، والبناء يفشل لو الأسرار ناقصة.
> أول نسخة إنتاج بعد نسخ debug القديمة ممكن تحتاج إلغاء تثبيت القديمة لأن أندرويد لا يقبل تغيير مفتاح التوقيع فوق نفس التطبيق.

## Cloudflare Worker

في `cloudflare/`: صفحة تحميل عربية + `/health` + `/api/version`، من غير أسرار في الكود.

```bash
cd cloudflare
npm run dev      # تجربة محلية
npm run deploy   # نشر (يحتاج تسجيل دخول wrangler)
```

أو سيب GitHub Actions ينشره عند تغيير `cloudflare/**` بعد إضافة أسرار Cloudflare.
`DOWNLOAD_URL` في `wrangler.toml` يشاور على أحدث APK عام في `ohda-releases`،
و`/api/version` يقرأ أحدث إصدار منشور من Supabase كبديل لفحص التحديث داخل التطبيق.

## الصلاحيات والسجل اليومي

- **سوبر أدمن** (مالك المنصة): يرقّي مدير، ينزّله، يوقف/يفعّل حسابات ونشاطات، يشوف الكل وإحصائيات، وكل تدخل يتسجل في audit log. ما يقدرش يعدّل حركات مخزون/فلوس.
- **مدير/مورد**: نشاطه بس — منتجات، تحميلات، دعوة وإيقاف مناديبه، مراجعة اليوميات.
- **مندوب**: عهدته وحركاته بس — تأكيد تحميل، بيع/مرتجع/تحصيل، إقفال يوميته.
- السوبر أدمن الأساسي `youssefbadawy5002@gmail.com` محفوظ في قاعدة البيانات ويتفعّل تلقائيًا أول ما يسجل بـGoogle أو الإيميل. مفيش زر تفعيل ولا أول حساب ياخد الصلاحية.
- السوبر أدمن يضيف المديرين بالإيميل حتى قبل تسجيلهم، والمدير يضيف الموزعين/المناديب بالإيميل حتى قبل تسجيلهم؛ الصلاحية تتفعّل تلقائيًا عند الدخول بنفس الإيميل.
- **السجل اليومي**: تبويب «اليومية» — كل يوم لوحده بتوقيت القاهرة: تحميلات، بيع، مرتجع، تحصيل، باقي آخر اليوم، وحالة الإقفال، مع تنقل بين الأيام ونسخ ملخص اليوم. اليوم المعتمد ما يتعدلش؛ التصحيح بحركة عكسية/تصحيحية بسببها.
- التفاصيل والمخططات: `docs/ARCHITECTURE.md` و`docs/DAILY-REGISTER.md` و`docs/UPDATES.md`.

## بنية المشروع

```
lib/            كود Flutter (models / store / screens / widgets / updates)
supabase/       SQL migration كاملة
cloudflare/     Worker صفحة التحميل والصحة
assets/         اللوجو
test/           اختبارات الرصيد والبيع والإقفال
.github/        بناء APK ونشر الوركر
```
