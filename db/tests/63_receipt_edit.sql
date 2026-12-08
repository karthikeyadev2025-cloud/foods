-- ============================================================
-- DB acceptance test: correcting a receipt.
--
-- A receipt is the only document that moves real money, so a correction has
-- to put back SIX things and not five: the lines, the cheque, the cash book,
-- the allocations, the journal, and the bill it was set against.
--
-- The test that matters most is not the correction itself — it is the live bug
-- found while writing it. Deleting a receipt left its money in the cash book
-- and its cheque in hand, so every shop that has ever deleted one has a cash
-- book that disagrees with the cash box and nothing says so.
--
-- Figures: a bill of 5,000, paid with 3,000 cash and a 2,000 cheque.
--
-- Rolls back.
-- ============================================================
begin;

grant usage on schema public to authenticated;
grant all on all tables in schema public to authenticated;
grant all on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;

do $$
declare
  v_org uuid; uid uuid := gen_random_uuid();
  v_jar uuid; v_loc uuid; v_item uuid; v_cust uuid; v_other uuid;
  v_inv uuid; v_inv2 uuid; v_rcpt uuid; v_again uuid; m_cash uuid; m_chq uuid; m_brk uuid;
  v_cash numeric; v_bal numeric; n int; v_msg text; v_no text; v_entries int; v_sup uuid; v_pay uuid;
