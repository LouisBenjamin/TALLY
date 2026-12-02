-- TALLY — one-tap demo accounts
--
-- The login screen's "Try the demo" button signs in anonymously (Supabase
-- anonymous sign-ins) and calls seed_demo(), so a visitor lands in a lived-in
-- app without giving an email.
--
-- (1) handle_new_user named profiles after the email prefix. Anonymous users
--     have no email, so display_name came out null and the NOT NULL failed:
--     every anonymous signup would 500 "Database error saving new user".
-- (2) seed_demo() fills a fresh demo account with two groups of sample data.
--     It runs as the caller (security invoker) through the same RPCs the app
--     uses, so RLS, the split-sum guards and the activity triggers all apply.
-- (3) purge_demo_users() deletes week-old anonymous users and the groups they
--     created. Supabase has no automatic cleanup for anonymous users, and an
--     open sign-up with no email would otherwise only ever grow. The
--     keep-alive workflow calls it.
--
-- RLS review (Supabase asks for one before enabling anonymous sign-ins, since
-- anonymous users get the `authenticated` role): every policy and RPC is
-- scoped to your own rows or groups you belong to, so an anonymous user can do
-- exactly what a fresh email sign-up can. No restrictive policy is needed.

-- ================================================================ (1)
create or replace function handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'display_name',
             split_part(new.email, '@', 1),
             'Demo user')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

-- ================================================================ (2)
-- Builds create_expense's p_splits for the demo rows. p_shares lines up with
-- p_members: amounts for 'exact', percents for 'percent', ignored for 'equal'.
-- A zero share leaves that member out. Leftover cents go to the first member
-- (the demo user, included in every demo expense) so the sum is exact.
create or replace function demo_splits(
  p_amount  numeric,
  p_type    text,
  p_members uuid[],
  p_shares  numeric[]
) returns jsonb
language plpgsql
immutable
as $$
declare
  n    int := array_length(p_members, 1);
  amts numeric[] := '{}';
  res  jsonb := '[]';
begin
  for i in 1..n loop
    amts := amts || case p_type
      when 'equal'   then trunc(p_amount / n, 2)
      when 'exact'   then p_shares[i]
      else                round(p_amount * p_shares[i] / 100, 2)
    end;
  end loop;
  amts[1] := amts[1] + p_amount - (select sum(a) from unnest(amts) a);

  for i in 1..n loop
    if amts[i] > 0 then
      res := res || jsonb_build_object(
        'member_id',     p_members[i],
        'share_amount',  amts[i],
        'share_percent', case when p_type = 'percent' then p_shares[i] end);
    end if;
  end loop;
  return res;
end;
$$;

create or replace function seed_demo()
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_uid   uuid := auth.uid();
  v_group uuid;
  m       uuid[];
  e       record;
  v_month date := date_trunc('month', current_date)::date;
