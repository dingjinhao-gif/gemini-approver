"""Validate local document links and examples without fetching external URLs."""
import json
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


root = Path.cwd()
pages = list(root.glob('*.md'))
for folder in ('docs', 'examples', 'packaging', '.github'):
    pages.extend((root / folder).rglob('*.md'))
links = 0
for page in pages:
    code = False
    for number, line in enumerate(page.read_text(encoding='utf-8').splitlines(), 1):
        if line.lstrip().startswith('```'):
            code = not code
            continue
        if code:
            continue
        refs = re.findall(r'\[[^]]*\]\(([^)\s]+)\)', line)
        refs += re.findall(r'(?:src|href)="([^"]+)"', line)
        for ref in refs:
            url = urlsplit(ref)
            if url.scheme or url.netloc or not url.path:
                continue
            relative = (page.parent / unquote(url.path)).resolve().relative_to(root)
            here = root
            for part in relative.parts:
                # Also catch case mistakes on case-insensitive APFS.
                require(here.is_dir() and part in {p.name for p in here.iterdir()},
                        f'{page.relative_to(root)}:{number}: missing {ref}')
                here /= part
            links += 1
    require(not code, f'{page}: unterminated code block')

for name in ('quick-start', 'privacy', 'troubleshooting', 'reference'):
    for language in ('en', 'zh-CN'):
        path = Path('docs', language, name + '.md')
        require(path.is_file(), f'Missing {path}')

version = Path('VERSION').read_text(encoding='utf-8').strip()
for page in ('README.md', 'README.zh-CN.md', 'CHANGELOG.md'):
    require(f'docs/releases/{version}.md' in Path(page).read_text(encoding='utf-8'),
            f'{page}: missing link to {version} notes')


def samples(guide):
    return re.findall(r'^```(json|bash)\n(.*?)^```$', Path(guide).read_text(encoding='utf-8'), re.M | re.S)


zh = samples('BRIDGE.md')
require(zh and zh == samples('BRIDGE.en.md'), 'Update the examples in both protocol guides')
request = json.loads(Path('examples/pwd.request.json').read_text(encoding='utf-8'))
receipt = json.loads(Path('examples/pwd.receipt.json').read_text(encoding='utf-8'))
require(request == json.loads(zh[0][1]) and request['cmd'] == 'pwd', 'Unexpected example command')
require(receipt['submission_id'] == request['submission_id'] and receipt['request_id'] == 'pwd'
        and receipt['status'] == 'success' and receipt['exit_code'] == 0
        and receipt['timed_out'] is False, 'Sample receipt does not match the request')
print(f'Checked {links} local links in {len(pages)} documents and the bilingual protocol examples')
