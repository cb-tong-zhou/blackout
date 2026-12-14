-- ============================================================
-- BLACKOUT server-side dealer (v3: per-player card privacy)
--  • Deck, dealer hole card AND every player's hand live in
--    room_secrets — clients can NEVER read that table
--    (revoke + RLS deny-all).
--  • All actions run inside SECURITY DEFINER RPCs that lock the
--    room row, so two players can never clobber each other.
--  • Every RPC returns the PUBLIC state + the CALLER's own hand
--    only. Other players appear as face-down cards (count) plus
--    their running total, like reading the table.
-- ============================================================

-- ---------- secrets table ----------
create table if not exists public.room_secrets (
  code text primary key references public.rooms(code) on delete cascade,
  secret jsonb not null default '{"deck": [], "dealer": [], "hands": {}}'::jsonb
);
alter table public.room_secrets enable row level security;
revoke all on public.room_secrets from anon, authenticated;
-- (no policies: clients are denied; SECURITY DEFINER functions bypass)

-- clients may read rooms (for realtime) but never write — the house writes
revoke insert, update, delete on public.rooms from anon, authenticated;

drop function if exists public.bj_value(jsonb);
drop function if exists public.bj_fresh_deck();
drop function if exists public.bj_advance(jsonb, jsonb);
drop function if exists public.bj_save(text, jsonb, jsonb);
drop function if exists public.blackout_create(text, text, text);
drop function if exists public.blackout_join(text, text, text);
drop function if exists public.blackout_bet(text, text, int);
drop function if exists public.blackout_clear(text, text);
drop function if exists public.blackout_deal(text, text);
drop function if exists public.blackout_hit(text, text);
drop function if exists public.blackout_stand(text, text);
drop function if exists public.blackout_restart(text, text);
drop function if exists public.blackout_leave(text, text);
drop function if exists public.blackout_state(text, text);

-- ---------- hand value helper ----------
create or replace function public.bj_value(cards jsonb)
returns jsonb language plpgsql immutable as $$
declare
  v int := 0; aces int := 0; c jsonb; r text;
begin
  if cards is null then
    return jsonb_build_object('total', 0, 'soft', false, 'bust', false);
  end if;
  for c in select x from jsonb_array_elements(cards) as x loop
    r := c->>'rank';
    v := v + case r when 'A' then 11 when 'J' then 10 when 'Q' then 10 when 'K' then 10 else r::int end;
    if r = 'A' then aces := aces + 1; end if;
  end loop;
  while v > 21 and aces > 0 loop v := v - 10; aces := aces - 1; end loop;
  return jsonb_build_object('total', v, 'soft', (aces > 0 and v <= 21), 'bust', (v > 21));
end $$;

-- ---------- jsonb_set wrapper: paths written as 'a,b,c' text ----------
create or replace function public.bj_set(target jsonb, p_path text, v jsonb)
returns jsonb language sql immutable as $$
  select jsonb_set(target, string_to_array(trim(both '{}' from p_path), ','), v);
$$;

-- ---------- fresh shuffled 52-card deck ----------
create or replace function public.bj_fresh_deck()
returns jsonb language sql volatile as $$
  select coalesce(jsonb_agg(t order by rnd), '[]'::jsonb)
  from (
    select jsonb_build_object('rank', r, 'suit', s) as t, random() as rnd
    from (values ('A'),('2'),('3'),('4'),('5'),('6'),('7'),('8'),('9'),('10'),('J'),('Q'),('K')) ranks(r),
         (values ('♠'),('♥'),('♦'),('♣')) suits(s)
  ) x;
$$;

-- ---------- advance turn; dealer plays + settle when everyone done ----------
create or replace function public.bj_advance(st jsonb, sec jsonb, out o_state jsonb, out o_secret jsonb)
language plpgsql as $$
declare
  seats text[]; i int; from_i int; pid text; idx int; card jsonb; dv jsonb; hv jsonb;
  p jsonb; ret numeric; net numeric; natural_b bool;
