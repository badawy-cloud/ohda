/// «طريقة الاستخدام» — دليل عملي عربي داخل الإعدادات، قابل للبحث
/// وأقسام قابلة للطي وخطوات مرقمة حسب الدور.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/responsive.dart';
import '../../shared_widgets/app_widgets.dart';

class _GuideSection {
  final IconData icon;
  final String title;
  final String audience;
  final List<String> steps;
  final String? tip;
  const _GuideSection(this.icon, this.title, this.audience, this.steps,
      {this.tip});
}

const _sections = <_GuideSection>[
  _GuideSection(
      Icons.bolt_outlined,
      'ابدأ بسرعة',
      'كل المستخدمين',
      [
        'التنقل تحت خمسة بس: الرئيسية، العملاء، العهدة، السجل، المزيد. من الرئيسية اضغط زر الإجراء الرئيسي: فاتورة بيع للمندوب أو إنشاء طلب توصيل للمدير.',
        'تنبيه التحميلات المعلقة في الرئيسية يوديك لتبويب العهدة عشان تراجع وتأكد الاستلام.',
        'خط السير والبحث والفلاتر في تبويب العملاء، وحساب الآجل جوه ملف العميل نفسه.',
        'دوّر في العملاء بالاسم أو التليفون، وفي الأصناف بالاسم أو الكود القصير.',
        'شارة المزامنة فوق بتقولك: متزامن، بيزامن، أو في عمليات مستنية النت.',
      ],
      tip: 'الإجراء الأساسي ظاهر على طول، مش مستخبي جوه قائمة.'),
  _GuideSection(
      Icons.admin_panel_settings_outlined, 'السوبر أدمن', 'سوبر أدمن', [
    'افتح المزيد ثم «إدارة النشاط» ثم تبويب «السوبر أدمن» لإدارة الأنشطة والإصدارات.',
    'ضيف المدير بالإيميل حتى لو لسه ما سجلش؛ أول ما يسجل بنفس الإيميل هيتفعّل.',
    'ضيف الأصناف وحدد سعر القطعة، وبعدين ظبط أسعار الدستة والكرتونة.',
    'الفريق والمنتجات ونظرة النشاط في تبويبات «إدارة النشاط»، والصلاحيات من قائمة الثلاث نقاط على كارت المستخدم.',
    'إصدارات التطبيق والتحديث الكامل تُدار من قسم إصدارات التطبيق.',
  ]),
  _GuideSection(Icons.groups_outlined, 'المدير والمناديب والدعوات', 'مدير', [
    'من المزيد ثم «إدارة النشاط» ثم «الفريق والمناديب» اضغط «دعوة مندوب» واختر كود 48 ساعة أو إضافة بالإيميل.',
    'كود الدعوة يستخدم مرة واحدة وينتهي بعد 48 ساعة.',
    'ابعث الكود للمندوب؛ لما يسجل ويدخله هيتربط بنشاطك تلقائيًا.',
    'تابع العربيات من تبويب العهدة، ونظرة النشاط والمراجعات من «إدارة النشاط».',
    'لو نقلت عميل لمندوب تاني من تعديل العميل، هيتنقل لخط سيره بعد الحفظ.',
    'راجع تقفيل اليوم واعتمده أو رجّعه للمندوب لو فيه ملاحظة.',
  ]),
  _GuideSection(
      Icons.inventory_2_outlined,
      'الأصناف والكود والأسعار',
      'سوبر أدمن ومدير',
      [
        'كل صنف له كود قصير فريد زي P-001 بيظهر جنب اسمه.',
        'ابحث بالكود أو جزء من الاسم، مثال: اكتب 001 أو أول حروف الصنف.',
        'الدستة دائمًا 12 قطعة.',
        'الكرتونة تختلف من صنف للتاني: حدد عدد القطع فيها، ولو كتبت عدد الدستات لازم يطابق القطع × 12.',
        'المدير أو السوبر أدمن يحدد سعر كل وحدة: قطعة، دستة، كرتونة.',
        'لتعديل منتج، افتح «إدارة النشاط» ثم «المنتجات» واضغط زر «تعديل» على المنتج؛ هتلاقي الاسم والكود والتصنيف والباركود وأسعار الكرتونة والدستة والقطعة والتفعيل في مكان واحد.',
        'زر «تعديل» ظاهر للمدير والسوبر أدمن بس، والمندوب ما يشوفوش.',
        'تعديل السعر أو تحويل الكرتونة يسري على المبيعات الجديدة بس، ومش بيغيّر المخزون الحالي بالقطعة ولا الفواتير القديمة.',
        'المخزون يتحسب دائمًا بالقطعة، فتقدر تكسر كرتونة وتبيع منها قطع.',
      ],
      tip:
          'الكود يتولد تلقائيًا للأصناف الحالية والجديدة وممنوع تكراره داخل النشاط.'),
  _GuideSection(Icons.local_shipping_outlined, 'تحميل العهدة', 'مدير ومندوب', [
    'المدير يفتح تبويب «العهدة» ويضغط «تحميل عربية» ويختار المندوب.',
    'يضيف الأصناف بالكرتونة أو الدستة أو القطعة ويراجع الإجمالي بالقطع.',
    'يبعت التحميل، والمندوب يراجع اللي وصله ويؤكد الاستلام.',
    'بعد التأكيد تظهر الكمية في تبويب «العهدة» ويقل الرصيد مع كل بيع.',
    'لو صنف قرب يخلص، المندوب يبعت تنبيه نقص للمدير من تبويب العهدة.',
  ]),
  _GuideSection(
      Icons.storefront_outlined, 'العملاء والآجل الافتتاحي', 'مندوب ومدير', [
    'من العملاء اضغط «عميل جديد» واكتب الاسم والتليفون والعنوان.',
    'لو العميل عليه مبلغ قديم، اكتبه في الآجل الافتتاحي؛ أي مستخدم يقدر يدخله ويتسجل في الدفتر.',
    'المندوب يشوف رقم الآجل الحالي فقط، والتفاصيل الكاملة للمدير والسوبر أدمن.',
    'من بطاقة العميل تقدر تتصل، تبعت واتساب، تفتح الخريطة، أو تبدأ طلب سريع.',
    'لو زرت العميل وما اشتراش، سجل سبب عدم الشراء عشان الزيارة تتحسب.',
    'فلتر العملاء: عليهم آجل، لسه ما اتزاروش النهارده، أو اتزاروا النهارده.',
  ]),
  _GuideSection(
      Icons.point_of_sale_outlined,
      'البيع والتحصيل وتعديل الفاتورة',
      'مندوب',
      [
        'افتح العميل واضغط «طلب سريع»، أو اختار «بيع» من الرئيسية.',
        'دوّر بالاسم أو الكود، واختار الوحدة، وبعدين زوّد وقلّل بـ + و−.',
        'اضغط «مراجعة وتأكيد» وراجع الأصناف والإجمالي.',
        'اختار الدفع: كاش، تحويل، آجل، أو جزء مدفوع والباقي آجل.',
        'لو العميل عليه آجل قديم، اكتب مبلغ تحصيله في نفس الفاتورة وهيتجمع مع المطلوب.',
        'بعد الحفظ هتسمع صوت البيع ويقل مخزون العربية تلقائيًا.',
        'تقدر تعدّل فاتورتك خلال 10 دقائق من البيع؛ المدير يقدر يعدّلها في أي وقت.',
        'اضغط أي فاتورة في العميل أو السجل عشان تشوف بنودها ودفعها وآجلها، وتنسخ ملخصها لواتساب.',
      ],
      tip: 'التحصيل لا يمكن يتجاوز آجل العميل، والمخزون لا يمكن يبقى بالسالب.'),
  _GuideSection(Icons.swap_horiz_outlined, 'المرتجع والتالف', 'مندوب', [
    'من الرئيسية اضغط «مرتجع / تالف».',
    'اختار نوع الحركة: مرتجع من عميل بيرجع للعربية، مرتجع للمورد أو تالف بينقص منها.',
    'دوّر على الصنف بالاسم أو الكود، حدد الكمية بالقطعة، واكتب اسم العميل وملاحظة لو محتاج.',
    'احفظ؛ الحركة تتسجل على اليوم وتظهر في السجل، ولو أوفلاين هتتزامن لوحدها.',
  ]),
  _GuideSection(Icons.handshake_outlined, 'تحصيل آجل من غير بيع', 'مندوب', [
    'من الرئيسية اضغط «تحصيل».',
    'اختار عميل عليه آجل، واكتب المبلغ وطريقة الدفع.',
    'احفظ؛ هيقل آجل العميل ويظهر التحصيل في ملخص اليوم.',
  ]),
  _GuideSection(
      Icons.delivery_dining_outlined, 'طلبات توصيل المحل', 'مدير ومندوب', [
    'المدير ينشئ طلب توصيل ويختار العميل والمندوب والأصناف.',
    'الطلب يظهر فوق في رئيسية المندوب ويوصله إشعار بصوت مميز.',
    'عند التسليم سجل المدفوع: كاش، تحويل، أو جزء والباقي آجل.',
    'بضاعة التوصيل منفصلة ولا تخصم من عهدة العربية.',
    'لو الطلب اتلغى وانت أوفلاين، هيظهر تعارض للمدير والفلوس المحصلة مش هتضيع.',
    'المدير يقدر يلغي طلب توصيل مفتوح من تفاصيله، والتسليم للمندوب المعيّن بس.',
  ]),
  _GuideSection(Icons.point_of_sale_outlined, 'فاتورة زبون', 'مندوب', [
    'من الرئيسية «فاتورة بيع» أو من «المزيد» ← «فاتورة زبون».',
    'دوّر على الزبون المسجل بالاسم أو الرقم، أو «زبون جديد — سجّله» واكتب اسمه ورقمه فيتسجل في قاعدة البيانات على خط سيرك.',
    'في الورقة المسطّرة دوس «اختار» واختار من منتجات العربية: الصنف والوحدة المتسعرة والكمية، ودوس «تم» فيظهر السطر في الفاتورة.',
    'الفاتورة اتملّت؟ «ادمج معاها فاتورة جديدة» بيفتح ورقة تانية لنفس الزبون والإجمالي بيتجمع.',
    'اختار الدفع كاش/تحويل/جزئي/آجل ودوس «احفظ الفاتورة» — بتتخصم من العربية، وبعدها شاركها واتساب للزبون أو انسخها.',
  ]),
  _GuideSection(Icons.description_outlined, 'فواتير المحل', 'مدير ومندوب', [
    'دي فواتير من حاجات المحل — مش من عهدة العربية ومش بتخصم منها. المدير بس هو اللي يعملها ويختار المندوب، والمندوب بيحصّل ويسجّل.',
    'من «المزيد» افتح قسم «فواتير المحل»: فواتير كل يوم لوحدها، واتنقل بين الأيام بالأسهم أو التقويم.',
    'المدير: اضغط «فاتورة محل جديدة»، اختار المندوب اللي هيحصّل والعميل/المحل، واكتب في الورقة المسطّرة الصنف والكمية والسعر بالكيبورد — من غير وحدات، والإجمالي بيتحسب لوحده. أو صوّر الفاتورة وحط قيمتها.',
    'الفاتورة اتملّت؟ اضغط «ادمج معاها فاتورة جديدة» هيفتح ورقة تانية لنفس الشخص، وكل الورق بيتسجل فاتورة واحدة بإجمالي مجمّع.',
    'الفاتورة بتظهر عند المندوب المختار «فاتورة محل للتحصيل» بحالة «بانتظار التحصيل»، وبيوصله إشعار بيها.',
    'المندوب: افتحها ودوس «تحصيل وتسجيل» واختار: كاش كله، تحويل كله، آجل كله، أو جزء مدفوع والباقي آجل.',
    'التسوية مرة واحدة بس: المدفوع يدخل تقفيل اليوم، والباقي يزيد آجل العميل مرة واحدة من غير ازدواج، والمدير بيوصله إشعار بالتحصيل.',
    'المدير يقدر ينقل فاتورة لسه ما اتحصّلتش لمندوب تاني من «تغيير المندوب»، ويلغيها لو فيها غلط — المندوب ما يلغييش ولا يعدّل بنودها.',
    'الصورة بتترفع في طابور منفصل وبتظهر في السجل ومراجعة المدير.',
  ]),
  _GuideSection(Icons.receipt_long_outlined, 'المصاريف', 'مندوب ومدير', [
    'المندوب: من الرئيسية اضغط «تسجيل مصروف»، أو من «المزيد» افتح «المصاريف»، واختار بنزين، كارتة، صيانة، أو أخرى.',
    'المدير: راجع مصاريف المناديب من «إدارة النشاط ← نظرة عامة ← المصاريف».',
    'اكتب المبلغ وملاحظة قصيرة، وصوّر الفاتورة لو موجودة.',
    'احفظ؛ المصروف يتخصم من كاش اليوم عند التقفيل.',
    'صور المصاريف بتترفع في طابور منفصل عشان ما تعطّلش العمليات.',
    'المدير يراجع المصاريف المنتظرة أولًا ويفتح صورة الإيصال قبل الاعتماد أو الرفض.',
  ]),
  _GuideSection(
      Icons.lock_clock_outlined, 'تقفيل اليوم واعتماده', 'مندوب ومدير', [
    'آخر اليوم افتح «إقفال اليوم» وراجع المبيعات والتحصيل والتحويلات والمصاريف والعهدة المتبقية.',
    'صافي الكاش = الكاش المحصّل − مصاريف اليوم.',
    'ابعت التقفيل للمدير؛ اليوم يتقفل لحد الاعتماد أو الإرجاع.',
    'المدير يراجع الكاش والتحويل والمصاريف وباقي كل صنف، وبعدين يعتمد أو يرجّع بسبب مكتوب.',
    'لو فيه عمليات لسه ما اتزامنتش أو مرفوضة، راجعها قبل التقفيل عشان الأرقام تبقى نهائية.',
    'لو المدير عدّل فاتورة بعد اعتماد اليوم، اليوم يحتاج إعادة اعتماد.',
  ]),
  _GuideSection(Icons.history, 'السجل والبحث', 'كل المستخدمين', [
    'السجل بيجمع طلبات وتحصيل وتوصيل ومصاريف وفواتير وحركات اليوم.',
    'دوّر باسم العميل أو الصنف أو المبلغ، وفلتر حسب نوع العملية.',
    'اضغط الطلب أو التوصيل أو التحصيل عشان تفتح تفاصيله مباشرة.',
    'المدير بيشوف اسم المندوب جنب كل عملية.',
  ]),
  _GuideSection(
      Icons.cloud_off_outlined, 'الأوفلاين والمزامنة', 'كل المستخدمين', [
    'تقدر تفتح التطبيق وتشتغل من غير نت لو جلستك محفوظة.',
    'كل عملية تتحفظ على الموبايل الأول وبعدين تترفع بالترتيب واحدة واحدة.',
    'أثناء الجلب من السيرفر يظهر Skeleton loading وتتقفل أزرار الإرسال عشان ما يتكررش الشغل.',
    'لو عملية اترفضت هتظهر في السجل بسببها، ومش هتتمسح بصمت.',
    'ما تسجلش خروج وانت عندك عمليات مستنية إلا لو متأكد إنها اتزامنت.',
  ]),
  _GuideSection(
      Icons.bolt_outlined,
      'التنفيذ الفوري و«جارٍ التأكيد»',
      'كل المستخدمين',
      [
        'أي زر عملي بيتنفذ على موبايلك فورًا الأول، وبعدين يتبعت للسيرفر في الخلفية عشان ما تستناش الرد.',
        'لو شفت «جارٍ التأكيد» على الزر أو فوق الشاشة، العملية اتسجلت محليًا ولسه السيرفر بيأكدها؛ كمّل شغلك وما تضغطش نفس الزر تاني.',
        'الزر نفسه بيقفل أثناء التأكيد عشان العملية ما تتكررش بالغلط.',
        'عمليات الأوفلاين بتفضل في الطابور وتترفع بالترتيب لما النت يرجع، وحالتها باينة في السجل وشارة المزامنة.',
        'لو السيرفر رفض عملية، التطبيق هيرجع الحالة أو يعلمها مرفوضة ويعرض السبب بوضوح، وبياناتك مش هتضيع في صمت.',
        'فيه عمليات لازم السيرفر يولدها أو يعتمدها نهائيًا زي كود الدعوة وتسجيل الدخول؛ دي هتظهر «جارٍ التأكيد» فورًا لكن نتيجتها النهائية بعد رد السيرفر.',
      ],
      tip: 'شفت «جارٍ التأكيد»؟ سيبها تكمل في الخلفية وكمّل شغلك.'),
  _GuideSection(Icons.notifications_active_outlined, 'الإشعارات والأصوات',
      'كل المستخدمين', [
    'اقبل إذن الإشعارات أول مرة عشان توصلك التنبيهات والتطبيق مقفول.',
    'لكل حدث صوت مختلف: توصيل، عهدة، تقفيل، نقص مخزون، ومزامنة.',
    'اضغط الإشعار وهيفتح الشاشة المرتبطة بيه مباشرة.',
    'صوت بيع الفاتورة تقدر تقفله من المزيد، وبيحترم وضع الصامت.',
  ]),
  _GuideSection(Icons.system_update_outlined, 'التحديثات', 'كل المستخدمين', [
    'افتح المزيد ثم «التحديثات» واضغط «ابحث عن تحديث».',
    'التطبيق يفحص التحديث السريع والتحديث الكامل معًا ويعرض نتيجة واحدة.',
    'التحديث السريع ينزل لوحده ويشتغل بعد ما تقفل التطبيق وتفتحه تاني.',
    'التحديث الكامل يعرض زر تنزيل وتثبيت من نفس الصفحة.',
    'لو فيه تحديث كامل أحدث، هو اللي يتقدم ومش هننزّل تحديث سريع قديم فوقه.',
    'قبل تثبيت التحديث الكامل التطبيق يتحقق من حجم الملف وبصمته.',
  ]),
];

