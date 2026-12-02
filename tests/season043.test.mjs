// 043: Supabase API WHERE'siz DELETE/UPDATE'i reddeder (pg_safeupdate). Yerel PGlite'ta bu koruma yok,
// o yüzden sezon geçişi ve botların API'den çalışan fonksiyonlarını metin olarak denetle.
import assert from 'node:assert/strict';
import { setup, ok, done } from './helpers.mjs';

const { db } = await setup();
const fns = (await db.query(`select proname, prosrc from pg_proc join pg_namespace n on n.oid = pronamespace
  where nspname = 'public' and (proname like 'reset_world%' or proname in ('end_season', 'ensure_season')
    or (proname like 'bot\\_%' and proname <> 'bot_seed'))`)).rows;
assert.ok(fns.length >= 8, 'fonksiyonlar bulundu: ' + fns.map(f => f.proname));
const bad = [];
for (const f of fns) {
  const body = f.prosrc.replace(/--[^\n]*/g, '');
  for (const st of body.split(';')) {
    const s = st.replace(/\s+/g, ' ').trim();
    if (/\b(delete from|update \w+( \w+)? set)\b/i.test(s) && !/\bwhere\b/i.test(s)) bad.push(`${f.proname}: ${s.slice(0, 80)}`);
  }
}
assert.deepEqual(bad, [], 'WHERE\'siz sorgu');
ok('sezon geçişi ve bot fonksiyonlarında WHERE\'siz DELETE/UPDATE yok');

// Sezon geçişi yerelde uçtan uca çalışır
await db.exec(`select ensure_season(); update seasons set ends_at = now() - interval '1 minute' where not ended`);
const s = (await db.query(`select (ensure_season()).name n`)).rows[0].n;
assert.match(s, /2\. Sezon/);
ok('süresi dolan sezon kapanır, yenisi açılır');

done('season043');
