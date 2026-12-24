/// صف فلاتر أفقي واحد قابل للتمرير — سطر واحد دايمًا مهما كترت الفلاتر
/// أو صغرت الشاشة، بدل ما تلف على كذا سطر وتاكل من مساحة المحتوى.
library;

import 'package:flutter/material.dart';

import '../core/constants/app_constants.dart';

class HorizontalFilterRow extends StatelessWidget {
  /// قيمة الفلتر → عنوانه الظاهر، بترتيب العرض.
  final Map<String, String> options;
  final String selected;
  final ValueChanged<String> onSelected;

  const HorizontalFilterRow({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: AppSpacing.minTouch,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        // الحشوة الجانبية على الحاوية الخارجية؛ الصف نفسه يبدأ من الحافة
        // عشان أول فلتر يبان محاذيًا لباقي المحتوى.
        padding: EdgeInsets.zero,
        itemCount: options.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final entry = options.entries.elementAt(i);
          final isSelected = selected == entry.key;
          return Center(
            child: ChoiceChip(
              label: Text(entry.value),
              selected: isSelected,
              showCheckmark: false,
              selectedColor: AppColors.navy,
              labelStyle: TextStyle(
                color: isSelected ? Colors.white : null,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
              ),
              side: BorderSide(
                  color: isSelected ? AppColors.navy : AppColors.border),
              onSelected: (_) => onSelected(entry.key),
            ),
          );
        },
      ),
    );
  }
}
