"""Scan Arabic UI literals. Pass a path to check an isolated sample."""
from pathlib import Path
import re
import sys

# Strip Arabic vowel marks so spelling variants cannot evade the glossary.
terms = (
    'زبون', 'زبائن', 'مديونية', 'صنف', 'أصناف', 'وثيقة', 'وثائق',
    'سند قبض', 'سندات قبض', 'سند صرف', 'سندات صرف', 'وصل قبض',
    'مستودع', 'مستودعات', 'تسعيرة', 'ميجابايت', 'كلمة سر', 'يرجى',
    'فاتورة مشتريات', 'فاتورة مبيعات', 'كشف الحسابات للعميل',
    'باك أب', 'نسخة احتياط', 'رخصة التطبيق', 'فترة اختبار',
    'إغلاق الفترة المحاسبية', 'شيك مصرفى', 'اقساط', 'مردودات',
    'حاول مجددا', 'ملغي', 'اجل',
)
bad = re.compile(r'(?<!\w)(?:[وفبكل]?ال|[وفبكل]|لل)?(?:' +
                 '|'.join(map(re.escape, terms)) + r')(?!\w)|[٠-٩۰-۹]|ًا')


def scan(paths):
    for path in paths:
        for n, raw in enumerate(path.read_text().splitlines(), 1):
            if raw.lstrip().startswith(('/', '*')):
                continue
            if path.suffix == '.dart' and not re.search(r"""['"]""", raw):
                continue
            # Conversion tables accept local digits. They are never rendered.
            if path.name in {'date_format_utils.dart', 'csv_service.dart'} and (
                    '٠١٢٣٤٥٦٧٨٩' in raw or '۰۱۲۳۴۵۶۷۸۹' in raw):
                continue
            # This specific legacy subscription template is pinned by its test.
            if path.name == 'subscription_plan.dart' and 'يرجى تزويدي' in raw:
                continue
            line = re.sub('[\u064b-\u065fـ]', '', raw)
            hit = bad.search(line) or re.search('ًا', raw)
            if hit:
                yield f'{path}:{n}: {hit[0]}'


if __name__ == '__main__':
    root = Path(__file__).resolve().parents[1] / 'lib'
    paths = list(map(Path, sys.argv[1:])) or list(root.rglob('*.dart'))
    if not paths:
        sys.exit('No sources found')
    issues = list(scan(paths))
    if issues:
        sys.exit('\n'.join(issues))
    print(f'Arabic glossary OK ({len(paths)} files)')
