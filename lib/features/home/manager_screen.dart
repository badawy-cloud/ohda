/// مركز المدير القديم اتنقل لشاشة «إدارة النشاط» الواحدة
/// (lib/features/management/): نظرة عامة فيها المتابعة المحفوظة،
/// والفريق والمنتجات والسوبر أدمن تبويبات منفصلة.
/// الاسم القديم باقي للتوافق مع أي استدعاء سابق.
library;

import '../management/overview_tab.dart';

export '../management/business_management_screen.dart';
export '../management/overview_tab.dart';

typedef ManagerScreen = BusinessOverviewTab;
