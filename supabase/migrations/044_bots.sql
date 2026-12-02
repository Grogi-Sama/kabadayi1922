-- 044: Yapay oyuncular (botlar). Oyunun ilk günlerinde şehirler boş görünmesin diye ~30 bot ve 5 bot ailesi.
-- • Botlar gerçek oyuncu satırıdır (players), sadece "bots" tablosunda işaretlidir; istemciye bu işaret gitmez.
--   Giriş kayıtlarının e-postası/şifresi yoktur, kimse bot hesabına giremez.
-- • Her botun bir çalışma saati vardır (o saatlerde çevrimiçi görünür) ve kendi hızında itibar/para kazanır.
--   Hız, sezon sonunda en iyi botların Efendi civarında kalacağı şekilde ayarlıdır (gerçek oyuncu Paşa/Baba'ya çıkar).
-- • Bot aileleri yavaş yavaş mekân alır. Baskınların en fazla bot_aggression (%12) kadarı gerçek oyuncu mekânına gider;
--   aynı gerçek aileye 24 saatte en fazla bir bot baskını. Botlar oyuncu vurmaz, sohbete yazmaz, mesaja cevap vermez.
-- • Bot ailesine başvuru bir süre sonra "adam almıyoruz" diye reddedilir.
-- • Bot vurulabilir; vuran normal itibarın yarısını alır, cebinden az para çıkar (botlar parayı bankada tutar).
-- • Sezon sonunda gerçek aktif oyuncu arttıkça botların bir kısmı emekli olur (kendiliğinden azalır).
-- • Bütün iş get_state içinde, en fazla 10 dakikada bir; hata olursa oyunu etkilemez. Tekrar çalıştırılabilir.

insert into game_settings values
  ('bots_enabled',          0),      -- canlıda bu dosyanın sonunda açılır (testlerde kapalı kalır)
  ('bots_max',             30),
  ('bots_retire_per_real', 0.5),     -- sezon sonunda: son 7 günde aktif her gerçek oyuncu için 0,5 bot emekli
  ('bot_aggression',     0.12),      -- bot baskınlarının en fazla bu kadarı gerçek oyuncu mekânına
  ('bot_raid_per_h',     0.12),      -- bir bot ailesinin saatte baskın yapma ihtimali (lideri çevrimiçiyken)
  ('bot_spot_cap',          7),      -- bot ailelerinin toplam en fazla mekânı (fabrika hariç)
  ('bot_tick_min',         10),
  ('bot_spot_defense',   1500)       -- bot mekânının barikatı en az bu kadar tutulur
on conflict (key) do nothing;

create table if not exists bot_families (
  key       text primary key,
  name      text not null,
  alt_name  text not null,          -- asıl ad başka aileye aitse
  crest     int  not null,
  family_id bigint references families(id) on delete set null
);
create table if not exists bots (
  player_id    uuid primary key references players(id) on delete cascade,
  family_key   text references bot_families(key),
  role         text,
  pace         int  not null,          -- aktif saat başına ham itibar
  active_start int  not null,          -- UTC saat (İstanbul = UTC+3)
  active_len   int  not null,
  last_tick    timestamptz not null default now()
);
create table if not exists bot_state (id int primary key default 1 check (id = 1), tick_at timestamptz not null default now() - interval '1 day');
insert into bot_state values (1, now() - interval '1 day') on conflict do nothing;
create table if not exists bot_raid_log (family_id bigint not null, at timestamptz not null default now());
alter table bot_families enable row level security;
alter table bots         enable row level security;
alter table bot_state    enable row level security;
alter table bot_raid_log enable row level security;

create or replace function is_bot(pid uuid) returns boolean
language sql stable as $$ select exists (select 1 from bots where player_id = pid) $$;

-- [t0, t1) aralığında botun çalışma saatine denk gelen saat
create or replace function bot_active_hours(b bots, t0 timestamptz, t1 timestamptz) returns numeric
language sql stable as $$
  select coalesce(sum(greatest(0, extract(epoch from
           least(t1, d + make_interval(hours => b.active_start + b.active_len))
         - greatest(t0, d + make_interval(hours => b.active_start))))), 0) / 3600.0
  from generate_series(date_trunc('day', t0 at time zone 'UTC') at time zone 'UTC' - interval '1 day',
                       date_trunc('day', t1 at time zone 'UTC') at time zone 'UTC', interval '1 day') d
$$;

create or replace function bot_online(b bots) returns boolean
language sql stable as $$ select bot_active_hours(b, now() - interval '1 minute', now()) > 0 $$;

-- Botu [t0, t1) arasında oynamış gibi ilerletir
create or replace function bot_advance(b bots, t0 timestamptz, t1 timestamptz) returns void
language plpgsql as $$
declare p players; h numeric; step numeric; x int; raw numeric := 0; rk int; fcity text;
begin
  select * into p from players where id = b.player_id for update;
  if p.id is null then return; end if;
  t0 := greatest(t0, t1 - interval '35 days');
  h := bot_active_hours(b, t0, t1);
  if p.hospital_until > now() or p.jail_until > now() then h := h * 0.5; end if;
  x := p.xp;
  while h > 0 loop
    step := least(1, h);
    x := x + xp_gain(x, round(b.pace * step * (0.6 + random() * 0.8))::int);
    raw := raw + b.pace * step;
    h := h - step;
  end loop;
  rk := rank_of(x);
  update players set xp = x,
    cash = least(cash + floor(raw * 0.6)::bigint, 1500 + 400 * rk),
    bank = bank + floor(raw * 5)::bigint,
    weapon_id = case when rk >= 6 then 'thompson' when rk >= 4 then 'pompali' when rk >= 2 then 'tabanca' else weapon_id end,
    bodyguards = greatest(bodyguards, case when rk >= 7 then 3 when rk >= 5 then 2 when rk >= 4 then 1 else 0 end),
    bullets = greatest(bullets, 200 + 100 * rk),
    kills = kills + case when rk >= 3 and random() < raw / b.pace * 0.02 then 1 else 0 end,
    trade_xp = trade_xp + floor(raw * 0.02)::int,
    last_seen = case when bot_online(b) then now() - make_interval(secs => floor(random() * 240)::int) else last_seen end
  where id = p.id;
  -- arada şehir değiştirir (aile botu çoğunlukla ailesinin mekânı olan şehirde)
  if random() < raw / b.pace * 0.1 and p.hospital_until <= now() and p.jail_until <= now() then
    select s.city_id into fcity from spots s where p.family_id is not null and s.owner_family = p.family_id order by random() limit 1;
    if fcity is null or random() < 0.4 then select id into fcity from cities order by random() limit 1; end if;
    update players set city_id = fcity where id = p.id;
  end if;
  update bots set last_tick = t1 where player_id = b.player_id;
end $$;

-- Bot ailelerinin var olduğundan ve üyelerin yerinde olduğundan emin ol (sezon başında aileler silinir)
create or replace function bot_ensure_families() returns void
language plpgsql as $$
declare bf bot_families; fid bigint; n int; nm text;
begin
  for bf in select * from bot_families loop
    select count(*) into n from bots where family_key = bf.key;
    if n < 2 then
      update players set family_id = null, family_role = null where id in (select player_id from bots where family_key = bf.key);
      continue;
    end if;
    fid := bf.family_id;
    if fid is null or not exists (select 1 from families where id = fid) then
      fid := null;
      foreach nm in array array[bf.name, bf.alt_name] loop
        if not exists (select 1 from families where lower(name) = lower(nm)) then
          insert into families (name, crest, bank) values (nm, bf.crest, 40000 + floor(random() * 120000)) returning id into fid;
          exit;
        end if;
      end loop;
      update bot_families set family_id = fid where key = bf.key;
      if fid is null then continue; end if;
    end if;
    update players pl set family_id = fid, family_role = b.role from bots b
     where b.player_id = pl.id and b.family_key = bf.key and (pl.family_id is distinct from fid or pl.family_role is distinct from b.role);
    -- Don emekli olduysa en kıdemli rol Don olur
    if not exists (select 1 from players where family_id = fid and family_role = 'don') then
      update players set family_role = 'don' where id = (select id from players where family_id = fid
        order by array_position(array['sottocapo', 'consigliere', 'capo', 'asker'], family_role), xp desc limit 1);
    end if;
  end loop;
end $$;

-- Botu taklit ederek oyuncu işlemini çağırır (aynı kurallar, aynı mesajlar), sonra çağıranın kimliğine döner
create or replace function bot_raid(bid uuid, p_spot int, p_bullets int) returns jsonb
language plpgsql as $$
declare old_sub text := current_setting('request.jwt.claim.sub', true); old_test text := current_setting('test.uid', true); r jsonb;
begin
  perform set_config('request.jwt.claim.sub', bid::text, true);
  perform set_config('test.uid', bid::text, true);
  begin
    r := raid_spot(p_spot, p_bullets);
  exception when others then
    r := jsonb_build_object('ok', false, 'msg', sqlerrm);
  end;
  perform set_config('request.jwt.claim.sub', coalesce(old_sub, ''), true);
  perform set_config('test.uid', coalesce(old_test, ''), true);
  return r;
end $$;

-- Baskına girecek adamlar (rütbeye göre)
create or replace function bot_arm(bid uuid) returns int
language plpgsql as $$
declare rk int := (select rank_of(xp) from players where id = bid); n int; nb int;
begin
  n := least(12, 4 + rk);
  delete from player_men where player_id = bid and spot_id is null;
  insert into player_men (player_id, type_id, ready_at)
    select bid, case when rk >= 3 and i % 3 = 0 then 'nisanci' when rk >= 1 and i % 2 = 0 then 'fedai' else 'zorba' end,
           now() - interval '1 minute'
    from generate_series(1, n) i;
  update players set men_paid_at = now() where id = bid;
  nb := 1000 + 300 * rk;
  update players set bullets = greatest(bullets, nb) where id = bid;
  return nb;
end $$;

create or replace function bot_family_raids(hours numeric) returns void
language plpgsql as $$
declare bf bot_families; f families; lead uuid; tgt spots; real_target boolean; bullets int; r jsonb; bot_spots int;
begin
  for bf in select * from bot_families where family_id is not null order by random() loop
    select * into f from families where id = bf.family_id;
    if f.id is null or f.raid_ready_at > now() then continue; end if;
    if random() >= 1 - power(1 - setting('bot_raid_per_h'), hours) then continue; end if;
    select b.player_id into lead from bots b join players p on p.id = b.player_id
     where p.family_id = f.id and p.family_role in ('don', 'sottocapo', 'capo') and bot_online(b)
       and p.hospital_until <= now() and p.jail_until <= now() and coalesce(p.banned_until, now()) <= now()
     order by random() limit 1;
    if lead is null then continue; end if;

    select count(*) into bot_spots from spots where kind <> 'fabrika'
      and owner_family in (select family_id from bot_families where family_id is not null);
    tgt := null; real_target := false;
    if random() < setting('bot_aggression') then
      select s.* into tgt from spots s
       where s.kind <> 'fabrika' and s.owner_family is not null and s.protected_until <= now()
         and s.owner_family not in (select family_id from bot_families where family_id is not null)
         and not exists (select 1 from bot_raid_log l where l.family_id = s.owner_family and l.at > now() - interval '24 hours')
       order by random() limit 1;
      real_target := tgt.id is not null;
    elsif bot_spots < setting('bot_spot_cap') then
      select * into tgt from spots where kind <> 'fabrika' and owner_family is null and protected_until <= now() order by random() limit 1;
    elsif random() < 0.3 then
      select * into tgt from spots where kind <> 'fabrika' and protected_until <= now() and owner_family <> f.id
         and owner_family in (select family_id from bot_families where family_id is not null)
       order by random() limit 1;
    end if;
    if tgt.id is null then continue; end if;

    update players set city_id = tgt.city_id where id = lead;
    bullets := bot_arm(lead);
    if real_target then insert into bot_raid_log (family_id) values (tgt.owner_family); end if;
    r := bot_raid(lead, tgt.id, bullets);
    if coalesce((r->>'success')::boolean, false) then
      update spots set defense = least(setting('spot_defense_cap')::int, defense + setting('bot_spot_defense')::int) where id = tgt.id;
      insert into player_men (player_id, type_id, ready_at, spot_id)
        select lead, 'zorba', now(), tgt.id from generate_series(1, 2);
    end if;
  end loop;
  delete from bot_raid_log where at < now() - interval '3 days';
end $$;

-- Bot ailesine yapılan başvuruyu bir süre sonra geri çevir
create or replace function bot_reject_applications() returns void
language plpgsql as $$
declare a record;
  lines text[] := array['Şu an adam almıyoruz, kadromuz dolu.', 'Yeterince adamımız var. Sonra bir daha sor.',
    'Seni daha tanımıyoruz delikanlı. Şimdilik olmaz.', 'Kapımız şimdilik kapalı; adam almıyoruz.',
    'Bu ara yeni adam almıyoruz. Kendine başka kapı bul.'];
begin
  for a in select fa.player_id, f.name from family_applications fa join families f on f.id = fa.family_id
            where fa.family_id in (select family_id from bot_families where family_id is not null)
              and fa.created_at < now() - make_interval(mins => 15 + abs(hashtext(fa.player_id::text)) % 75) loop
    delete from family_applications where player_id = a.player_id;
    perform log_event(a.player_id, a.name || ' ailesinden cevap: “' || lines[1 + abs(hashtext(a.player_id::text || a.name)) % array_length(lines, 1)] || '”');
  end loop;
end $$;

create or replace function bot_tick() returns void
language plpgsql as $$
declare st bot_state; b bots; hours numeric;
begin
  if setting('bots_enabled') <> 1 then return; end if;
  select * into st from bot_state where id = 1;
  if st.tick_at > now() - make_interval(mins => setting('bot_tick_min')::int) then return; end if;
  if not pg_try_advisory_xact_lock(43043) then return; end if;
  update bot_state set tick_at = now() where id = 1;
  hours := least(24, extract(epoch from now() - st.tick_at) / 3600.0);
  perform bot_ensure_families();
  for b in select * from bots loop
    perform bot_advance(b, b.last_tick, now());
  end loop;
  -- bot mekânlarının barikatını ayakta tut, serseri baskınlarından sonra toparlansın
  update spots set defense = setting('bot_spot_defense')::int
   where defense < setting('bot_spot_defense') and kind <> 'fabrika'
     and owner_family in (select family_id from bot_families where family_id is not null);
  perform bot_family_raids(hours);
  perform bot_reject_applications();
end $$;

-- ─────────────── İlk kurulum ───────────────
create or replace function bot_seed() returns int
language plpgsql as $$
declare r record; uid uuid; made int := 0; started timestamptz; b bots; s spots; bf bot_families;
begin
  if exists (select 1 from bots) then return 0; end if;
  insert into bot_families values
    ('kasimpasa', 'Kasımpaşalılar',  'Kasımpaşa Takımı', 1, null),
    ('demirkiran', 'Demirkıran',     'Demirkıranlar',    2, null),
    ('gecekuslari', 'Gece Kuşları',  'Gece Kuşu Çetesi', 3, null),
    ('karafes', 'Kara Fes',          'Kara Fesliler',    4, null),
    ('rumeli', 'Rumeli Kurtları',    'Rumeli Takımı',    5, null)
  on conflict (key) do nothing;
  select coalesce(min(starts_at), now()) into started from seasons where not ended;
  for r in select * from (values
    -- nick, cinsiyet, portre, aile, rol, hız, başlangıç saati (UTC), süre
    ('NuriBaba',      'e', 1, 'kasimpasa',   'don',         430, 16, 4),
    ('TopalSefer',     'e', 2, 'kasimpasa',   'sottocapo',   300, 17, 3),
    ('karamurat',    'e', 3, 'kasimpasa',   'capo',        260, 18, 3),
    ('HamdiKaptan',   'e', 4, 'kasimpasa',   'asker',       170, 6,  2),
    ('KopukAli',      'e', 2, 'kasimpasa',   'asker',       140, 19, 3),
    ('DemirciHalil',  'e', 4, 'demirkiran',  'don',         470, 15, 4),
    ('SarrafHilmi',   'e', 1, 'demirkiran',  'consigliere', 280, 9,  3),
    ('TilkiRiza',      'e', 3, 'demirkiran',  'capo',        250, 20, 3),
    ('NazlıHanım',    'k', 5, 'demirkiran',  'capo',        230, 17, 3),
    ('BıçkınCemo',    'e', 2, 'demirkiran',  'asker',       160, 21, 2),
    ('Mahpeyker',      'k', 6, 'gecekuslari', 'don',         450, 19, 4),
    ('SessizKemal',   'e', 1, 'gecekuslari', 'sottocapo',   290, 20, 3),
    ('FenerZeki',     'e', 3, 'gecekuslari', 'capo',        240, 18, 3),
    ('PeriLeyla',     'k', 7, 'gecekuslari', 'asker',       180, 21, 2),
    ('gecebekcisi',    'e', 4, 'gecekuslari', 'asker',       130, 22, 2),
    ('FesliKadir',    'e', 2, 'karafes',     'don',         410, 14, 4),
    ('Haydo',     'e', 3, 'karafes',     'capo',        270, 17, 3),
    ('BeyogluKedisi', 'k', 8, 'karafes',     'consigliere', 220, 18, 3),
    ('Zeybek',       'e', 4, 'karafes',     'asker',       190, 16, 2),
    ('Kumkapılı',      'e', 1, 'karafes',     'asker',       150, 7,  2),
    ('RumeliSelim',   'e', 3, 'rumeli',      'don',         440, 17, 4),
    ('KurtDavut',     'e', 4, 'rumeli',      'sottocapo',   310, 18, 3),
    ('SultanCemile',  'k', 5, 'rumeli',      'capo',        240, 15, 3),
    ('KarayelMete',   'e', 2, 'rumeli',      'asker',       180, 19, 2),
    ('Hayalet',        'e', 1, 'rumeli',      'asker',       120, 23, 2),
    ('CebiDelik',     'e', 3, null,          null,          110, 18, 2),
    ('YorgunFehmi',   'e', 4, null,          null,           90, 10, 2),
    ('AfetNur',       'k', 6, null,          null,          200, 19, 3),
    ('sinsi',       'e', 2, null,          null,          160, 20, 2),
    ('KunduracıRuhi', 'e', 1, null,          null,          100, 8,  2)
  ) v(nick, gender, avatar, fam, role, pace, st, len) loop
    if made >= setting('bots_max') then exit; end if;
    if exists (select 1 from players where lower(nick) = lower(r.nick)) then continue; end if;
    uid := gen_random_uuid();
    insert into auth.users (id) values (uid);
    insert into players (id, nick, cash, gender, avatar, created_at, last_seen)
      values (uid, r.nick, setting('start_cash'), r.gender, r.avatar,
              least(now(), started + make_interval(mins => floor(random() * 2880)::int)), now() - interval '2 hours');
    insert into bots (player_id, family_key, role, pace, active_start, active_len, last_tick)
      values (uid, r.fam, r.role, r.pace, r.st, r.len, started);
    made := made + 1;
  end loop;
  -- sezonun başından beri oynuyorlarmış gibi
  for b in select * from bots loop perform bot_advance(b, b.last_tick, now()); end loop;
  perform bot_ensure_families();
  -- her bot ailesi bir mekânla başlar
  for bf in select * from bot_families where family_id is not null loop
    select * into s from spots where kind <> 'fabrika' and owner_family is null order by random() limit 1;
    exit when s.id is null;
    update spots set owner_family = bf.family_id, defense = setting('bot_spot_defense')::int, collected_at = now() where id = s.id;
  end loop;
  return made;
end $$;

-- ─────────────── Sezon sonu: gerçek oyuncu arttıkça botlar emekli olur ───────────────
create or replace function bot_retire() returns int
language plpgsql as $$
declare want int; have int; real_active int; gone int := 0;
begin
  select count(*) into have from bots;
  select count(*) into real_active from players p where not exists (select 1 from bots b where b.player_id = p.id)
    and p.last_seen > now() - interval '7 days';
  want := greatest(0, least(setting('bots_max')::int, floor(setting('bots_max') - real_active * setting('bots_retire_per_real'))::int));
  if have > want then
    with gone_ids as (
      select b.player_id from bots b
       order by (b.family_key is null) desc, array_position(array['asker', 'capo', 'consigliere', 'sottocapo', 'don'], b.role), random()
       limit have - want)
    delete from auth.users where id in (select player_id from gone_ids);
    get diagnostics gone = row_count;
  end if;
  update bots set last_tick = now() where true;   -- Supabase API WHERE'siz UPDATE'e izin vermez
  return gone;
end $$;

do $$ begin
  if not exists (select 1 from pg_proc where proname = 'reset_world_bots') then alter function reset_world() rename to reset_world_bots; end if;
  if not exists (select 1 from pg_proc where proname = 'state_bots') then alter function get_state() rename to state_bots; end if;
  if not exists (select 1 from pg_proc where proname = 'shoot_bots') then alter function shoot(text, int) rename to shoot_bots; end if;
  if not exists (select 1 from pg_proc where proname = 'admin_overview_bots') then alter function admin_overview() rename to admin_overview_bots; end if;
end $$;

create or replace function reset_world() returns void
language plpgsql as $$
begin
  perform reset_world_bots();
  if exists (select 1 from bots) then
    perform bot_retire();
    update bot_families set family_id = null where true;
    perform bot_ensure_families();
  end if;
end $$;

create or replace function get_state() returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  begin
    perform bot_tick();
  exception when others then
    raise warning 'bot_tick: %', sqlerrm;   -- botlardaki bir hata oyunu durdurmasın
  end;
  return state_bots();
end $$;

-- Bot vurana itibarın yarısı (bot avlayarak yükselmek kolay olmasın)
create or replace function shoot(p_nick text, p_bullets int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; tid uuid; x0 int; x1 int;
begin
  select id into tid from players where lower(nick) = lower(p_nick);
  if tid is null or not is_bot(tid) then return shoot_bots(p_nick, p_bullets); end if;
  select xp into x0 from players where id = auth.uid();
  r := shoot_bots(p_nick, p_bullets);
  if coalesce((r->>'killed')::boolean, false) then
    select xp into x1 from players where id = auth.uid();
    if x1 > x0 then update players set xp = xp - (x1 - x0) / 2 where id = auth.uid(); end if;
  end if;
  return r;
end $$;

-- Yönetim özeti gerçek oyuncuyu saysın; bot sayısı ayrıca
create or replace function admin_overview() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  return admin_overview_bots() || jsonb_build_object(
    'players', (select count(*) from players p where not is_bot(p.id)),
    'online', (select count(*) from players p where last_seen > now() - interval '5 minutes' and not is_bot(p.id)),
    'active_24h', (select count(*) from players p where last_seen > now() - interval '24 hours' and not is_bot(p.id)),
    'bots', (select count(*) from bots));
end $$;

select apply_grants();

-- Canlı Supabase'de botları aç ve kur (yerel testlerde bu roller yok, botlar kapalı kalır)
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    update game_settings set value = 1 where key = 'bots_enabled';
    perform bot_seed();
  end if;
end $$;
