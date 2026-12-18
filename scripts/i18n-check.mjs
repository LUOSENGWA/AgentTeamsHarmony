#!/usr/bin/env node
// i18n parity check: base (zh-CN) vs en.
//
// Checks:
//   1. en has every base key (no missing / no stale extras);
//   2. no duplicate names in either file, no empty values;
//   3. placeholders (%s / %d) match per key (same sequence of types);
//   4. en values contain no CJK characters;
//   5. en value length sanity (<= 3x base length + 40 chars; flags likely
//      untranslated/duplicated long strings without failing on short ones).
//   6. unused-key report (non-fatal): base keys with no static reference.
//      Refs = `app.string.<key>` tokens in entry/src/main/ets/**/*.ets +
//      `$string:<key>` in entry/src/main/module.json5 + the dynamic family
//      at_chat_week0..6 (ChatRoomData.ets:203 builds the name at runtime,
//      so it never appears as a static token). Reported as notes +
//      unusedCount/unusedKeys in --json; exit code stays problems-only.
//
// Usage: node scripts/i18n-check.mjs [--json]
// Exit code 0 = clean, 1 = problems found.

import { readFileSync, readdirSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const BASE = join(root, 'entry/src/main/resources/base/element/string.json');
const EN = join(root, 'entry/src/main/resources/en/element/string.json');
const ETS = join(root, 'entry/src/main/ets');
const MODULE_JSON5 = join(root, 'entry/src/main/module.json5');

function load(file) {
  const raw = JSON.parse(readFileSync(file, 'utf8'));
  const list = raw.string ?? [];
  return list;
}

const base = load(BASE);
const en = load(EN);
const problems = [];
const notes = [];

function index(list, label) {
  const map = new Map();
  const dup = [];
  for (const s of list) {
    if (map.has(s.name)) dup.push(s.name);
    map.set(s.name, s.value ?? '');
  }
  if (dup.length) problems.push(`${label}: duplicate names: ${dup.slice(0, 10).join(', ')}${dup.length > 10 ? ` (+${dup.length - 10})` : ''}`);
  return map;
}

const bmap = index(base, 'base');
const emap = index(en, 'en');

// 1. key coverage
for (const name of bmap.keys()) {
  if (!emap.has(name)) problems.push(`en: missing key ${name}`);
}
for (const name of emap.keys()) {
  if (!bmap.has(name)) problems.push(`en: stale key not in base ${name}`);
}

// 2-5. per-key checks
const phRe = /%[sd]/g;
for (const [name, bval] of bmap) {
  const eval_ = emap.get(name);
  if (eval_ === undefined) continue;
  if (bval.trim() === '') problems.push(`base: empty value for ${name}`);
  if (eval_.trim() === '') { problems.push(`en: empty value for ${name}`); continue; }
  if (/[\u4e00-\u9fff]/.test(eval_)) problems.push(`en: contains CJK: ${name}`);
  const bph = (bval.match(phRe) ?? []).join(',');
  const eph = (eval_.match(phRe) ?? []).join(',');
  if (bph !== eph) problems.push(`placeholder mismatch: ${name}: base[${bph}] en[${eph}]`);
  if (eval_.length > bval.length * 3 + 40) notes.push(`long en value: ${name} (${bval.length} -> ${eval_.length})`);
}

// 6. unused-key report (non-fatal)
const DYNAMIC_FAMILY = ['at_chat_week0', 'at_chat_week1', 'at_chat_week2', 'at_chat_week3', 'at_chat_week4', 'at_chat_week5', 'at_chat_week6'];
// Dynamic family: components/ChatRoomData.ets:203 builds `at_chat_week${n}` at
// runtime (week labels), so these names never appear as static tokens.
const refs = new Set(DYNAMIC_FAMILY);
// 剥注释再找引用：注释里提到的 app.string.<key> 不算真引用（与仓内自测同口径）；
// 字符串字面量按原样保留（避免把含 // 的 URL 行误剥）。
function stripComments(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  while (i < n) {
    const ch = text[i];
    const nx = i + 1 < n ? text[i + 1] : '';
    if (ch === '/' && nx === '/') {
      while (i < n && text[i] !== '\n') i++;
    } else if (ch === '/' && nx === '*') {
      i += 2;
      while (i < n && !(text[i] === '*' && text[i + 1] === '/')) i++;
      i += 2;
    } else if (ch === '\'' || ch === '"' || ch === '`') {
      const q = ch;
      out += ch;
      i++;
      while (i < n) {
        const c = text[i];
        out += c;
        i++;
        if (c === '\\' && i < n) {
          out += text[i];
          i++;
        } else if (c === q) {
          break;
        }
      }
    } else {
      out += ch;
      i++;
    }
  }
  return out;
}
function walkEts(dir) {
  for (const entry of readdirSync(dir)) {
    const p = join(dir, entry);
    if (statSync(p).isDirectory()) walkEts(p);
    else if (entry.endsWith('.ets')) {
      const txt = stripComments(readFileSync(p, 'utf8'));
      for (const m of txt.matchAll(/app\.string\.([A-Za-z0-9_]+)/g)) refs.add(m[1]);
    }
  }
}
walkEts(ETS);
const moduleTxt = readFileSync(MODULE_JSON5, 'utf8');
for (const m of moduleTxt.matchAll(/\$string:([A-Za-z0-9_]+)/g)) refs.add(m[1]);
const unusedKeys = [...bmap.keys()].filter((k) => !refs.has(k));
for (const k of unusedKeys) notes.push(`unused key: ${k}`);

const report = {
  baseKeys: bmap.size,
  enKeys: emap.size,
  problems: problems.length,
  notes: notes.length,
  detail: problems.slice(0, 40),
  longValues: notes.filter((n) => n.startsWith('long')).slice(0, 20),
  unusedCount: unusedKeys.length,
  unusedKeys: unusedKeys,
};

if (process.argv.includes('--json')) {
  console.log(JSON.stringify(report, null, 2));
} else {
  const longNotes = notes.filter((n) => n.startsWith('long'));
  console.log(`[i18n] base=${report.baseKeys} en=${report.enKeys} problems=${report.problems} long=${longNotes.length} unused=${unusedKeys.length}`);
  for (const p of report.detail) console.log('  - ' + p);
  if (problems.length > 40) console.log(`  ... ${problems.length - 40} more`);
  if (longNotes.length || unusedKeys.length) {
    console.log('  notes (non-fatal):');
    for (const n of longNotes.slice(0, 20)) console.log('    ' + n);
    for (const n of unusedKeys.slice(0, 40)) console.log('    unused: ' + n);
    if (unusedKeys.length > 40) console.log(`    ... ${unusedKeys.length - 40} more`);
  }
}
process.exit(problems.length ? 1 : 0);