class UsageGuideScreen extends ConsumerStatefulWidget {
  const UsageGuideScreen({super.key});

  @override
  ConsumerState<UsageGuideScreen> createState() => _UsageGuideScreenState();
}

class _UsageGuideScreenState extends ConsumerState<UsageGuideScreen> {
  String _query = '';

  List<_GuideSection> get _visible {
    final c = ref.watch(appControllerProvider);
    bool allowed(_GuideSection s) {
      final a = s.audience;
      if (a == 'كل المستخدمين') return true;
      if (c.isSuperAdmin) return true;
      if (c.isManagerOnly) {
        return a.contains('مدير') || a.contains('مندوب');
      }
      return a.contains('مندوب') && !a.contains('مدير فقط');
    }

    final roleSections = _sections.where(allowed).toList();
    final q = _query.trim();
    if (q.isEmpty) return roleSections;
    return roleSections.where((s) {
      return arabicSearchMatches(s.title, q) ||
          arabicSearchMatches(s.audience, q) ||
          s.steps.any((step) => arabicSearchMatches(step, q)) ||
          arabicSearchMatches(s.tip ?? '', q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final sections = _visible;
    return Scaffold(
      appBar: AppBar(title: const Text('طريقة الاستخدام')),
      body: ContentWidth(
        maxWidth: 920,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 14, context.pagePadding, 32),
          children: [
            Card(
              color: AppColors.navy,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(Icons.menu_book_outlined,
                          color: Colors.white, size: 28),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('اشتغل من غير لف',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          const Text(
                            'خطوات قصيرة حسب دورك. دوّر بكلمة أو افتح القسم اللي محتاجه.',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ).staggerIn(0),
            const SizedBox(height: 14),
            TextField(
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'دوّر: فاتورة، آجل، كود، تقفيل…',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
                        onPressed: () => setState(() => _query = ''),
                        icon: const Icon(Icons.close),
                      ),
              ),
            ),
            const SizedBox(height: 14),
            if (sections.isEmpty)
              const EmptyView(
                icon: Icons.search_off_outlined,
                title: 'مفيش نتيجة',
                subtitle: 'جرّب كلمة أقصر زي «بيع» أو «آجل» أو «تحديث».',
              )
            else
              for (var i = 0; i < sections.length; i++) ...[
                _GuideCard(
                  section: sections[i],
                  initiallyExpanded: _query.isNotEmpty || i == 0,
                ).staggerIn(i + 1),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }
}

class _GuideCard extends StatelessWidget {
  final _GuideSection section;
  final bool initiallyExpanded;
  const _GuideCard({required this.section, required this.initiallyExpanded});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        minTileHeight: 64,
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.navy.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(section.icon, color: AppColors.navy),
        ),
        title: Text(section.title,
            style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(section.audience),
        childrenPadding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 18),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < section.steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: AppColors.navy,
                    child: Text('${i + 1}',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(section.steps[i],
                          style: Theme.of(context).textTheme.bodyLarge),
                    ),
                  ),
                ],
              ),
            ),
          if (section.tip != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.emerald.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: AppColors.emerald.withValues(alpha: 0.18)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.lightbulb_outline, color: AppColors.emerald),
                  const SizedBox(width: 10),
                  Expanded(child: Text(section.tip!)),
                ],
              ),
            ),
          if (scheme.brightness == Brightness.dark) const SizedBox(height: 2),
        ],
      ),
    );
  }
}
