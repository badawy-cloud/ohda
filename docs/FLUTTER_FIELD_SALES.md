# عهدة — Flutter المبيعات الميدانية

## قواعد ملزمة مطبقة
- فلوس قروش صحيحة `int` في UI/models؛ التحويل للجنيه عند RPC الفواتير القديم فقط.
- مخزون بالقطعة؛ دستة=12 دايمًا؛ كرتونة conversion لكل صنف؛ أسعار الوحدات مدير/سوبر، إنشاء/تفعيل صنف سوبر فقط.
- تسعير سيرفر: بند RPC `{product_id, unit_id, quantity_units}` فقط — لا سعر ولا خصم من العميل.
- بيع كاش/تحويل/آجل/جزئي؛ المدفوع من إجمالي الفاتورة فقط وتحصيل الآجل القديم منفصل ولا يتجاوز الدين.
- إلغاء نفس يوم القاهرة قبل التقفيل؛ يرفض لو الدين هيبقى سالب بعد تحصيل.
- إرسال التقفيل يقفل يوم المندوب محليًا وسيرفريًا لحد ما المدير يرجّعه؛ المصاريف تتخصم من كاش التقفيل (إجمالي/مصاريف/صافي منفصلين).
- توصيل منفصل لا يخصم عهدة؛ عميل غير مسند يُسند لمندوب التوصيل ولو مسند لغيره يرفض؛ إنشاء توصيل مدير/سوبر ويتزامن من الطابور.
- عميل المندوب صاحبه فقط؛ رصيد افتتاحي أي حد عند الإنشاء مع ledger ذري؛ تعديل دين بعد الإنشاء مدير/سوبر؛ ledger مدير/سوبر فقط.
- دعوة مرة واحدة 48 ساعة (`invite_code`/`expires_at`)؛ إصدار عهدة/دعوة/اعتماد تقفيل/مراجعة مصاريف وتنبيهات للمدير فقط.
- موقوف (عضو/نشاط) مرفوض وشاشة إيقاف بلا عمليات.
- حدود اليوم بتوقيت سيرفر القاهرة؛ عملية أوفلاين تتزامن تاني يوم تقع يوم المزامنة (مكتوب في السجل/الرئيسية).

## تعديل فاتورة + صوت بيع
- `edit_customer_order` استبدال كامل، `p_note` سبب إلزامي، `p_paid_amount_piasters`.
- المندوب صاحبها خلال 10 دقائق بساعة السيرفر (العدّاد المحلي تقريبي والسيرفر الحكم)، ومرفوض لو اليوم submitted/approved حتى داخل النافذة.
- مدير/سوبر أي وقت؛ التعديل بعد تقفيل يعلّم `needs_reapproval` ويظهر «يحتاج إعادة اعتماد».
- بنود `superseded_at is null` فقط في العرض والحساب؛ ledger `edit_reversal/edit_sale/edit_collection`؛ إشعار `order_edited` على قناة التقفيل.
- الحفظ عبر sync queue؛ رفض السيرفر يرجّع الفاتورة والدين لما قبل التعديل والسبب ظاهر عليها.
- صوت بيع مميز `assets/sounds/sale_success.wav` عند نجاح الحفظ محليًا؛ كتم من «المزيد»؛ أندرويد usage notification وiOS ambient احترامًا للصامت.

## Offline / Skeleton / قفل أزرار
- drift (لا Hive): sync queue FIFO صارم بـ`seq`، UUID/idempotency، خطأ عابر يقف عند الرأس مع backoff، رفض دائم ظاهر في السجل + إشعار محلي + إعادة/تجاهل يدوي، طابور صور منفصل، جلسة/لقطة محفوظة أوفلاين.
- أثناء أول جلب/إعادة حساب: skeleton في الرئيسية/العملاء/الكتالوج/العهدة، أزرار بيع/تأكيد/تسليم/تعديل مقفولة بـloading، والتصفح متاح — التطبيق مش مقفول كله.
- رفع الطابور واحدة واحدة بالترتيب؛ double-submit ممنوع بحالة busy على الزر.

## إشعارات وCrash — Firebase مفعّل في التطبيق
- `android/app/google-services.json` مضمّن ومتحقق منه: مشروع `ohda-6957d`، حزمة `com.badawy.ohda`. Gradle plugins ‏google-services + Crashlytics مطبقة.
- قنوات Android بأصوات/اهتزاز مميز: delivery/custody/closing/stock/sync (`res/raw/ohda_*.wav`). Foreground يعرض إشعارًا محليًا، وbackground/terminated tap يفتح الشاشة الصحيحة، وdata-only في الخلفية يعرض محليًا من غير تكرار notification payload.
- تسجيل/تحديث توكن FCM عبر `register_device_token` وفكّه عند الخروج.
- Crashlytics مفعّل في release؛ breadcrumbs منقّاة من الأسرار/الهواتف، وأخطاء sync مرتبطة.

## إرسال Push السيرفري — يحتاج سرين فقط
- Edge Function `supabase/functions/send-push` تصرّف `notification_events` outbox بـclaim ذري (`claim_notification_events`، service_role فقط)، ترسل FCM HTTP v1 على القناة/الصوت الصحيحين، تحدّث sent/failed/backoff، وتعطّل التوكنات غير المسجلة.
- لازم سرّان في Supabase Edge Function secrets (أو GitHub Secrets بنفس الاسمين ليزامنهما workflow النشر): `FCM_SERVICE_ACCOUNT_JSON` و`PUSH_DISPATCH_SECRET`. من غيرهما الدالة ترجع 503 ولا يُدّعى أن Push السيرفري شغال.
- المجدول ينادي الدالة POST كل دقيقة بهيدر `x-ohda-push-secret` (pg_cron+pg_net أو cron خارجي) بعد ضبط السرين.

## Drift codegen
- `app_database.g.dart` مولّد؛ إعادة التوليد في المشروع الرئيسي بتفشل بسبب build hooks في تبعيات، فاتولّد في مشروع معزول minimal بنفس إصدارات drift/sqlite3. لو السكيما اتغيرت كرر نفس الطريقة.

## تصميم
Navy أساسي، Emerald للفلوس فقط، Amber تنبيه، خلفية `#F7F8FA`، كروت بيضاء بحد `#E8ECF2`، Cairo، tabular، breakpoints صغير/كبير/تابلت، max width، grids، 48dp، safe area/keyboard، staggered/counters/spring haptic/sticky bar/sync badge/shared-axis/shimmer.
