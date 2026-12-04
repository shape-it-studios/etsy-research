-- speed.sql: the dashboard's product ideas and examples read daily snapshots of the two heavy score views
-- instead of recomputing them on every click (that took 5+ seconds per idea and timed out on phones).
-- snapshot.py refreshes them at the end of each daily run. Safe to re-run.

create materialized view if not exists listing_scores_mv as select * from listing_scores;
create unique index if not exists listing_scores_mv_pk on listing_scores_mv (listing_id);
create materialized view if not exists listing_lifetime_mv as select * from listing_lifetime;
create unique index if not exists listing_lifetime_mv_pk on listing_lifetime_mv (listing_id);
revoke all on listing_scores_mv, listing_lifetime_mv from public, anon;
grant select on listing_scores_mv, listing_lifetime_mv to authenticated;

-- same views as before, reading the snapshots
create or replace view concept_scores with (security_invoker = on) as
with x as (
  select c.theme, c.subject, l.listing_id, l.shop_id, l.price, l.currency, l.original_created_at,
         ls.est_sales_30d, ls.demand_signal_30d, lt.lifetime_est_sales,
         s.is_own
  from listing_class c
  join listings l using (listing_id)
  left join shops s on s.shop_id = l.shop_id
  left join listing_scores_mv ls using (listing_id)
  left join listing_lifetime_mv lt using (listing_id)
  where c.fit in ('yes', 'maybe') and not coalesce(c.licensed_ip, false)
    and l.last_seen >= current_date - 3
    and coalesce(s.tracked, true)          -- shops you switched off in the dashboard are excluded
),
by_shop as (
  select theme, subject, shop_id, sum(coalesce(demand_signal_30d, 0)) s from x group by 1, 2, 3
),
conc as (
  select theme, subject, round(max(s) / nullif(sum(s), 0), 2) as top_shop_share
  from by_shop group by 1, 2
)
select x.theme, x.subject,
       count(*)                                         as listings,
       count(distinct x.shop_id)                        as shops,
       round(sum(x.est_sales_30d))                      as est_sales_30d,
       round(sum(x.est_sales_30d * x.price) filter (where x.currency = 'USD')) as est_revenue_30d_usd,
       round(sum(x.demand_signal_30d))                  as demand_signal_30d,
       sum(x.lifetime_est_sales)                        as lifetime_est_sales,
       round(avg(x.price) filter (where x.currency = 'USD'), 2) as avg_price_usd,
       conc.top_shop_share,
       count(*) filter (where x.original_created_at > now() - interval '180 days'
                          and coalesce(x.est_sales_30d, 0) >= 1) as young_listings_selling,
       bool_or(coalesce(x.is_own, false))               as we_sell_it
from x
join conc using (theme, subject)
group by x.theme, x.subject, conc.top_shop_share
order by est_sales_30d desc nulls last, lifetime_est_sales desc nulls last;

create or replace view idea_examples with (security_invoker = on) as
select c.theme, c.subject, l.listing_id, l.shop_id, s.shop_name, l.price, l.currency, c.size_ft,
       ls.est_sales_30d, ls.demand_signal_30d, lt.lifetime_est_sales
from listing_class c
join listings l using (listing_id)
left join shops s on s.shop_id = l.shop_id
left join listing_scores_mv ls using (listing_id)
left join listing_lifetime_mv lt using (listing_id)
where c.fit in ('yes', 'maybe') and not coalesce(c.licensed_ip, false)
  and l.last_seen >= current_date - 3
  and coalesce(s.tracked, true);
grant select on concept_scores, idea_examples to authenticated;

-- called by snapshot.py after each daily run
create or replace function refresh_research_views() returns void
language plpgsql security definer set search_path = public as $$
begin
  refresh materialized view concurrently listing_scores_mv;
  refresh materialized view concurrently listing_lifetime_mv;
end $$;
revoke all on function refresh_research_views() from public, anon, authenticated;
