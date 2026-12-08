-- ============================================================
-- JYOTHI FOODS ERP — 76: TAKE OUT WHAT THE OLD DELETES LEFT BEHIND
--
-- FORWARD ONLY. Never run a file with a lower number than one already applied.
--
-- RUN db/check_cash_book.sql FIRST AND LOOK AT IT. This file changes the cash
-- balance the software shows. That is the point of it — the balance is wrong
-- today — but a shop should see the figure move and know why, rather than find
-- it moved.
--
-- Until db/75, deleting a receipt or a payment left its row in the cash book
-- and its cheque in hand. The customer owed again and the ledger entry was
-- reversed, so the books looked handled; the money simply never left.
-- account_transactions carries a reference to the document, not a foreign key,
-- so nothing cascaded and nothing complained.
--
-- db/75 stopped it happening again. This clears up what already happened.
--
-- WHAT IS REMOVED, and why it is safe to remove: only rows naming a document
-- that IS NOT THERE. Not a document that looks wrong, not one somebody might
-- want back — one that does not exist. A cash book row for a receipt that was
-- deleted is money the shop never received, sitting in the balance, for ever.
--
-- Nothing else is touched. Every row still attached to a real receipt,
-- payment, purchase, cheque, transfer, journal entry or staff advance stays
-- exactly as it is. Running this twice removes nothing the second time.
-- ============================================================

do $$
declare
  v_rows int; v_cheques int; v_say record;   -- not `r`: the queries below alias receipts as r
begin
  -- ---- what is about to go, said out loud before it goes ----
  for v_say in
    select o.name as shop,
           count(*) as rows_out,
           sum(t.amount) as amount_out
      from account_transactions t
      join orgs o on o.id = t.org_id
      left join receipts        rc on t.ref_table = 'receipts'        and rc.id = t.ref_id
      left join payments        p  on t.ref_table = 'payments'        and p.id  = t.ref_id
      left join purchases       pu on t.ref_table = 'purchases'       and pu.id = t.ref_id
      left join cheques         c  on t.ref_table = 'cheques'         and c.id  = t.ref_id
      left join journal_entries j  on t.ref_table = 'journal_entries' and j.id  = t.ref_id
      left join account_transfers tr on t.ref_table = 'account_transfers' and tr.id = t.ref_id
      left join staff_advances  sa on t.ref_table = 'staff_advances'  and sa.id = t.ref_id
     where t.ref_table in ('receipts','payments','purchases','cheques',
                           'journal_entries','account_transfers','staff_advances')
       and t.ref_id is not null
       and rc.id is null and p.id is null and pu.id is null and c.id is null
       and j.id is null and tr.id is null and sa.id is null
     group by o.name
  loop
    raise notice '% — removing % cash book row(s) worth %, which belonged to documents that no longer exist',
      v_say.shop, v_say.rows_out, v_say.amount_out;
  end loop;

  -- ---- the cash book ----
  with gone as (
    select t.id
      from account_transactions t
      left join receipts        rc on t.ref_table = 'receipts'        and rc.id = t.ref_id
      left join payments        p  on t.ref_table = 'payments'        and p.id  = t.ref_id
      left join purchases       pu on t.ref_table = 'purchases'       and pu.id = t.ref_id
      left join cheques         c  on t.ref_table = 'cheques'         and c.id  = t.ref_id
      left join journal_entries j  on t.ref_table = 'journal_entries' and j.id  = t.ref_id
      left join account_transfers tr on t.ref_table = 'account_transfers' and tr.id = t.ref_id
      left join staff_advances  sa on t.ref_table = 'staff_advances'  and sa.id = t.ref_id
     where t.ref_table in ('receipts','payments','purchases','cheques',
                           'journal_entries','account_transfers','staff_advances')
       and t.ref_id is not null
       and rc.id is null and p.id is null and pu.id is null and c.id is null
       and j.id is null and tr.id is null and sa.id is null
  )
  delete from account_transactions t using gone g where t.id = g.id;
  get diagnostics v_rows = row_count;

  -- ---- and the cheques waiting for a receipt that is gone ----
  -- The same fault one table over. A cheque in hand for a receipt nobody can
  -- open would be deposited one day and never explained.
  with gone as (
    select ch.id
      from cheques ch
      left join receipts r on ch.ref_table = 'receipts' and r.id = ch.ref_id
      left join payments p on ch.ref_table = 'payments' and p.id = ch.ref_id
     where ch.ref_table in ('receipts', 'payments')
       and ch.ref_id is not null
       and r.id is null and p.id is null
  )
  delete from cheques c using gone g where c.id = g.id;
  get diagnostics v_cheques = row_count;

  if v_rows = 0 and v_cheques = 0 then
    raise notice 'Nothing to tidy — the cash book already agrees with the documents behind it.';
  else
    raise notice 'Removed % cash book row(s) and % cheque(s). Run db/check_cash_book.sql again: every account should now read "agrees".',
      v_rows, v_cheques;
  end if;
end $$;
