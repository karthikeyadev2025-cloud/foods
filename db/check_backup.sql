-- ============================================================
-- WHY IS THE BACKUP FAILING?
--
-- Read-only. Changes nothing, safe to run any time.
--
-- ONE query, on purpose. The Supabase SQL editor shows only the LAST result
-- of a script, so a file with three queries in it silently throws the first
-- two away — which is how the first version of this file managed to report
-- the row counts and hide the actual error.
--
-- Since db/68 a failed backup keeps its reason instead of discarding it, so
-- "backup error" has an answer now. Read the `detail` column of the FAILURE
-- rows: that is the message the function threw.
--
-- Paste the whole file into the Supabase SQL editor.
-- ============================================================
with failures as (
  select 1 as sort, row_number() over (order by b.created_at desc) as n,
         'FAILURE' as section,
         to_char(b.created_at, 'DD-MM-YYYY HH24:MI') as "when",
         case when b.is_auto then 'automatic' else coalesce(s.full_name, 'by hand') end as who,
         b.status::text as status,
         coalesce(b.error, '(no reason kept — this attempt predates db/68)') as detail
    from backups b
    left join staff s on s.id = b.created_by
   where b.status = 'failed'
   order by b.created_at desc
   limit 10
),
recent as (
  select 2, row_number() over (order by b.created_at desc),
         'ATTEMPT',
         to_char(b.created_at, 'DD-MM-YYYY HH24:MI'),
         case when b.is_auto then 'automatic' else coalesce(s.full_name, 'by hand') end,
         b.status::text,
         coalesce(round(b.size_bytes / 1024.0 / 1024.0, 2)::text || ' MB', coalesce(b.error, '—'))
    from backups b
    left join staff s on s.id = b.created_by
   order by b.created_at desc
   limit 10
),
settings as (
  select 3, 1,
         'SETTINGS',
         coalesce(to_char((select max(x.created_at) from backups x
                            where x.org_id = o.id and x.status = 'ready'), 'DD-MM-YYYY HH24:MI'),
                  'never'),
         o.name,
         case when coalesce(bs.auto_enabled, false) then 'automatic on' else 'automatic OFF' end,
         coalesce(bs.frequency, '?') || ' at ' || coalesce(bs.run_at::text, '?')
           || ', keeping ' || coalesce(bs.keep_copies::text, '?') || ' copies'
    from orgs o
    left join backup_settings bs on bs.org_id = o.id
),
-- How much a snapshot has to carry. org_snapshot() builds every row the org
-- owns into ONE json document, so this is the other thing that breaks it:
-- past a certain size the statement times out or the function runs out of
-- memory, and neither failure has anything to do with storage.
volume as (
  select 4, 1,
         'SIZE',
         'now',
         o.name,
         'rows to pack',
         (select count(*) from invoices i where i.org_id = o.id)::text || ' invoices, '
         || (select count(*) from invoice_items ii join invoices i on i.id = ii.invoice_id where i.org_id = o.id)::text || ' invoice lines, '
         || (select count(*) from stock_ledger sl where sl.org_id = o.id)::text || ' stock rows, '
         || (select count(*) from journal_lines jl join journal_entries je on je.id = jl.entry_id where je.org_id = o.id)::text || ' ledger lines'
    from orgs o
)
select section, "when", who, status, detail
  from (
    select * from failures
    union all select * from recent
    union all select * from settings
    union all select * from volume
  ) z
 order by sort, n;
