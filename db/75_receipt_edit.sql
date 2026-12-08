-- ============================================================
-- JYOTHI FOODS ERP — 75: CORRECTING A RECEIPT
--
-- FORWARD ONLY. Never run a file with a lower number than one already applied.
--
-- A receipt typed wrong could only be deleted and typed again. That is the
-- same request as the purchase edit (db/59, db/60) and the return edit
-- (db/61), and it is the last of the three.
--
-- It is also the most delicate, because a receipt is the only one of them that
-- moves real money. Saving one writes SIX things:
--
--   the receipt and its mode lines
--   a cheque in hand, for every cheque line
--   a row in the cash book, for every cash or bank line
--   allocations against the customer's bills
--   a journal entry
--
-- Correcting it means undoing all six and writing them again.
--
-- AND WHILE LOOKING AT THAT, A LIVE BUG. Deleting a receipt already did not
-- undo two of them. Proved on a clean database: a receipt of 3,000 cash and a
-- 2,000 cheque, then deleted —
--
--   the customer owed again          correct
--   the journal was reversed         correct
--   the cash book still read 3,000   WRONG — the money never came
--   the cheque was still in hand     WRONG — there is no such cheque
--
-- Payments had it too: 1,500 paid and deleted left the cash book 1,500 short.
-- So every shop that has ever deleted a receipt or a payment has a cash book
-- that disagrees with the cash box by exactly those amounts, and nothing in
-- the software says so. account_transactions holds only ref_table and ref_id,
-- not a foreign key, so nothing cascaded and nothing complained.
--
-- That is fixed here at the root — a trigger on the documents themselves — so
-- it holds for every way a receipt can be removed: this file's edit, the
-- delete screen, a master reset, an org being deleted, and whatever is written
-- next. Fixing it only inside the edit would have left the delete still wrong.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Money follows its document, wherever the document goes
-- ------------------------------------------------------------
/**
 * When a receipt or a payment is removed, its money goes with it.
 *
 * A BEFORE DELETE trigger rather than a line in the delete function, because
 * there is more than one way for one of these rows to disappear and the cash
 * book has to be right after all of them.
 *
 * The journal is NOT touched here. A journal entry is never deleted — it is
 * reversed, which is what the delete and edit paths already do, so the trail
 * keeps both halves. The cash book is a running list of money in and out, and
 * a receipt that never happened has no place in it.
 */
create or replace function trg_money_doc_deleted() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_state text;
begin
  -- A cheque that has left the drawer is not ours to forget. Once it is
  -- deposited or cleared the bank has acted on it, and a document that can be
  -- deleted out from under that would leave the bank statement unexplainable.
  select c.state::text into v_state
    from cheques c
   where c.ref_table = tg_table_name and c.ref_id = old.id
     and c.state <> 'in_hand'
   limit 1;
  if v_state is not null then
    raise exception 'This % has a cheque that is already %. Deal with the cheque first.',
      case tg_table_name when 'receipts' then 'receipt' else 'payment' end, v_state
      using errcode = '23503';
  end if;

  delete from cheques where ref_table = tg_table_name and ref_id = old.id;
  delete from account_transactions where ref_table = tg_table_name and ref_id = old.id;
  return old;
end $$;

drop trigger if exists money_doc_deleted on receipts;
create trigger money_doc_deleted before delete on receipts
  for each row execute function trg_money_doc_deleted();

drop trigger if exists money_doc_deleted on payments;
create trigger money_doc_deleted before delete on payments
  for each row execute function trg_money_doc_deleted();

-- ------------------------------------------------------------
-- 2. Taking a receipt's postings back off the books
-- ------------------------------------------------------------
/**
 * Everything a receipt wrote, undone — short of the receipt itself.
 *
 * Used by the edit below, which then writes it all again under the same
 * receipt number. Separate from the trigger because an edit keeps the row.
 */