begin
  perform set_config('request.jwt.claim.sub', uid::text, true);
  set local role authenticated;
  v_org := bootstrap_org('JYOTHI FOODS', 'Owner');
  insert into receipt_modes (org_id, code, name, is_collection, needs_reference, sort_order)
    values (v_org,'CASH','Cash',true,false,1) returning id into m_cash;
  insert into receipt_modes (org_id, code, name, is_collection, needs_reference, is_cheque, sort_order)
    values (v_org,'CHEQUE','Cheque',true,true,true,2) returning id into m_chq;
  insert into receipt_modes (org_id, code, name, is_collection, sort_order)
    values (v_org,'BRK','Breakage',false,3) returning id into m_brk;
  insert into uoms (org_id, code, name, basis) values (v_org,'JAR','Jar','unit') returning id into v_jar;
  insert into stock_locations (org_id, name) values (v_org,'Godown') returning id into v_loc;
  insert into customers (org_id, name) values (v_org,'RAVI STORES') returning id into v_cust;
  insert into customers (org_id, name) values (v_org,'KRISHNA STORES') returning id into v_other;
  insert into items (org_id, item_code, name, base_uom_id, units_per_box, pieces_per_unit, unit_rate)
    values (v_org,'8','MYSOOR PAK', v_jar, 10, 1, 100) returning id into v_item;
  insert into stock_ledger (org_id,item_id,location_id,txn_type,txn_date,qty_base)
    values (v_org,v_item,v_loc,'opening',current_date-20, 10000);

  v_inv := save_invoice(jsonb_build_object('customer_id',v_cust,'invoice_date',(current_date-5)::text,'location_id',v_loc),
                        jsonb_build_array(jsonb_build_object('item_id',v_item,'boxes',5,'rate',100)));
  perform set_invoice_status(v_inv,'confirmed');
  v_inv2 := save_invoice(jsonb_build_object('customer_id',v_cust,'invoice_date',(current_date-2)::text,'location_id',v_loc),
                         jsonb_build_array(jsonb_build_object('item_id',v_item,'boxes',3,'rate',100)));
  perform set_invoice_status(v_inv2,'confirmed');

  -- ===== 63.1 a receipt posts all six things =====
  v_rcpt := save_receipt(
    jsonb_build_object('customer_id',v_cust,'receipt_date',current_date::text,'narration','collected on the round'),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',3000),
                      jsonb_build_object('mode_id',m_chq,'amount',2000,'reference','112233')));
  select receipt_no into v_no from receipts where id = v_rcpt;

  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 3000, format('63.1 cash book %s — only the cash, not the cheque', v_cash);
  select count(*) into n from cheques where org_id = v_org and state = 'in_hand';
  assert n = 1, format('63.1 one cheque in hand, found %s', n);
  select balance into v_bal from v_invoice_balance where invoice_id = v_inv;
  assert v_bal = 0, format('63.1 the older bill is settled: %s', v_bal);
  select total_amount into v_bal from receipts where id = v_rcpt;
  assert v_bal = 5000, format('63.1 receipt total %s', v_bal);

  -- ===== 63.2 sending it again unchanged does nothing at all =====
  select count(*) into v_entries from journal_entries where org_id = v_org and ref_id = v_rcpt;
  v_again := save_receipt(
    jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text,'narration','collected on the round'),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',3000),
                      jsonb_build_object('mode_id',m_chq,'amount',2000,'reference','112233')));
  assert v_again = v_rcpt, '63.2 the same receipt comes back';
  select count(*) into n from journal_entries where org_id = v_org and ref_id = v_rcpt;
  assert n = v_entries, format('63.2 no journal entry was burned: %s then %s', v_entries, n);
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 3000, format('63.2 and the cash book did not double: %s', v_cash);
  select count(*) into n from receipt_lines where receipt_id = v_rcpt;
  assert n = 2, format('63.2 still two lines, not four: %s', n);

  -- ===== 63.3 correcting the amount puts everything back =====
  -- The cash was miscounted: 2,500, not 3,000.
  perform save_receipt(
    jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text,'narration','collected on the round'),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',2500),
                      jsonb_build_object('mode_id',m_chq,'amount',2000,'reference','112233')));

  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 2500, format('63.3 the cash book follows the correction: %s', v_cash);
  select count(*) into n from cheques where org_id = v_org;
  assert n = 1, format('63.3 one cheque, not two: %s', n);
  select total_amount into v_bal from receipts where id = v_rcpt;
  assert v_bal = 4500, format('63.3 receipt total %s', v_bal);
  select receipt_no into v_msg from receipts where id = v_rcpt;
  assert v_msg = v_no, format('63.3 it keeps its number: %s was %s', v_msg, v_no);
  -- 5,000 bill less 4,500 = 500 still owing on the older bill
  select balance into v_bal from v_invoice_balance where invoice_id = v_inv;
  assert v_bal = 500, format('63.3 the bill shows what is still owed: %s', v_bal);

  -- the journal balances, counting the reversal and the new entry
  select coalesce(sum(jl.debit - jl.credit), 0) into v_bal
    from journal_lines jl join journal_entries je on je.id = jl.entry_id
   where je.org_id = v_org and je.ref_id = v_rcpt;
  assert v_bal = 0, format('63.3 the receipt''s journal nets to nothing out of balance: %s', v_bal);

  -- ===== 63.4 moving the money to a different bill =====
  perform save_receipt(
    jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text,'narration','collected on the round'),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',2500),
                      jsonb_build_object('mode_id',m_chq,'amount',2000,'reference','112233')),
    jsonb_build_array(jsonb_build_object('invoice_id',v_inv2,'amount',300),
                      jsonb_build_object('invoice_id',v_inv,'amount',4200)));
  -- the newer bill is 3 boxes x 10 jars x 100 = 3,000, so 300 against it
  -- leaves 2,700
  select balance into v_bal from v_invoice_balance where invoice_id = v_inv2;
  assert v_bal = 2700, format('63.4 300 went to the newer bill: %s left of 3,000', v_bal);
  select balance into v_bal from v_invoice_balance where invoice_id = v_inv;
  assert v_bal = 800, format('63.4 and 800 is left on the older one: %s', v_bal);

  -- ===== 63.5 a cheque that has moved on is not ours to change =====
  update cheques set state = 'deposited' where org_id = v_org;
  begin
    perform save_receipt(
      jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text),
      jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',1000)));
    raise exception '63.5 a receipt was changed after its cheque was banked';
  exception when sqlstate '23503' then
    get stacked diagnostics v_msg = message_text;
    assert v_msg like '%already deposited%', format('63.5 wrong reason: %s', v_msg);
  end;
  -- and it cannot be deleted either, for the same reason
  begin
    perform delete_document('receipt', v_rcpt);
    raise exception '63.5 a receipt was deleted after its cheque was banked';
  exception when sqlstate '23503' then null; end;
  update cheques set state = 'in_hand' where org_id = v_org;

  -- ===== 63.6 THE BUG: deleting a receipt must take its money with it =====
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 2500, format('63.6 before: cash book %s', v_cash);
  perform delete_document('receipt', v_rcpt);

  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 0, format('63.6 the cash book must go back to nothing, not %s — the money never came', v_cash);
  select count(*) into n from cheques where org_id = v_org;
  assert n = 0, format('63.6 and the cheque must go with it, found %s', n);
  select balance into v_bal from v_invoice_balance where invoice_id = v_inv;
  assert v_bal = 5000, format('63.6 the customer owes again: %s', v_bal);

  -- ===== 63.7 the same for a payment =====
  insert into suppliers (org_id, name) values (v_org,'SUGAR MILLS') returning id into v_sup;
  v_pay := save_payment(jsonb_build_object('supplier_id',v_sup,'amount',1500,'mode_id',m_cash,'payment_date',current_date::text));
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = -1500, format('63.7 money went out: %s', v_cash);
  perform delete_document('payment', v_pay);
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 0, format('63.7 and comes back when the payment is deleted, not %s', v_cash);

  -- ===== 63.8 a deduction line is not money, and never was =====
  v_rcpt := save_receipt(
    jsonb_build_object('customer_id',v_cust,'receipt_date',current_date::text),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',1000),
                      jsonb_build_object('mode_id',m_brk,'amount',200)));
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 1000, format('63.8 only the cash reaches the cash book: %s', v_cash);
  select total_amount into v_bal from receipts where id = v_rcpt;
  assert v_bal = 1200, format('63.8 but the bill is credited with both: %s', v_bal);
  -- correcting the breakage off again
  perform save_receipt(
    jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',1000)));
  select total_amount into v_bal from receipts where id = v_rcpt;
  assert v_bal = 1000, format('63.8 the breakage came off: %s', v_bal);
  select coalesce(sum(amount),0) into v_cash from account_transactions where org_id = v_org;
  assert v_cash = 1000, format('63.8 and the cash did not move: %s', v_cash);

  -- ===== 63.9 a receipt reversed by a bounced cheque is evidence, not a draft =====
  v_rcpt := save_receipt(
    jsonb_build_object('customer_id',v_cust,'receipt_date',current_date::text),
    jsonb_build_array(jsonb_build_object('mode_id',m_chq,'amount',500,'reference','998877')));
  perform bounce_cheque((select id from cheques where cheque_no = '998877'), current_date, 0, false);
  begin
    perform save_receipt(
      jsonb_build_object('id',v_rcpt,'customer_id',v_cust,'receipt_date',current_date::text),
      jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',500)));
    raise exception '63.9 a reversed receipt was changed';
  exception when sqlstate '23503' then
    get stacked diagnostics v_msg = message_text;
    assert v_msg like '%been reversed%', format('63.9 wrong reason: %s', v_msg);
  end;

  -- ===== 63.10 correcting a receipt that cleared an opening balance =====
  -- db/58: what the shop was owed before the system started is the oldest
  -- money on the account, so a receipt reaches it before any bill. A
  -- correction has to give it back and take it again, or the opening balance
  -- drifts every time somebody fixes a typo.
  update customers set opening_balance = 1200 where id = v_other;
  v_rcpt := save_receipt(
    jsonb_build_object('customer_id',v_other,'receipt_date',current_date::text),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',1000)));
  select coalesce(sum(amount),0) into v_bal
    from receipt_allocations where receipt_id = v_rcpt and invoice_id is null;
  assert v_bal = 1000, format('63.10 the opening balance takes it first: %s', v_bal);

  -- it was 700, not 1,000
  perform save_receipt(
    jsonb_build_object('id',v_rcpt,'customer_id',v_other,'receipt_date',current_date::text),
    jsonb_build_array(jsonb_build_object('mode_id',m_cash,'amount',700)));
  select coalesce(sum(amount),0) into v_bal
    from receipt_allocations where receipt_id = v_rcpt and invoice_id is null;
  assert v_bal = 700, format('63.10 and follows the correction: %s', v_bal);
  -- 1,200 opening less 700 = 500 still owed, NOT 1,200 - 1,000 - 700
  select coalesce(sum(ra.amount), 0) into v_bal
    from receipt_allocations ra join receipts rc on rc.id = ra.receipt_id
   where rc.customer_id = v_other and ra.invoice_id is null;
  assert v_bal = 700, format('63.10 the old allocation did not survive the correction: %s', v_bal);

  reset role;
  raise notice 'OK: a receipt can be corrected — the same number, everything it posted taken back off the books and written again: the lines, the cheque, the cash book, the allocations and the journal, which is reversed rather than deleted. The same receipt sent twice burns no journal entry. A cheque already banked, or a receipt reversed by one that bounced, is refused by name. And the bug found on the way: deleting a receipt or a payment now takes its money out of the cash book and its cheque out of hand, which it did not before — the cash book used to keep every deleted receipt''s money for ever. A receipt against an opening balance corrects too, without the opening balance drifting';
end $$;

rollback;
