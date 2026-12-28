#!/usr/bin/env python3
# Verify the application's complete offline privacy policy in Chinese and English and its routes.
from pathlib import Path
import json

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / 'entry/src/main/resources'

zh_bodies = {}
for locale, lang in [('base', 'zh'), ('zh_CN', 'zh'), ('zh', 'zh'), ('en_US', 'en')]:
    path = RES / locale / 'element/string.json'
    if not path.exists():
        assert locale not in ('base', 'en_US'), locale
        continue
    body = next(v['value'] for v in json.loads(path.read_text())['string'] if v['name'] == 'privacy_policy_body')
    paragraphs = [p.strip() for p in body.split('\n\n') if p.strip()]
    assert len(paragraphs) > 5, (locale, 'missing policy')
    if lang == 'zh':
        zh_bodies[locale] = body

assert len(set(zh_bodies.values())) == 1, 'policy drift between base and zh_CN locales'
routes = json.loads((RES / 'base/profile/main_pages.json').read_text())['src']
assert len(routes) == len(set(routes)) and 'pages/PrivacyConsent' in routes and 'pages/PrivacyPolicy' in routes
print('PASS: complete local policies in Chinese and English, consent and permanent routes')
