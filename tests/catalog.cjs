const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
process.chdir(path.resolve(__dirname, '..'));

const source = fs.readdirSync('.').filter(f => /\.(qml|js)$/.test(f))
  .map(f => fs.readFileSync(f, 'utf8')).join('\n');
const keys = new Set([...source.matchAll(/\btn?\("([^"]+)"/g)].map(m => m[1]));
const en = require('../i18n/en.json');
assert.deepEqual(keys, new Set(Object.keys(en)), 'unused or missing translation keys');
const placeholders = text => (text.match(/%\d+|\|\|/g) || []).sort();
for (const locale of ['en', 'hi', 'ar']) {
  const catalog = require('../i18n/' + locale + '.json');
  assert.deepEqual(new Set(Object.keys(catalog)), keys, locale);
  for (const [key, value] of Object.entries(catalog)) {
    const label = locale + ' ' + key;
    const plural = typeof en[key] === 'object';
    if (plural) {
      const forms = locale === 'ar' ? 'zero one two few many other' : 'one other';
      assert.deepEqual(Object.keys(value).sort(), forms.split(' ').sort(), label);
    }
    for (const text of plural ? Object.values(value) : [value]) {
      assert.ok(typeof text === 'string' && text.trim(), label);
      assert.deepEqual(placeholders(text), placeholders(plural ? en[key].other : en[key]), label);
      assert.doesNotMatch(text, /[<>]/, label);
    }
  }
}
for (const line of source.split('\n')) {
  if (/\bduration:/.test(line)) assert.match(line, /duration: Style\.duration\(/, line);
  assert.doesNotMatch(line, /Easing\.(In|OutBounce)/, line);
}
console.log(keys.size, 'keys checked in English, Hindi and Arabic');
