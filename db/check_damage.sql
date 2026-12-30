-- ============================================================
-- WHAT DID THE DAMAGE RETURNS ACTUALLY SAVE?
--
-- Read-only. Changes nothing, safe to run any time.
--
-- ONE query, on purpose. The Supabase SQL editor shows only the LAST result
-- of a script, so the two-query version of this file threw away the line
-- everyone needed to read first — the shop's own default.
--
-- "Damage modified but not working" is two different faults with two
-- different fixes, and this says which:
--
--   * the figure reached the database and the screen is showing it wrong
--   * the figure never reached the database at all
--
-- Read the DEFAULT row first, then the lines:
--   credit %  a number → that figure was saved against the line
--             (blank)  → nothing was sent, so the shop default was used
--   verdict   agrees   → the stored credit matches that percentage
--             DOES NOT AGREE → the line was saved under a different
--             percentage than the one on it now; re-saving that return
--             recalculates it
--
-- No auth.uid() anywhere: the SQL editor runs as the database owner with
-- nobody signed in, so anything asking who the user is returns nothing.
--
-- Paste the whole file into the Supabase SQL editor.
-- ============================================================
with shop_default as (
  select 1 as sort, 0 as n,
         'DEFAULT' as section,
         o.name as shop,
         '—' as bill,
         '—' as item,
         case when o.breakage_recovery_pct = 50 then '50 % (as expected)'
              else o.breakage_recovery_pct || ' % — CHANGED from 50' end as "credit %",
         '—' as "credit saved",
         '—' as "credit expected",
         'what a line with no figure of its own is credited at' as verdict
    from orgs o
),
lines as (
  select 2 as sort,
         row_number() over (order by r.return_date desc, r.created_at desc, i.item_code) as n,
         'LINE' as section,
         o.name,
         r.return_no || '  ' || to_char(r.return_date, 'DD-MM-YYYY'),
         i.item_code || ' ' || i.name,
         coalesce(ri.recovery_pct::text || ' %', '(blank — uses the shop default)'),
         ri.amount::text,
         round(ri.qty * ri.old_rate
               * coalesce(ri.recovery_pct, o.breakage_recovery_pct) / 100, 2)::text,
         case
           when ri.amount = round(ri.qty * ri.old_rate
                                  * coalesce(ri.recovery_pct, o.breakage_recovery_pct) / 100, 2)
             then 'agrees'
           else 'DOES NOT AGREE — re-save this return'
         end
    from sales_returns r
    join orgs o on o.id = r.org_id
    join sales_return_items ri on ri.return_id = r.id
    join items i on i.id = ri.item_id
   where r.kind = 'damage_return'
   order by r.return_date desc, r.created_at desc, i.item_code
   limit 20
)
select section, shop, bill, item, "credit %", "credit saved", "credit expected", verdict
  from (select * from shop_default union all select * from lines) z
 order by sort, n;
