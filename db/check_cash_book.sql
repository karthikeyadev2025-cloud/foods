-- ============================================================
-- IS THE CASH BOOK HOLDING MONEY FOR DOCUMENTS THAT NO LONGER EXIST?
--
-- Read-only. Changes nothing, safe to run any time, safe to run twice.
--
-- Until db/75, deleting a receipt or a payment left its row in the cash book.
-- The customer owed again and the ledger entry was reversed, but the money
-- itself never left: account_transactions carries only a reference to the
-- document, not a foreign key, so nothing cascaded and nothing complained.
--
-- db/75 stops it happening again. It does not clean up what already happened,
-- because that is money and the decision is the shop's. This says whether
-- there is anything to clean up, and how much.
--
-- ONE query, on purpose. The Supabase SQL editor shows only the LAST result
-- of a script, so the three-query version of this file hid the summary and
-- the orphaned rows behind the cheque list.
--
-- Paste the whole file into the Supabase SQL editor. Nothing here depends on
-- who is signed in, because the SQL editor runs with nobody signed in.
-- ============================================================

with orphan as (
  select t.id, t.org_id, t.account_id, t.amount, t.txn_date, t.narration, t.ref_table, t.ref_id
    from account_transactions t
    left join receipts        r  on t.ref_table = 'receipts'        and r.id  = t.ref_id
    left join payments        p  on t.ref_table = 'payments'        and p.id  = t.ref_id
    left join purchases       pu on t.ref_table = 'purchases'       and pu.id = t.ref_id
    left join cheques         c  on t.ref_table = 'cheques'         and c.id  = t.ref_id
    left join journal_entries j  on t.ref_table = 'journal_entries' and j.id  = t.ref_id
    left join account_transfers tr on t.ref_table = 'account_transfers' and tr.id = t.ref_id
    left join staff_advances  sa on t.ref_table = 'staff_advances'  and sa.id = t.ref_id
   where t.ref_table in ('receipts','payments','purchases','cheques',
                         'journal_entries','account_transfers','staff_advances')
     and t.ref_id is not null
     -- every one of those joins missed: the document it names is not there
     and r.id is null and p.id is null and pu.id is null and c.id is null
     and j.id is null and tr.id is null and sa.id is null
),
-- 1. The answer, one line per cash/bank account.
summary as (
  select 1 as sort, row_number() over (order by o.name, a.name) as n,
         'ACCOUNT' as section,
         o.name || ' — ' || a.name as what,
         (a.opening_balance + coalesce(sum(t.amount), 0))::text as "book balance",
         coalesce(sum(x.amount), 0)::text as "left behind",
         (a.opening_balance + coalesce(sum(t.amount), 0) - coalesce(sum(x.amount), 0))::text as "true balance",
         case when coalesce(sum(x.amount), 0) = 0 then 'agrees'
              else 'OUT BY ' || abs(coalesce(sum(x.amount), 0)) end as verdict
    from cash_bank_accounts a
    join orgs o on o.id = a.org_id
    left join account_transactions t on t.account_id = a.id
    left join orphan x on x.id = t.id
   group by o.name, a.name, a.opening_balance
),
-- 2. The rows themselves. A positive amount is money the book thinks came IN
--    for a receipt that was deleted; a negative one is money it thinks went
--    OUT for a payment or purchase that was deleted.
rows_left as (
  select 2, row_number() over (order by x.txn_date desc),
         'LEFT BEHIND',
         to_char(x.txn_date, 'DD-MM-YYYY') || '  ' || coalesce(x.narration, x.ref_table),
         x.amount::text,
         x.ref_table,
         '—',
         'the ' || x.ref_table || ' row it names no longer exists'
    from orphan x
   order by x.txn_date desc
   limit 50
),
-- 3. The same fault one table over: a cheque still in hand for a receipt
--    that is gone. It would be deposited and never explained.
stray_cheques as (
  select 3, row_number() over (order by ch.cheque_date desc),
         'STRAY CHEQUE',
         'cheque ' || coalesce(ch.cheque_no, '?') || '  ' || coalesce(to_char(ch.cheque_date, 'DD-MM-YYYY'), ''),
         ch.amount::text,
         ch.state::text,
         '—',
         coalesce(ch.notes, 'no receipt behind it')
    from cheques ch
    left join receipts r on ch.ref_table = 'receipts' and r.id = ch.ref_id
    left join payments p on ch.ref_table = 'payments' and p.id = ch.ref_id
   where ch.ref_table in ('receipts', 'payments')
     and ch.ref_id is not null
     and r.id is null and p.id is null
   order by ch.cheque_date desc
   limit 50
)
select section, what, "book balance", "left behind", "true balance", verdict
  from (
    select * from summary
    union all select * from rows_left
    union all select * from stray_cheques
  ) z
 order by sort, n;
