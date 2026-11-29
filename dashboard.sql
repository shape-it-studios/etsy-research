-- Dashboard access and the shop overview. Run in the Supabase SQL editor AFTER scores.sql.
-- Safe to re-run. Then add your emails to allowed_users (see the bottom of this file).
--
-- What this does:
--   * Turns on row-level security, so the public "publishable" key can read nothing on its own.
--   * Only signed-in users whose email is in allowed_users can read data.
--   * Those users can change one thing: which shops are tracked (and add a shop to track).
-- The daily GitHub job connects as the database owner and is unaffected.

-- 0. Names of candidate shops (filled in by the daily job)
create table if not exists shop_names (
  shop_id              bigint primary key,
  shop_name            text not null,
  listing_active_count integer,
  fetched_at           date not null default current_date
);

-- 1. Who may use the dashboard
create table if not exists allowed_users (email text primary key);

create or replace function is_allowed() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from allowed_users where lower(email) = lower(auth.jwt() ->> 'email')
  );
$$;
revoke execute on function is_allowed() from public, anon;
grant execute on function is_allowed() to authenticated;

-- 2. Lock everything down, then open read access for allowed users
revoke all on all tables in schema public from anon;
alter default privileges in schema public revoke all on tables from anon;

do $$
declare t text;
begin
  foreach t in array array['shops','shop_snapshots','listings','listing_snapshots',
                           'reviews','search_hits','listing_class','shop_names','allowed_users'] loop
    execute format('alter table %I enable row level security', t);
    execute format('revoke insert, update, delete, truncate on %I from authenticated', t);
    if t <> 'allowed_users' then
      execute format('drop policy if exists "allowed users read" on %I', t);
      execute format('create policy "allowed users read" on %I for select to authenticated using ((select is_allowed()))', t);
      execute format('grant select on %I to authenticated', t);
    end if;
  end loop;
end $$;

-- 3. Shops: allowed users may switch tracking on/off and add a shop to track
grant update (tracked) on shops to authenticated;
grant insert (shop_id, shop_name, tracked, source) on shops to authenticated;
drop policy if exists "allowed users toggle" on shops;
create policy "allowed users toggle" on shops for update to authenticated
  using ((select is_allowed())) with check ((select is_allowed()));
drop policy if exists "allowed users add" on shops;
create policy "allowed users add" on shops for insert to authenticated
  with check ((select is_allowed()) and source = 'dashboard');

-- 4. One row per competitor: tracked shops, shops you switched off, and candidates
--    the keyword searches keep finding that aren't tracked yet
create or replace view shop_overview with (security_invoker = on) as
with ids as (
  select shop_id from shops
  union
  select h.shop_id
  from search_hits h
  join listing_class c on c.listing_id = h.listing_id and c.fit in ('yes', 'maybe')
  where h.snap_date >= current_date - 14
),
latest as (
  select distinct on (shop_id) shop_id, transaction_sold_count, review_average, listing_active_count
  from shop_snapshots order by shop_id, snap_date desc
),
fit as (
  select l.shop_id,
         count(*) filter (where c.fit = 'yes')   as yes_listings,
         count(*) filter (where c.fit = 'maybe') as maybe_listings,
         count(*) filter (where c.licensed_ip)   as ip_listings
  from listings l join listing_class c using (listing_id)
  where l.last_seen >= current_date - 14
  group by 1
),
subj as (
  select shop_id, string_agg(subject, ', ' order by n desc) as top_subjects
  from (
    select l.shop_id, c.subject, count(*) n,
           row_number() over (partition by l.shop_id order by count(*) desc) rn
    from listings l join listing_class c using (listing_id)
    where c.fit in ('yes', 'maybe') and c.subject is not null
    group by 1, 2
  ) x
  where rn <= 4
  group by 1
),
hits as (
  select shop_id, count(distinct keyword) as keywords, min(rank) as best_rank
  from search_hits where snap_date >= current_date - 7
  group by 1
),
sample as (
  select distinct on (l.shop_id) l.shop_id, l.listing_id
  from listings l join listing_class c using (listing_id)
  where c.fit in ('yes', 'maybe')
  order by l.shop_id, (c.fit = 'yes') desc, l.last_seen desc
),
prices as (
  select l.shop_id, round(avg(l.price), 2) as avg_price
  from listings l join listing_class c using (listing_id)
  where c.fit in ('yes', 'maybe') and l.currency = 'USD'
  group by 1
)
select i.shop_id,
       coalesce(s.shop_name, sn.shop_name) as shop_name,
       case when s.shop_id is null then 'candidate'
            when s.tracked then 'tracked' else 'ignored' end as status,
       coalesce(s.is_own, false) as is_own,
       s.source,
       s.first_seen,
       latest.transaction_sold_count as lifetime_sales,
       latest.review_average,
       latest.listing_active_count,
       case when sw.days >= 1 then round(sw.d_sales * 30.0 / sw.days) end as sales_30d,
       sw.days as sales_days,
       coalesce(fit.yes_listings, 0)   as yes_listings,
       coalesce(fit.maybe_listings, 0) as maybe_listings,
       coalesce(fit.ip_listings, 0)    as ip_listings,
       prices.avg_price,
       subj.top_subjects,
       coalesce(hits.keywords, 0) as keywords,
       hits.best_rank,
       sample.listing_id as sample_listing_id
from ids i
left join shops s       using (shop_id)
left join shop_names sn using (shop_id)
left join latest        using (shop_id)
left join shop_window sw using (shop_id)
left join fit           using (shop_id)
left join subj          using (shop_id)
left join hits          using (shop_id)
left join sample        using (shop_id)
left join prices        using (shop_id);

grant select on shop_overview, concept_scores, listing_scores, listing_lifetime,
                listing_window, shop_window, candidate_shops to authenticated;

-- 5. Speed: indexes for the date-window views, and more time for dashboard queries
create index if not exists listing_snapshots_date_idx on listing_snapshots (snap_date, listing_id);
create index if not exists shop_snapshots_date_idx on shop_snapshots (snap_date);
create index if not exists search_hits_date_idx on search_hits (snap_date);
alter role authenticated set statement_timeout = '60s';
notify pgrst, 'reload config';

-- 6. Add the people who may sign in (edit the emails, then run just this line):
-- insert into allowed_users (email) values ('you@example.com'), ('partner@example.com') on conflict do nothing;

-- 7. Example listings for each product idea (dashboard: click an idea to expand)
create or replace view idea_examples with (security_invoker = on) as
select c.theme, c.subject, l.listing_id, l.shop_id, s.shop_name, l.price, l.currency, c.size_ft,
       ls.est_sales_30d, ls.demand_signal_30d, lt.lifetime_est_sales
from listing_class c
join listings l using (listing_id)
left join shops s on s.shop_id = l.shop_id
left join listing_scores ls using (listing_id)
left join listing_lifetime lt using (listing_id)
where c.fit in ('yes', 'maybe') and not coalesce(c.licensed_ip, false)
  and l.last_seen >= current_date - 3
  and coalesce(s.tracked, true);
grant select on idea_examples to authenticated;
