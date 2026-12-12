"""Check translated keys, plural forms and the C varargs signatures used by Swift."""
import json
from pathlib import Path
import plistlib
import re


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def specifiers(text):
    # L only accepts these two argument types. Reject stray '%' and unsafe conversions.
    tokens = re.findall(r'%(?:lld|@|%)', text)
    require('%' not in re.sub(r'%(?:lld|@|%)', '', text), f'Unknown placeholder in {text!r}')
    return [token for token in tokens if token != '%%']


def validate(locale):
    root = Path('resources', locale + '.lproj')
    normal = root / 'Localizable.strings'
    keys = set()
    for n, line in enumerate(normal.read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip() or line.strip().startswith('//'):
            continue
        pair = re.fullmatch(r'\s*("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");\s*', line)
        require(pair, f'{normal}:{n}: expected a quoted key and value')
        key, translated = map(json.loads, pair.groups())
        require(translated.strip() and key not in keys, f'{normal}:{n}: empty or duplicate entry')
        require(specifiers(key) == specifiers(translated), f'{normal}:{n}: placeholders differ')
        keys.add(key)
    plural = root / 'Localizable.stringsdict'
    for key, entry in plistlib.loads(plural.read_bytes()).items():
        require(key not in keys and specifiers(key) == ['%lld'], f'{plural}: {key}')
        require(entry['NSStringLocalizedFormatKey'] == '%#@count@', f'{plural}: format of {key}')
        rule = entry['count']
        require(rule['NSStringFormatSpecTypeKey'] == 'NSStringPluralRuleType'
                and rule['NSStringFormatValueTypeKey'] == 'lld', f'{plural}: rule for {key}')
        for form in (['one', 'other'] if locale == 'en' else ['other']):
            require(specifiers(rule[form]) == ['%lld'], f'{plural}: {key} {form}')
        keys.add(key)
    return keys


keys = validate('en')
chinese = validate('zh-Hans')
require(keys == chinese, f'Language keys differ: {sorted(keys ^ chinese)}')
used = set()
for file in [*Path('app-src').glob('*.swift'), *Path('tests').glob('*.swift'), Path('gemini_v3.swift')]:
    for key in re.findall(r'\bL\(("(?:[^"\\]|\\.)*")', file.read_text(encoding='utf-8')):
        used.add(json.loads(key))
require(used == keys, f'Missing: {sorted(used - keys)}. Unused: {sorted(keys - used)}')
print(f'Validated {len(keys)} message keys in two languages')