begin
  o_state := st; o_secret := sec;

  select coalesce(array_agg(k order by ord), '{}') into seats
  from jsonb_array_elements_text(o_state->'seats') with ordinality t(k, ord);

  from_i := coalesce(array_position(seats, o_state->>'currentTurn'), 0);
  for i in from_i + 1 .. coalesce(array_length(seats, 1), 0) loop
    if (o_state->'players'->seats[i]->>'status') = 'playing' then
      o_state := jsonb_set(o_state, '{currentTurn}', to_jsonb(seats[i]));
      return;                       -- next player's turn
    end if;
  end loop;

  -- everyone done: the house plays to 17+
  loop
    dv := bj_value(o_secret->'dealer');
    exit when (dv->>'total')::int >= 17 or jsonb_array_length(o_secret->'deck') = 0;
    idx := jsonb_array_length(o_secret->'deck') - 1;
    card := jsonb_set(o_secret->'deck'->idx, '{id}', to_jsonb(o_state->>'code' || '-d' || jsonb_array_length(o_secret->'dealer')));
    o_secret := jsonb_set(o_secret, '{dealer}', (o_secret->'dealer') || jsonb_build_array(card));
    o_secret := jsonb_set(o_secret, '{deck}', (o_secret->'deck') - idx);
  end loop;

  -- reveal the house hand and settle every dealt seat
  o_state := jsonb_set(o_state, '{dealer}', o_secret->'dealer');
  dv := bj_value(o_secret->'dealer');
  for pid in select k from jsonb_each(o_secret->'hands') as e(k, v) loop
    p := o_state->'players'->pid;
    if p is null then continue; end if;
    hv := bj_value(o_secret->'hands'->pid);
    natural_b := (p->>'status') = 'blackjack';
    ret := 0;
    if natural_b and (o_state->'dealerBJ')::bool then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"push"'); ret := (p->>'bet')::numeric;
    elsif natural_b then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"blackjack"'); ret := floor((p->>'bet')::numeric * 2.5);
    elsif (hv->>'bust')::bool then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"bust"'); ret := 0;
    elsif (o_state->'dealerBJ')::bool then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"lose"'); ret := 0;
    elsif (dv->>'bust')::bool or (hv->>'total')::int > (dv->>'total')::int then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"win"'); ret := (p->>'bet')::numeric * 2;
    elsif (hv->>'total')::int < (dv->>'total')::int then
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"lose"'); ret := 0;
    else
      o_state := bj_set(o_state, '{players,'||pid||',status}', '"push"'); ret := (p->>'bet')::numeric;
    end if;
    net := ret - (p->>'bet')::numeric;
    o_state := bj_set(o_state, '{players,'||pid||',net}', to_jsonb(net));
    o_state := bj_set(o_state, '{players,'||pid||',bankroll}', to_jsonb((p->>'bankroll')::numeric + ret));
  end loop;

  o_state := jsonb_set(o_state, '{phase}', '"settled"');
  o_state := jsonb_set(o_state, '{currentTurn}', 'null'::jsonb);
end $$;

-- ---------- shared persistence (bumps the state sequence number) ----------
create or replace function public.bj_save(p_code text, st jsonb, sec jsonb)
returns jsonb language sql volatile as $$
  update public.room_secrets set secret = sec where code = p_code;
  update public.rooms
    set state = jsonb_set(st, '{seq}', to_jsonb(coalesce((st->>'seq')::int, 0) + 1)), updated_at = now()
    where code = p_code
  returning state;
$$;

-- ---------- response wrapper: public state + the caller's own hand ----------
create or replace function public.bj_reply(st jsonb, sec jsonb, p_player text)
returns jsonb language sql immutable as $$
  select st || jsonb_build_object('myHand', coalesce(sec->'hands'->p_player, '[]'::jsonb));
$$;

-- ============================================================
-- player-facing actions (called via supabase.rpc)
-- ============================================================

