-- ============================================================
-- WHY IS THE BACKUP FAILING?
--
-- Read-only. Changes nothing, safe to run any time.
--
-- Since db/68 a failed backup keeps the reason instead of throwing it away,
-- so "backup error" has an answer now. This reads it out.
--
-- Paste the whole file into the Supabase SQL editor.
-- ============================================================

-- 1. The last fifteen attempts, newest first, with the reason for each failure.
select o.name as shop,
       b.created_at as "when",
       case when b.is_auto then 'automatic' else coalesce(s.full_name, 'by hand') end as "run by",
       b.status,
       coalesce(round(b.size_bytes / 1024.0 / 1024.0, 2)::text || ' MB', '—') as size,
       b.error as "why it failed"
  from backups b
  join orgs o on o.id = b.org_id
  left join staff s on s.id = b.created_by
 order by b.created_at desc
 limit 15;

-- 2. Is automatic backup even switched on, and when is it due?
select o.name as shop,
       bs.auto_enabled as "automatic on",
       bs.frequency,
       bs.run_at as "at (IST)",
       bs.keep_copies as "copies kept",
       (select max(created_at) from backups b where b.org_id = o.id and b.status = 'ready')
         as "last good backup"
  from backup_settings bs
  join orgs o on o.id = bs.org_id
 order by o.name;

-- 3. What a backup would weigh, which is the other thing that breaks it: the
--    whole org is built into one JSON document, and a database carrying a lot
--    of history can hit the statement timeout while doing it.
select o.name as shop,
       (select count(*) from invoices i where i.org_id = o.id) as invoices,
       (select count(*) from invoice_items ii join invoices i on i.id = ii.invoice_id where i.org_id = o.id) as "invoice lines",
       (select count(*) from stock_ledger sl where sl.org_id = o.id) as "stock rows",
       (select count(*) from journal_lines jl join journal_entries je on je.id = jl.entry_id where je.org_id = o.id) as "ledger lines"
  from orgs o
 order by o.name;