begin
  if not coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'Demo data is only for demo accounts' using errcode = '42501';
  end if;
  -- Idempotent: a double tap or a retry must not seed twice.
  if exists (select 1 from group_members where user_id = v_uid) then
    return;
  end if;

  -- ---------------------------------------------------------- ski trip
  -- Created first so the apartment (newest) leads the groups list.
  insert into groups (name, created_by) values ('Mont-Tremblant ski trip', v_uid);
  select id into v_group from groups where created_by = v_uid;
  -- No RETURNING: the roster SELECT policy can't see the row mid-statement.
  insert into group_members (group_id, user_id, role) values (v_group, v_uid, 'owner');
  m := array[
    (select id from group_members where group_id = v_group and user_id = v_uid),
    (add_guest_member(v_group, 'Riley')).id,
    (add_guest_member(v_group, 'Morgan')).id];

  for e in
    select * from (values
      (34, 'Chalet (2 nights)',        540.00, 1, 'Travel'),
      (34, 'Groceries for the chalet',  96.30, 3, 'Groceries'),
      (33, 'Lift tickets',             387.00, 2, 'Travel'),
      (33, 'Après-ski poutine',         62.85, 1, 'Food & Drink')
    ) t(days_ago, descr, amount, payer, cat)
  loop
    perform create_expense(v_group, m[e.payer], e.amount, e.descr, 'equal',
      (select id from categories where group_id is null and name = e.cat),
      current_date - e.days_ago, demo_splits(e.amount, 'equal', m, null));
  end loop;

  -- ---------------------------------------------------------- apartment
  insert into groups (name, created_by) values ('Apartment 4B', v_uid);
  select id into v_group from groups
  where created_by = v_uid and name = 'Apartment 4B';
  insert into group_members (group_id, user_id, role) values (v_group, v_uid, 'owner');
  m := array[
    (select id from group_members where group_id = v_group and user_id = v_uid),
    (add_guest_member(v_group, 'Alex')).id,
    (add_guest_member(v_group, 'Sam')).id,
    (add_guest_member(v_group, 'Jordan')).id];

  -- Rent splits by room size (percent); the movie and the Uber show exact
  -- splits that leave people out; everything else is equal.
  for e in
    select * from (values
      ((v_month - interval '1 month')::date, 'Rent',                   2400.00, 1, 'Housing',        'percent', '{30,25,25,20}'::numeric[]),
      (current_date - 52,                    'Costco run',              186.42, 2, 'Groceries',      'equal',   null),
      (current_date - 48,                    'Hydro-Québec',             94.30, 3, 'Utilities',      'equal',   null),
      (current_date - 45,                    'Pizza night',              58.75, 4, 'Food & Drink',   'equal',   null),
      (current_date - 40,                    'Internet (Videotron)',     85.00, 1, 'Utilities',      'equal',   null),
      (current_date - 36,                    'IGA groceries',           132.18, 3, 'Groceries',      'equal',   null),
      (current_date - 31,                    'Movie tickets',            64.00, 2, 'Entertainment',  'exact',   '{21,21,22,0}'::numeric[]),
      (v_month,                              'Rent',                   2400.00, 1, 'Housing',        'percent', '{30,25,25,20}'::numeric[]),
      (current_date - 21,                    'Cleaning supplies',        42.67, 4, 'Shopping',       'equal',   null),
      (current_date - 17,                    'Brunch at Olimpico',       76.40, 2, 'Food & Drink',   'equal',   null),
      (current_date - 12,                    'Hydro-Québec',             88.95, 3, 'Utilities',      'equal',   null),
      (current_date - 8,                     'Uber home from the show',  34.20, 4, 'Transportation', 'exact',   '{17.10,0,0,17.10}'::numeric[]),
      (current_date - 5,                     'Metro groceries',         104.56, 1, 'Groceries',      'equal',   null),
      (current_date - 2,                     'Board game café',          48.00, 2, 'Entertainment',  'equal',   null)
    ) t(occurred_on, descr, amount, payer, cat, split_type, shares)
  loop
    perform create_expense(v_group, m[e.payer], e.amount, e.descr, e.split_type,
      (select id from categories where group_id is null and name = e.cat),
      e.occurred_on, demo_splits(e.amount, e.split_type, m, e.shares));
  end loop;

  insert into settlements (group_id, from_member, to_member, amount, occurred_on, note)
  values (v_group, m[4], m[1], 300.00, current_date - 20, 'e-Transfer');

  perform create_recurring(v_group, m[1], 2400.00, 'Rent', 'percent',
    (select id from categories where group_id is null and name = 'Housing'),
    'monthly', 1, (v_month + interval '1 month')::date,
    demo_splits(2400.00, 'percent', m, '{30,25,25,20}'));
end;
$$;

grant execute on function seed_demo() to authenticated;

-- ================================================================ (3)
-- Same delete order as delete_group (money rows first, or the member rows'
-- foreign keys fail), then the auth user, which cascades to the profile.
create or replace function purge_demo_users()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user  uuid;
  v_group uuid;
  v_count integer := 0;
begin
  for v_user in
    select id from auth.users
    where is_anonymous and created_at < now() - interval '7 days'
  loop
    begin
      for v_group in select id from groups where created_by = v_user loop
        delete from expenses           where group_id = v_group;
        delete from recurring_expenses where group_id = v_group;
        delete from settlements        where group_id = v_group;
        delete from groups             where id = v_group;
      end loop;
      delete from auth.users where id = v_user;
      v_count := v_count + 1;
    exception when foreign_key_violation then
      -- They joined someone else's group and left data there: keep them
      -- rather than break that group. This undoes only this user's deletes.
      null;
    end;
  end loop;
  return v_count;
end;
$$;

-- shortcut: photos a demo user uploads stay in the group-photos bucket after
-- the purge; delete them through the Storage API if that bucket grows.

-- CI and cron only; never reachable from the app.
revoke execute on function purge_demo_users() from public, anon, authenticated;