create or replace function unpost_receipt(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_org uuid; v_no text;
begin
  select org_id, receipt_no into v_org, v_no from receipts where id = p_id;
  if v_org is null then raise exception 'Receipt not found'; end if;

  -- The journal is reversed, not deleted: both halves stay readable.
  perform reverse_journal(v_org, 'receipts', p_id, current_date, p_reason);

  delete from cheques where ref_table = 'receipts' and ref_id = p_id;
  delete from account_transactions where ref_table = 'receipts' and ref_id = p_id;
  delete from receipt_allocations where receipt_id = p_id;
  delete from receipt_lines where receipt_id = p_id;
end $$;

-- ------------------------------------------------------------
-- 3. Saving one, and now correcting one
-- ------------------------------------------------------------
/**
 * Take a receipt, or correct one already taken.
 *
 * An `id` in the header means correct that receipt. It keeps its number, its
 * date of entry and whoever entered it; everything it posted is taken back off
 * the books and written again from what is sent now.
 *
 * Refused when the receipt is not the shop's to change any more:
 *
 *   * a cheque on it has been deposited, cleared or bounced — the bank has
 *     acted, and the receipt is now evidence rather than a draft
 *   * it has been reversed by a bounced cheque, or it IS that reversal
 *
 * Sending the same receipt twice changes nothing and burns no journal entry,
 * the rule db/60 set for purchases: a screen that saves on every keystroke, a
 * double tap on a slow phone, or a retried request must not each leave a pair
 * of journal entries behind.
 */
create or replace function save_receipt(p_header jsonb, p_lines jsonb, p_allocations jsonb default '[]'::jsonb)
returns uuid language plpgsql as $$
declare
  v_org uuid := my_org_id(); v_id uuid; v_cust uuid; v_date date; v_total numeric := 0; l jsonb; n int := 0;
  m receipt_modes%rowtype; v_remaining numeric; inv record; v_alloc numeric; v_cust_name text; v_no text;
  v_lines jsonb := '[]'::jsonb; v_amt numeric; v_acct uuid; v_ref text; v_line_id uuid;
  v_open_rem numeric; v_inv_id uuid;
  v_edit boolean; v_same boolean; v_old text[]; v_new text[]; v_state text;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'A receipt needs at least one mode line';
  end if;
  v_cust := (p_header->>'customer_id')::uuid;
  v_date := coalesce(nullif(p_header->>'receipt_date','')::date, current_date);
  select name into v_cust_name from customers where id = v_cust and org_id = v_org;
  if v_cust_name is null then raise exception 'Customer not found'; end if;

  v_id := nullif(p_header->>'id','')::uuid;
  v_edit := v_id is not null;

  if v_edit then
    select receipt_no into v_no from receipts where id = v_id and org_id = v_org;
    if v_no is null then raise exception 'Receipt not found'; end if;

    if exists (select 1 from receipts where reversal_of = v_id) then
      raise exception 'Receipt % has been reversed by a bounced cheque and cannot be changed.', v_no
        using errcode = '23503';
    end if;
    if exists (select 1 from receipts where id = v_id and reversal_of is not null) then
      raise exception 'This is the reversal of a bounced cheque, not a receipt to correct.'
        using errcode = '23503';
    end if;
    select c.state::text into v_state from cheques c
     where c.ref_table = 'receipts' and c.ref_id = v_id and c.state <> 'in_hand' limit 1;
    if v_state is not null then
      raise exception 'Receipt % has a cheque that is already %. Deal with the cheque first.', v_no, v_state
        using errcode = '23503';
    end if;

    -- ---- nothing changed? then nothing happens (db/60's rule) ----
    select r.customer_id = v_cust
       and r.receipt_date = v_date
       and r.vehicle_id is not distinct from nullif(p_header->>'vehicle_id','')::uuid
       and r.trip_id     is not distinct from nullif(p_header->>'trip_id','')::uuid
       and r.narration   is not distinct from nullif(p_header->>'narration','')
      into v_same
      from receipts r where r.id = v_id;

    if v_same then
      -- The mode lines, as a sorted set of mode|amount|reference.
      select coalesce(array_agg(sig order by sig), '{}') into v_old
        from (select rl.mode_id::text || '|' || round(rl.amount, 2)::text || '|'
                     || coalesce(rl.reference, '-') as sig
                from receipt_lines rl where rl.receipt_id = v_id) a;
      select coalesce(array_agg(sig order by sig), '{}') into v_new
        from (select (x->>'mode_id') || '|'
                     || round(coalesce(nullif(x->>'amount','')::numeric, 0), 2)::text || '|'
                     || coalesce(nullif(trim(coalesce(x->>'reference','')), ''), '-') as sig
                from jsonb_array_elements(p_lines) x) b;
      v_same := v_old = v_new;
    end if;

    if v_same then
      -- And where it was put. An explicit allocation list that differs from
      -- what is stored is a change even when the money is identical: moving
      -- 500 from one bill to another is the whole point of some corrections.
      if jsonb_typeof(p_allocations) = 'array' and jsonb_array_length(p_allocations) > 0 then
        -- An allocation with no invoice is the opening balance (db/58), so
        -- it signs as 'opening' rather than as a null that would never match.
        select coalesce(array_agg(sig order by sig), '{}') into v_old
          from (select coalesce(ra.invoice_id::text, 'opening') || '|'
                       || round(ra.amount, 2)::text as sig
                  from receipt_allocations ra where ra.receipt_id = v_id) a;
        select coalesce(array_agg(sig order by sig), '{}') into v_new
          from (select case when nullif(x->>'invoice_id','') is null
                              or coalesce(x->>'is_opening','false')::boolean
                            then 'opening' else x->>'invoice_id' end || '|'
                       || round(coalesce(nullif(x->>'amount','')::numeric, 0), 2)::text as sig
                  from jsonb_array_elements(p_allocations) x
                 where coalesce(nullif(x->>'amount','')::numeric, 0) > 0) b;
        v_same := v_old = v_new;
      end if;
    end if;

    -- `if null then` is false: anything that could not be compared falls
    -- through to the ordinary edit rather than being silently skipped.
    if v_same then
      return v_id;
    end if;

    perform unpost_receipt(v_id, format('Receipt %s corrected', v_no));
    update receipts set
      customer_id = v_cust, receipt_date = v_date,
      vehicle_id = nullif(p_header->>'vehicle_id','')::uuid,
      trip_id = nullif(p_header->>'trip_id','')::uuid,
      narration = nullif(p_header->>'narration',''),
      account_id = nullif(p_header->>'account_id','')::uuid
     where id = v_id;
  else
    v_no := next_doc_no(v_org, 'receipt');
    insert into receipts (org_id, receipt_no, customer_id, receipt_date, vehicle_id, trip_id, narration, created_by, account_id)
    values (v_org, v_no, v_cust, v_date, nullif(p_header->>'vehicle_id','')::uuid, nullif(p_header->>'trip_id','')::uuid,
            nullif(p_header->>'narration',''), my_staff_id(), nullif(p_header->>'account_id','')::uuid)
    returning id into v_id;
  end if;

  -- ---- from here it is db/14's logic, for a new receipt and a corrected one alike ----
  for l in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    select * into m from receipt_modes where id = (l->>'mode_id')::uuid and org_id = v_org;
    if not found then raise exception 'Line %: receipt mode not found', n; end if;
    v_amt := coalesce((l->>'amount')::numeric, 0);
    if v_amt <= 0 then raise exception 'Line % (%): amount must be greater than zero', n, m.code; end if;
    v_ref := nullif(trim(coalesce(l->>'reference','')), '');
    if (m.needs_reference or m.is_cheque) and v_ref is null then
      raise exception 'Line % (%): a % number is required', n, m.code, case when m.is_cheque then 'cheque' else 'reference' end;
    end if;
    insert into receipt_lines (receipt_id, mode_id, amount, reference) values (v_id, m.id, v_amt, v_ref) returning id into v_line_id;
    v_total := v_total + v_amt;

    if not m.is_collection then
      v_lines := v_lines || jsonb_build_object('account', case when upper(m.code) = 'BRK' then 'BREAKAGE' else 'DISCOUNT' end, 'debit', v_amt, 'narration', m.code);
    elsif m.is_cheque then
      insert into cheques (org_id, direction, party_kind, customer_id, cheque_no, cheque_date, bank_name, amount, state, mode_id, ref_table, ref_id, notes)
      values (v_org, 'received', 'customer', v_cust, v_ref, coalesce(nullif(l->>'cheque_date','')::date, v_date), nullif(l->>'bank_name',''),
              v_amt, 'in_hand', m.id, 'receipts', v_id, format('Receipt %s', v_no));
      v_lines := v_lines || jsonb_build_object('account', 'CHEQUES_IN_HAND', 'debit', v_amt, 'narration', m.code || ' ' || v_ref);
    else
      v_acct := money_account(v_org, m.code, m.account_id, coalesce(nullif(l->>'account_id','')::uuid, nullif(p_header->>'account_id','')::uuid));
      perform post_money(v_org, v_acct, v_date, v_amt, format('Receipt %s — %s (%s)', v_no, v_cust_name, m.code), 'receipts', v_id);
      v_lines := v_lines || jsonb_build_object('account', money_code(v_acct), 'debit', v_amt, 'narration', m.code);
    end if;
  end loop;
  update receipts set total_amount = round(v_total, 2) where id = v_id;

  v_remaining := v_total;

  -- What remains of the customer's opening balance
  select greatest(0, coalesce(c.opening_balance, 0) - coalesce((
    select sum(ra.amount) from receipt_allocations ra join receipts rc on rc.id = ra.receipt_id
     where rc.customer_id = v_cust and ra.invoice_id is null
  ), 0)) into v_open_rem
  from customers c where c.id = v_cust and c.org_id = v_org;

  if jsonb_typeof(p_allocations) = 'array' and jsonb_array_length(p_allocations) > 0 then
    for l in select * from jsonb_array_elements(p_allocations) loop
      v_alloc := coalesce((l->>'amount')::numeric, 0);
      if v_alloc <= 0 then continue; end if;
      v_inv_id := nullif(l->>'invoice_id', '')::uuid;

      if v_inv_id is null or coalesce(l->>'is_opening', 'false')::boolean = true then
        if v_alloc > v_open_rem + 0.005 then
          raise exception 'Allocation % to opening balance exceeds remaining opening balance %', v_alloc, v_open_rem;
        end if;
        if v_alloc > v_remaining + 0.005 then raise exception 'Allocations exceed the receipt total'; end if;
        insert into receipt_allocations (receipt_id, invoice_id, amount) values (v_id, null, round(v_alloc, 2));
        v_remaining := v_remaining - v_alloc;
        v_open_rem := greatest(0, v_open_rem - v_alloc);
      else
        select * into inv from v_invoice_balance where invoice_id = v_inv_id and customer_id = v_cust;
        if not found then raise exception 'Allocation to an invoice that is not this customer''s'; end if;
        if inv.status in ('draft','cancelled') then raise exception 'Cannot allocate to a % invoice', inv.status; end if;
        if v_alloc > inv.balance + 0.005 then
          raise exception 'Allocation % to invoice % exceeds its balance %', v_alloc, inv.invoice_no, inv.balance;
        end if;
        if v_alloc > v_remaining + 0.005 then raise exception 'Allocations exceed the receipt total'; end if;
        insert into receipt_allocations (receipt_id, invoice_id, amount) values (v_id, inv.invoice_id, round(v_alloc, 2));
        v_remaining := v_remaining - v_alloc;
      end if;
    end loop;
  else
    -- FIFO: Clear opening balance FIRST before invoices
    if v_open_rem > 0 and v_remaining > 0 then
      v_alloc := least(v_remaining, v_open_rem);
      insert into receipt_allocations (receipt_id, invoice_id, amount) values (v_id, null, round(v_alloc, 2));
      v_remaining := v_remaining - v_alloc;
    end if;

    -- Then allocate against open invoices oldest first
    for inv in
      select * from v_invoice_balance
       where customer_id = v_cust and status not in ('draft','cancelled') and balance > 0
       order by invoice_date, invoice_no
    loop
      exit when v_remaining <= 0;
      v_alloc := least(v_remaining, inv.balance);
      insert into receipt_allocations (receipt_id, invoice_id, amount) values (v_id, inv.invoice_id, round(v_alloc, 2));
      v_remaining := v_remaining - v_alloc;
    end loop;
  end if;

  -- The old allocations are gone by now, so both the opening balance above
  -- and each bill's balance are what they are WITHOUT this receipt — which is
  -- what they have to be, or a correction could never put the same money back.

  perform post_journal(v_org, v_date,
    format('Receipt %s%s — %s', v_no, case when v_edit then ' (corrected)' else '' end, v_cust_name),
    'receipts', v_id,
    v_lines || jsonb_build_object('account', 'DEBTORS', 'credit', round(v_total, 2)));
  return v_id;
end $$;

comment on function unpost_receipt(uuid, text) is
  'Takes a receipt''s cheques, cash-book rows, allocations and lines back off the books and reverses its journal, leaving the receipt itself (db/75).';
