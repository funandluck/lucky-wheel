-- Update 19 (POKER project, after upgrade-18.sql). Safe to run again.
-- Solde Carré: "Change card" gives an easy card (2, 3, Q, K or A) more often when the player is losing:
--   lost less than 50 chips: 10 in 100   (player wins the double up about 30 in 100)
--   lost 50:  20 in 100  (about 36)       lost 100: 25 in 100 (about 39)
--   lost 150: 30 in 100  (about 41)       lost 200: 35 in 100 (about 44)
--   lost 250 or more: 40 in 100 (about 46), it stops there.
-- "Lost" = chips lost in Solde Carré since the player started playing (chips put in count as his own).
-- It goes back to 10 when he cashes out, leaves the game, or does not play for 10 minutes.
-- The player sees his own number under the SMALL / BIG buttons.

alter table public.machines add column if not exists lref numeric(16,4);   -- what he had (plus chips put in) at the start
alter table public.machines add column if not exists lat  timestamptz;     -- his last move

-- chips lost right now (read only); a double up on the table still counts as his
create or replace function public.solde_loss(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case when m.lref is null or m.lat is null or now() - m.lat > interval '10 minutes' then 0
                else greatest(0, m.lref - m.score - coalesce((select g.sc_stake from games g where g.user_id = p_uid and g.game = 'solde' and g.sc_base is not null), 0)) end
    from machines m where m.user_id = p_uid and m.game = 'solde'), 0) $$;

-- a move: start counting again after 10 minutes without playing
create or replace function public.solde_touch(p_uid uuid) returns void
language sql security definer set search_path = public as $$
  update machines set lref = case when lref is null or lat is null or now() - lat > interval '10 minutes'
                                  then score + coalesce((select g.sc_stake from games g where g.user_id = p_uid and g.game = 'solde' and g.sc_base is not null), 0)
                                  else lref end,
                      lat = now()
   where user_id = p_uid and game = 'solde' $$;

create or replace function public.solde_easy_rate(p_loss numeric) returns float
language sql immutable as $$
  select case when p_loss < 50 then 0.10 else least(0.40, 0.20 + floor((p_loss - 50) / 50) * 0.05) end $$;

create or replace function public.solde_win_rate(p_easy float) returns int
language sql immutable as $$
  select case when p_easy < 0.15 then 30 when p_easy < 0.225 then 36 when p_easy < 0.275 then 39
              when p_easy < 0.325 then 41 when p_easy < 0.375 then 44 else 46 end $$;

-- leaving the game: back to 10
create or replace function public.solde_leave() returns void
language sql security definer set search_path = public as $$
  update machines set lref = null, lat = null where user_id = auth.uid() and game = 'solde' $$;
revoke all on function public.solde_loss(uuid), public.solde_touch(uuid) from public, anon, authenticated;
revoke all on function public.solde_leave() from public, anon;
grant execute on function public.solde_leave() to authenticated;

create or replace function public.solde_state(g public.games) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('base', g.sc_base, 'cards', to_jsonb(coalesce(g.sc_cards, '{}')), 'stake', g.sc_stake,
    'score', my_score('solde'), 'can_next', g.sc_base is not null and not solde_full(g),
    'can_collect', g.sc_base is not null and not solde_must_open(g),
    'changes_left', greatest(0, 2 - coalesce(g.sc_chg, 0)),
    'win_rate', solde_win_rate(solde_easy_rate(solde_loss(g.user_id))),
    'bonus', (select jsonb_build_object('fh', fh, 'foak', foak) from bonus where id = 1)) $$;

create or replace function public.solde_change() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g public.games; d int[]; c int; n int; easy float;
begin
  select * into g from games where user_id = auth.uid() for update;
  if not found or g.sc_base is null or g.game <> 'solde' then raise exception 'no_double'; end if;
  if coalesce(g.sc_chg, 0) >= 2 then raise exception 'no_changes_left'; end if;
  perform solde_touch(g.user_id);
  easy := solde_easy_rate(solde_loss(g.user_id));
  d := solde_deck(coalesce(g.sc_cards, '{}') || g.sc_base);
  if random() < easy then
    c := (select v from unnest(d) v where v/10 in (2,3,12,13,14) limit 1);
  else
    c := (select v from unnest(d) v where v/10 between 4 and 11 limit 1);
  end if;
  c := coalesce(c, d[1]);
  n := coalesce(array_length(g.sc_cards, 1), 1);
  update games set sc_base = c,
                   sc_cards = coalesce(g.sc_cards[1:n-1], '{}') || c,
                   sc_chg = coalesce(g.sc_chg, 0) + 1
   where user_id = g.user_id returning * into g;
  return solde_state(g) || jsonb_build_object('changed', c);
end $$;
revoke all on function public.solde_change() from public, anon;
grant execute on function public.solde_change() to authenticated;

-- deal, SMALL/BIG, chips in, cash out: keep the count
do $$
declare src text; n text;
begin
  src := pg_get_functiondef('public.deal(numeric,text)'::regprocedure);
  if position('solde_touch' in src) = 0 then
    n := replace(src, '  update machines set score = score - p_bet where user_id = me.id and game = p_game;',
                      '  if p_game = ''solde'' then perform solde_touch(me.id); end if;' || chr(10) ||
                      '  update machines set score = score - p_bet where user_id = me.id and game = p_game;');
    if n = src then raise exception 'deal: line not found'; end if;
    execute n;
  end if;

  src := pg_get_functiondef('public.solde_next(text)'::regprocedure);
  if position('solde_touch' in src) = 0 then
    n := replace(src, '  if solde_full(g) then raise exception ''collect_first''; end if;',
                      '  if solde_full(g) then raise exception ''collect_first''; end if;' || chr(10) || '  perform solde_touch(g.user_id);');
    if n = src then raise exception 'solde_next: line not found'; end if;
    execute n;
  end if;

  src := pg_get_functiondef('public.load_chips(text,numeric)'::regprocedure);
  if position('solde_touch' in src) = 0 then
    n := replace(src, '  update profiles set credits = credits - p_amount where id = me.id;',
                      '  if p_game = ''solde'' then perform solde_touch(me.id); end if;' || chr(10) ||
                      '  update profiles set credits = credits - p_amount where id = me.id;');
    n := replace(n, '  if p_game = ''solde'' then' || chr(10) || '    update bonus',
                    '  if p_game = ''solde'' then' || chr(10) ||
                    '    update machines set lref = coalesce(lref, 0) + p_amount, lat = now() where user_id = me.id and game = ''solde'';' || chr(10) ||
                    '    update bonus');
    if position('lref = coalesce' in n) = 0 or position('solde_touch' in n) = 0 then raise exception 'load_chips: line not found'; end if;
    execute n;
  end if;

  src := pg_get_functiondef('public.cash_out(text)'::regprocedure);
  if position('lref = null' in src) = 0 then
    n := replace(src, '  update machines set score = 0 where user_id = me.id and game = p_game;',
                      '  update machines set score = 0, lref = null, lat = null where user_id = me.id and game = p_game;');
    if n = src then raise exception 'cash_out: line not found'; end if;
    execute n;
  end if;
end $$;
