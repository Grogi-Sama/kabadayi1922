-- 043: Sezon geçişi canlıda takıldı (26 Kasım). Supabase, API'den gelen isteklerde WHERE'siz DELETE/UPDATE'i
-- engelliyor (pg_safeupdate; sadece SQL Editor'de serbest). Sezon sonu dünyayı sıfırlarken WHERE'siz sorgu
-- çalıştırdığı için get_state "DELETE requires a WHERE clause" hatası veriyor ve oyun kimse için açılmıyordu.
-- Çözüm: sıfırlama zincirindeki her DELETE/UPDATE'e açık "where true". İçerik aynı. Tekrar çalıştırılabilir.

-- 010'daki taban (021'de reset_world_men adını aldı)
create or replace function reset_world_men() returns void
language plpgsql as $$
begin
  delete from bj_games where true; delete from lottery_tickets where true; delete from market_listings where true;
  delete from race_entries where true; delete from races where true; delete from crew_members where true; delete from crews where true;
  delete from player_cooldowns where true; delete from bounties where true; delete from detective_searches where true; delete from kill_loot where true;
  delete from player_cars where true; delete from player_goods where true; delete from family_applications where true;
  update city_bullets set owner_family = null, stock = 1500, price = 6, restocked_at = now() where true;
  update spots set owner_family = null, defense = 0, collected_at = now(), protected_until = now() where true;
  update players set family_id = null, family_role = null where true;
  delete from families where true;
  update players set
    city_id = 'istanbul', cash = setting('start_cash'), bank = 0, xp = 0, bullets = 0, health = 100,
    weapon_id = null, bodyguards = 0, kill_skill = 0, transport_id = 'vapur', race_form = 0,
    kills = 0, deaths = 0, busts = 0, self_bust_left = 3, self_bust_for = null, bullets_hour_bought = 0,
    crime_ready_at = now(), car_ready_at = now(), travel_ready_at = now(), jail_until = now(),
    hospital_until = now(), kill_ready_at = now(), bust_ready_at = now(), practice_ready_at = now(),
    casino_ready_at = now(), hideout_until = now(), proposal_to = null
  where true;
end $$;

-- 021'deki adamlar (027'de reset_world_trade adını aldı)
create or replace function reset_world_trade() returns void
language plpgsql as $$
begin
  delete from player_men where true;
  perform reset_world_men();
  update players set men_paid_at = now() where true;
end $$;

-- 027'deki ticaret puanı (041'de reset_world_skills adını aldı)
create or replace function reset_world_skills() returns void
language plpgsql as $$
begin
  perform reset_world_trade();
  update players set trade_xp = 0 where true;
end $$;

-- 041'deki yetenekler
create or replace function reset_world() returns void
language plpgsql as $$
begin
  perform reset_world_skills();
  delete from player_skills where true;
end $$;