create or replace function public.blackout_create(p_code text, p_player text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb;
begin
  -- housekeeping: drop abandoned tables (everyone closed their tab)
  delete from public.rooms where updated_at < now() - interval '12 hours';
  if exists (select 1 from public.rooms where code = p_code) then
    return jsonb_build_object('error', 'code already taken, try again');
  end if;
  st := jsonb_build_object(
    'code', p_code, 'phase', 'betting', 'round', 0, 'seq', 0,
    'seats', jsonb_build_array(p_player),
    'players', jsonb_build_object(p_player, jsonb_build_object(
      'name', left(coalesce(nullif(trim(p_name), ''), 'Player'), 14), 'isHost', true,
      'bankroll', 1000, 'bet', 0, 'status', 'waiting', 'net', null,
      'handCount', 0, 'handTotal', null)),
    'currentTurn', null,
    'dealerBJ', false, 'cardsLeft', 52, 'dealerUp', null, 'holeId', null, 'dealerCount', 0
  );
  sec := jsonb_build_object('deck', public.bj_fresh_deck(), 'dealer', '[]'::jsonb, 'hands', '{}'::jsonb, 'round', 0);
  insert into public.rooms (code, state) values (p_code, st);
  insert into public.room_secrets (code, secret) values (p_code, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_join(p_code text, p_player text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'no table with that code'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  if jsonb_array_length(st->'seats') >= 6 then return jsonb_build_object('error', 'that table is full (6 seats)'); end if;
  if (st->'players'->p_player) is not null then return public.bj_reply(st, sec, p_player); end if;

  st := jsonb_set(st, '{seats}', (st->'seats') || jsonb_build_array(p_player));
  st := jsonb_set(st, '{players}',
    jsonb_set(st->'players', ARRAY[p_player], jsonb_build_object(
      'name', left(coalesce(nullif(trim(p_name), ''), 'Player'), 14), 'isHost', false,
      'bankroll', 1000, 'bet', 0,
      'status', case when st->>'phase' = 'betting' then 'waiting' else 'watching' end,
      'net', null, 'handCount', 0, 'handTotal', null)));
  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_bet(p_code text, p_player text, p_amount int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; me jsonb; cur int;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  me := st->'players'->p_player;
  if me is null then return jsonb_build_object('error', 'take a seat first'); end if;
  if st->>'phase' <> 'betting' then return jsonb_build_object('error', 'the hand is already in play'); end if;
  if (me->>'status') = 'broke' then return jsonb_build_object('error', 'you are out of chips'); end if;
  if p_amount is null or p_amount <= 0 then return jsonb_build_object('error', 'bad amount'); end if;
  cur := coalesce((me->>'bet')::int, 0);
  if cur + p_amount > (me->>'bankroll')::int then return jsonb_build_object('error', 'not enough chips'); end if;

  st := bj_set(st, '{players,'||p_player||',bet}', to_jsonb(cur + p_amount));
  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_clear(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  if st->>'phase' <> 'betting' then return public.bj_reply(st, sec, p_player); end if;
  st := bj_set(st, '{players,'||p_player||',bet}', to_jsonb(0));
  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_deal(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; me jsonb;
  seat text; p jsonb; seq int := 0; idx int; card jsonb; hole jsonb; hv jsonb;
  bettors text[] := '{}'; dealer_natural bool; any_playing bool := false;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  me := st->'players'->p_player;
  if me is null then return jsonb_build_object('error', 'take a seat first'); end if;
  if not (me->>'isHost')::bool then return jsonb_build_object('error', 'only the host deals'); end if;

  if st->>'phase' = 'betting' then
    -- gather bettors in seat order
    for seat in select s from jsonb_array_elements_text(st->'seats') as s(s) loop
      p := st->'players'->seat;
      if p is not null and coalesce((p->>'bet')::int, 0) > 0 and (p->>'bankroll')::int >= (p->>'bet')::int then
        bettors := bettors || seat;
      end if;
    end loop;
    if array_length(bettors, 1) is null then return jsonb_build_object('error', 'no bets on the table'); end if;

    st := jsonb_set(st, '{round}', to_jsonb(((st->>'round')::int + 1)));
    sec := jsonb_build_object('deck', public.bj_fresh_deck(), 'dealer', '[]'::jsonb, 'hands', '{}'::jsonb, 'round', st->'round');

    foreach seat in array bettors loop
      p := st->'players'->seat;
      st := bj_set(st, '{players,'||seat||',bankroll}', to_jsonb((p->>'bankroll')::numeric - (p->>'bet')::numeric));
      st := bj_set(st, '{players,'||seat||',net}', 'null'::jsonb);
      idx := jsonb_array_length(sec->'deck') - 1;
      card := jsonb_set(sec->'deck'->idx, '{id}', to_jsonb(p_code || '-' || (st->>'round') || '-' || seq)); seq := seq + 1;
      sec := jsonb_set(sec, '{deck}', (sec->'deck') - idx);
      sec := bj_set(sec, '{hands,'||seat||'}', jsonb_build_array(card));
      idx := jsonb_array_length(sec->'deck') - 1;
      card := jsonb_set(sec->'deck'->idx, '{id}', to_jsonb(p_code || '-' || (st->>'round') || '-' || seq)); seq := seq + 1;
      sec := jsonb_set(sec, '{deck}', (sec->'deck') - idx);
      sec := bj_set(sec, '{hands,'||seat||'}', (sec->'hands'->seat) || jsonb_build_array(card));
      hv := public.bj_value(sec->'hands'->seat);
      st := bj_set(st, '{players,'||seat||',handCount}', to_jsonb(2));
      st := bj_set(st, '{players,'||seat||',handTotal}', to_jsonb((hv->>'total')::int));
    end loop;

    idx := jsonb_array_length(sec->'deck') - 1;
    card := jsonb_set(sec->'deck'->idx, '{id}', to_jsonb(p_code || '-' || (st->>'round') || '-up'));
    sec := jsonb_set(sec, '{deck}', (sec->'deck') - idx);
    st := jsonb_set(st, '{dealerUp}', to_jsonb(card));
    idx := jsonb_array_length(sec->'deck') - 1;
    hole := jsonb_set(sec->'deck'->idx, '{id}', to_jsonb(p_code || '-' || (st->>'round') || '-hole'));
    sec := jsonb_set(sec, '{deck}', (sec->'deck') - idx);
    sec := jsonb_set(sec, '{dealer}', jsonb_build_array(card, hole));

    st := jsonb_set(st, '{holeId}', to_jsonb(hole->>'id'));
    st := jsonb_set(st, '{dealerCount}', to_jsonb(2));
    st := jsonb_set(st, '{cardsLeft}', to_jsonb(jsonb_array_length(sec->'deck')));
    st := st - 'dealer';

    dealer_natural := ((public.bj_value(sec->'dealer'))->>'total')::int = 21;
    st := jsonb_set(st, '{dealerBJ}', to_jsonb(dealer_natural));
    st := jsonb_set(st, '{phase}', '"playing"');

    foreach seat in array bettors loop
      if ((public.bj_value(sec->'hands'->seat))->>'total')::int = 21 then
        st := bj_set(st, '{players,'||seat||',status}', '"blackjack"');
      else
        st := bj_set(st, '{players,'||seat||',status}', '"playing"');
        any_playing := true;
      end if;
    end loop;

    if dealer_natural or not any_playing then
      select * from public.bj_advance(st, sec) into st, sec;
    else
      foreach seat in array bettors loop
        if (st->'players'->seat->>'status') = 'playing' then
          st := jsonb_set(st, '{currentTurn}', to_jsonb(seat));
          exit;
        end if;
      end loop;
    end if;

  elsif st->>'phase' = 'settled' then
    -- next round
    st := jsonb_set(st, '{phase}', '"betting"');
    st := jsonb_set(st, '{currentTurn}', 'null'::jsonb);
    st := jsonb_set(st, '{dealerBJ}', 'false'::jsonb);
    st := jsonb_set(st, '{cardsLeft}', to_jsonb(52));
    st := jsonb_set(st, '{dealerUp}', 'null'::jsonb);
    st := jsonb_set(st, '{holeId}', 'null'::jsonb);
    st := jsonb_set(st, '{dealerCount}', to_jsonb(0));
    st := st - 'dealer';
    sec := jsonb_build_object('deck', public.bj_fresh_deck(), 'dealer', '[]'::jsonb, 'hands', '{}'::jsonb, 'round', st->'round');
    for seat in select s from jsonb_array_elements_text(st->'seats') as s(s) loop
      p := st->'players'->seat;
      if p is not null then
        st := bj_set(st, '{players,'||seat||',bet}', to_jsonb(0));
        st := bj_set(st, '{players,'||seat||',net}', 'null'::jsonb);
        st := bj_set(st, '{players,'||seat||',handCount}', to_jsonb(0));
        st := bj_set(st, '{players,'||seat||',handTotal}', 'null'::jsonb);
        st := bj_set(st, '{players,'||seat||',status}',
          to_jsonb(case when (p->>'bankroll')::int < 5 then 'broke' else 'waiting' end));
      end if;
    end loop;
  else
    return jsonb_build_object('error', 'hand in play');
  end if;

  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_hit(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; me jsonb; hv jsonb; idx int;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  me := st->'players'->p_player;
  if me is null then return jsonb_build_object('error', 'take a seat first'); end if;
  if st->>'phase' <> 'playing' or st->>'currentTurn' <> p_player then
    return jsonb_build_object('error', 'not your turn');
  end if;
  if jsonb_array_length(sec->'deck') = 0 then return jsonb_build_object('error', 'the shoe is empty'); end if;

  idx := jsonb_array_length(sec->'deck') - 1;
  sec := bj_set(sec, '{hands,'||p_player||'}',
    (sec->'hands'->p_player) || jsonb_build_array(
      jsonb_set(sec->'deck'->idx, '{id}',
        to_jsonb(p_code || '-' || (st->>'round') || '-' || p_player || '-' || jsonb_array_length(sec->'hands'->p_player)))));
  sec := jsonb_set(sec, '{deck}', (sec->'deck') - idx);
  st := jsonb_set(st, '{cardsLeft}', to_jsonb(jsonb_array_length(sec->'deck')));

  hv := public.bj_value(sec->'hands'->p_player);
  st := bj_set(st, '{players,'||p_player||',handCount}', to_jsonb(jsonb_array_length(sec->'hands'->p_player)));
  st := bj_set(st, '{players,'||p_player||',handTotal}', to_jsonb((hv->>'total')::int));

  if (hv->>'bust')::bool then
    st := bj_set(st, '{players,'||p_player||',status}', '"bust"');
    select * from public.bj_advance(st, sec) into st, sec;
  elsif (hv->>'total')::int = 21 then
    st := bj_set(st, '{players,'||p_player||',status}', '"stand"');
    select * from public.bj_advance(st, sec) into st, sec;
  end if;

  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_stand(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; me jsonb;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  me := st->'players'->p_player;
  if me is null then return jsonb_build_object('error', 'take a seat first'); end if;
  if st->>'phase' <> 'playing' or st->>'currentTurn' <> p_player then
    return jsonb_build_object('error', 'not your turn');
  end if;

  st := bj_set(st, '{players,'||p_player||',status}', '"stand"');
  select * from public.bj_advance(st, sec) into st, sec;
  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_restart(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; me jsonb;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  me := st->'players'->p_player;
  if me is null then return jsonb_build_object('error', 'take a seat first'); end if;
  if (me->>'bankroll')::int >= 5 then return public.bj_reply(st, sec, p_player); end if;

  st := bj_set(st, '{players,'||p_player||',bankroll}', to_jsonb(1000));
  st := bj_set(st, '{players,'||p_player||',status}', '"waiting"');
  st := bj_set(st, '{players,'||p_player||',bet}', to_jsonb(0));
  st := bj_set(st, '{players,'||p_player||',net}', 'null'::jsonb);
  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

create or replace function public.blackout_leave(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb; seats text[] := '{}'; next_host text := null;
  was_turn bool := false; was_host bool := false; seat text;
begin
  select state into st from public.rooms where code = p_code for update;
  if st is null then return jsonb_build_object('error', 'room not found'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  if (st->'players'->p_player) is null then return public.bj_reply(st, sec, p_player); end if;

  was_turn := (st->>'currentTurn') = p_player;
  was_host := coalesce((st->'players'->p_player->>'isHost')::bool, false);

  st := jsonb_set(st, '{players}', (st->'players') - p_player);
  sec := jsonb_set(sec, '{hands}', coalesce((sec->'hands') - p_player, '{}'::jsonb));

  for seat in select s from jsonb_array_elements_text(st->'seats') as s(s) loop
    if seat <> p_player and (st->'players'->seat) is not null then
      seats := seats || seat;
      if next_host is null then next_host := seat; end if;
    end if;
  end loop;
  st := jsonb_set(st, '{seats}', to_jsonb(seats));

  if array_length(seats, 1) is null then
    delete from public.room_secrets where code = p_code;
    delete from public.rooms where code = p_code;
    return jsonb_build_object('closed', true);
  end if;

  if was_host and next_host is not null then
    st := bj_set(st, '{players,'||next_host||',isHost}', 'true'::jsonb);
  end if;

  if (st->>'currentTurn') = p_player or (st->>'currentTurn') is not null and (st->'players'->(st->>'currentTurn')) is null then
    st := jsonb_set(st, '{currentTurn}', 'null'::jsonb);
    if was_turn and st->>'phase' = 'playing' then
      select * from public.bj_advance(st, sec) into st, sec;
    end if;
  end if;

  st := public.bj_save(p_code, st, sec);
  return public.bj_reply(st, sec, p_player);
end $$;

-- initial load: public state + the caller's own hand
create or replace function public.blackout_state(p_code text, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare st jsonb; sec jsonb;
begin
  select state into st from public.rooms where code = p_code;
  if st is null then return jsonb_build_object('error', 'no table with that code'); end if;
  select secret into sec from public.room_secrets where code = p_code;
  return public.bj_reply(st, coalesce(sec, '{"hands":{}}'::jsonb), p_player);
end $$;

-- ============================================================
-- privileges: everyone may call the actions
-- ============================================================
grant execute on function
  public.blackout_create(text, text, text),
  public.blackout_join(text, text, text),
  public.blackout_bet(text, text, int),
  public.blackout_clear(text, text),
  public.blackout_deal(text, text),
  public.blackout_hit(text, text),
  public.blackout_stand(text, text),
  public.blackout_restart(text, text),
  public.blackout_leave(text, text),
  public.blackout_state(text, text)
to anon, authenticated;
