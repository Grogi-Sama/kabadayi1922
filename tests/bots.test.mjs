// 043: botlar — kurulum, ilerleme, aileler, baskın saldırganlığı, başvuru reddi, vurma ödülü, emeklilik
import assert from 'node:assert/strict';
import { setup, ok, done } from './helpers.mjs';

const { db, as, player, set, get, ready } = await setup();
const q = async (sql, p = []) => (await db.query(sql, p)).rows;
const one = async (sql, p = []) => Object.values((await q(sql, p))[0])[0];
const tick = async (u) => { await db.exec(`update bot_state set tick_at = now() - interval '1 hour'`); return as(u, `select get_state()`); };

// Kapalıyken get_state botsuz çalışır, kurulum yapılmaz
const R = await player('Gercek', { xp: 3000, cash: 200000 });
await tick(R);
assert.equal(await one(`select count(*)::int from bots`), 0);
ok('kapalıyken bot yok');

// Kurulum: sezon 10 gün önce başlamış olsun → botlar baştan beri oynamış gibi
await db.exec(`update game_settings set value = 1 where key = 'bots_enabled'`);
await db.exec(`update seasons set starts_at = now() - interval '10 days' where not ended`);
if (!(await one(`select count(*)::int from seasons where not ended`))) await db.exec(`select ensure_season()`);
await db.exec(`update seasons set starts_at = now() - interval '10 days' where not ended`);
assert.equal(await one(`select bot_seed()`), 30);
assert.equal(await one(`select bot_seed()`), 0, 'ikinci kurulum bir şey yapmaz');
const fams = await q(`select f.name, count(p.*)::int n, count(*) filter (where p.family_role = 'don')::int dons
  from bot_families bf join families f on f.id = bf.family_id join players p on p.family_id = f.id group by f.name`);
assert.equal(fams.length, 5);
for (const f of fams) { assert.equal(f.n, 5); assert.equal(f.dons, 1); }
const xs = (await q(`select p.xp from players p join bots b on b.player_id = p.id order by xp`)).map(r => r.xp);
assert.ok(xs[0] > 0 && xs[29] < 25000, `ilerleme makul: ${xs[0]}..${xs[29]}`);
assert.ok(new Set(xs.map(x => x)).size > 20, 'herkes farklı yerde');
assert.equal(await one(`select count(*)::int from spots where owner_family in (select family_id from bot_families)`), 5);
ok('30 bot, 5 aile, her ailede bir Don; sezon başından beri ilerlemiş');

// Tick: ilerler, hata olsa bile get_state çalışır
const xp0 = await one(`select sum(xp)::int from players where id in (select player_id from bots)`);
await db.exec(`update bots set active_start = 0, active_len = 24, last_tick = now() - interval '3 hours'`);
const st = await tick(R);
assert.ok(st.player);
assert.ok(await one(`select sum(xp)::int from players where id in (select player_id from bots)`) > xp0);
assert.ok(await one(`select count(*)::int from players where id in (select player_id from bots) and last_seen > now() - interval '5 minutes'`) >= 25,
  'çalışma saatindeki botlar çevrimiçi');
await db.exec(`alter function bot_ensure_families() rename to bef_tmp`);
await db.exec(`create function bot_ensure_families() returns void language plpgsql as $$ begin raise exception 'boom'; end $$`);
assert.ok((await tick(R)).player, 'bot hatası oyunu durdurmaz');
await db.exec(`drop function bot_ensure_families(); alter function bef_tmp() rename to bot_ensure_families`);
ok('tick ilerletir; bot hatası get_state\'i bozmaz');

// Saldırganlık 0: gerçek mekâna hiç dokunulmaz, bot mekânı tavanı aşılmaz
await as(R, `select create_family('Gercekler')`);
const fid = (await get(R)).family_id;
const realSpots = (await q(`select id from spots where kind <> 'fabrika' and owner_family is null order by id limit 2`)).map(r => r.id);
await db.query(`update spots set owner_family = $1, defense = 0, protected_until = now() where id = any($2)`, [fid, realSpots]);
await db.exec(`update game_settings set value = 0 where key = 'bot_aggression'; update game_settings set value = 1 where key = 'bot_raid_per_h'`);
for (let i = 0; i < 6; i++) { await db.exec(`update families set raid_ready_at = now()`); await tick(R); }
assert.equal(await one(`select count(*)::int from spots where owner_family = $1`, [fid]), 2, 'gerçek mekânlar yerinde');
const botSpots = await one(`select count(*)::int from spots where kind <> 'fabrika' and owner_family in (select family_id from bot_families)`);
assert.ok(botSpots > 5 && botSpots <= 7, `bot mekânı ${botSpots}`);
ok('saldırganlık kapalıyken botlar sadece boş/bot mekânlarına girer, tavanı aşmaz');

// Saldırganlık 1: bir gerçek aileye 24 saatte en fazla bir baskın
await db.exec(`update game_settings set value = 1 where key = 'bot_aggression'`);
await db.exec(`update families set raid_ready_at = now()`);
await tick(R);
assert.equal(await one(`select count(*)::int from bot_raid_log where family_id = $1`, [fid]), 1);
assert.equal(await one(`select count(*)::int from spots where owner_family = $1`, [fid]), 1, 'savunmasız mekân düştü');
for (let i = 0; i < 3; i++) { await db.exec(`update families set raid_ready_at = now()`); await tick(R); }
assert.equal(await one(`select count(*)::int from bot_raid_log where family_id = $1`, [fid]), 1);
assert.equal(await one(`select count(*)::int from spots where owner_family = $1`, [fid]), 1);
const fmsg = await q(`select text from family_messages where family_id = $1 order by id desc limit 3`, [fid]);
assert.ok(fmsg.some(m => /baskınıyla elimizden çıktı/.test(m.text)), 'aileye normal baskın mesajı gider');
assert.equal((await as(R, `select get_state()`)).player.nick, 'Gercek', 'taklitten sonra kimlik geri döner');
ok('gerçek aileye 24 saatte en fazla bir bot baskını; normal mesajlar');
await db.exec(`update game_settings set value = 0.12 where key = 'bot_aggression'; update game_settings set value = 0.12 where key = 'bot_raid_per_h'`);

// Başvuru: bir süre sonra kibarca reddedilir
const L = await player('Yalniz', { xp: 800 });
const bname = await one(`select f.name from bot_families bf join families f on f.id = bf.family_id limit 1`);
assert.equal((await as(L, `select apply_family($1)`, [bname])).ok, true);
await tick(R);
assert.equal(await one(`select count(*)::int from family_applications where player_id = $1`, [L]), 1, 'hemen reddedilmez');
await db.query(`update family_applications set created_at = now() - interval '2 hours' where player_id = $1`, [L]);
await tick(R);
assert.equal(await one(`select count(*)::int from family_applications where player_id = $1`, [L]), 0);
assert.match(await one(`select text from events where player_id = $1 order by id desc limit 1`, [L]), /ailesinden cevap: “/);
ok('bot ailesine başvuru bir süre sonra reddedilir');

// Bot vurmak: itibarın yarısı
const S = await player('Avci', { xp: 6000, cash: 100000 });
const shootBot = async (botNick, realTarget) => {
  const t = await one(`select id from players where nick = $1`, [botNick]);
  await ready(S); await ready(t);
  await db.query(`update players set city_id = 'istanbul', bullets = 100000, weapon_id = 'thompson', kill_ready_at = now() where id = $1`, [S]);
  await db.query(`update players set city_id = 'istanbul', xp = 6000, bodyguards = 0, health = 100 where id = $1`, [t]);
  await db.query(`insert into detective_searches (player_id, target_id, success, city_found, ready_at, resolved) values ($1, $2, true, 'istanbul', now(), true)`, [S, t]);
  const x0 = (await get(S)).xp;
  const r = await as(S, `select shoot($1, 50000)`, [botNick]);
  assert.equal(r.killed, true, JSON.stringify(r));
  return (await get(S)).xp - x0;
};
const botNick = await one(`select p.nick from players p join bots b on b.player_id = p.id where b.family_key is null limit 1`);
const T = await player('Hedef');
const gainBot = await shootBot(botNick);
const gainReal = await shootBot('Hedef');
assert.ok(gainBot > 0 && Math.abs(gainBot - Math.floor(gainReal / 2)) <= 1, `bot ${gainBot}, gerçek ${gainReal}`);
ok('bot vuran itibarın yarısını alır');

// Sezon sonu: gerçek aktif oyuncu arttıkça botlar emekli olur; aileler yeniden kurulur
await db.exec(`update game_settings set value = 5 where key = 'bots_retire_per_real'`);   // 4 gerçek aktif → 20 emekli
await db.exec(`select reset_world()`);
assert.equal(await one(`select count(*)::int from bots`), 10);
assert.equal(await one(`select count(*)::int from bots where family_key is null`), 0, 'önce ailesizler gider');
assert.ok(await one(`select count(*)::int from bot_families bf join families f on f.id = bf.family_id`) >= 1);
assert.equal(await one(`select count(*)::int from players p join bots b on b.player_id = p.id
  join bot_families bf on bf.key = b.family_key where bf.family_id is not null and p.family_id is distinct from bf.family_id`), 0);
assert.ok(await one(`select count(*)::int from players where nick = 'Gercek'`), 'gerçek oyuncular yerinde');
ok('sezon sonunda botlar azalır, kalan aileler yeniden kurulur');

done('bots');
