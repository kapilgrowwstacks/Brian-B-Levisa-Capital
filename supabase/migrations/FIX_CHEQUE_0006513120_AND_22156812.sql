-- =============================================================
-- ONE-OFF DATA FIX (run on project fhmdtbvpjqftwsbdihcu, SQL Editor)
--
-- 1. Invoice 22156854 was wrongly "Cancelled" ($1,801.01). It is a real,
--    paid invoice of $6,018.57 on cheque 0006513120 -> status Paid,
--    amount 6,018.57 (advance 97% recalculates by itself), linked to the cheque.
-- 2. Invoice 22156812 (and its cheque row) shows $916.87; real amount is $916.00.
--
-- Run STEP 1 first (read-only) and look at the rows. Then run STEP 2.
-- =============================================================

-- ── STEP 1: PREVIEW (read-only) ───────────────────────────────
select 'invoice' as what, i.invoice_number, i.status::text as status,
       i.invoice_amount, i.advance_amount, i.advance_number::text as extra
from public.invoices i
where i.invoice_number in ('22156854', '22156812')
union all
select 'cheque', c.invoice_number, c.status::text, c.amount, null, c.check_number
from public.cheques c
where c.check_number = '0006513120'
   or c.invoice_number = '22156812'
   or c.id in (select ci.cheque_id from public.cheque_invoices ci
               join public.invoices i on i.id = ci.invoice_id
               where i.invoice_number = '22156812');

-- ── STEP 2: FIX (one transaction — all or nothing) ────────────
begin;

do $$
declare
  v_inv      uuid;
  v_cheque_amount numeric := null;   -- <- put the REAL total on cheque 0006513120 here
                                     --    (e.g. 6018.57) or leave null to keep it as is.
begin
  select id into v_inv from public.invoices where invoice_number = '22156854';
  if v_inv is null then raise exception 'Invoice 22156854 not found'; end if;
  if not exists (select 1 from public.cheques where check_number = '0006513120') then
    raise exception 'Cheque 0006513120 not found — nothing to link';
  end if;

  -- Turn OFF the advance-number trigger for this update only: moving to
  -- "Paid" would otherwise invent a brand-new ADV number + advance to-do.
  alter table public.invoices disable trigger trg_assign_advance_number;

  -- 1) Invoice: real amount, active status, paid timestamps.
  --    (advance_amount / factoring_fee are generated columns — they follow.)
  update public.invoices
     set invoice_amount = 6018.57,
         status         = 'Paid',
         paid_at        = coalesce(paid_at, now()),
         ryder_paid_at  = coalesce(ryder_paid_at, now()),
         voided_at      = null
   where id = v_inv;

  alter table public.invoices enable trigger trg_assign_advance_number;

  -- 2) Link the invoice to the cheque (every row of that cheque number).
  insert into public.cheque_invoices (cheque_id, invoice_id)
  select c.id, v_inv from public.cheques c where c.check_number = '0006513120'
  on conflict do nothing;

  update public.cheques
     set invoice_id     = v_inv,
         invoice_number = '22156854',
         status         = 'matched'
   where check_number = '0006513120'
     and invoice_id is null;

  if v_cheque_amount is not null then
    update public.cheques set amount = v_cheque_amount where check_number = '0006513120';
  end if;

  -- 3) Invoice 22156812: 916.87 -> 916.00 (advance 97% recalculates by itself).
  --    This is the amount the to-do invoice list, Master and Dashboard show.
  update public.invoices
     set invoice_amount = 916.00
   where invoice_number = '22156812'
     and invoice_amount = 916.87;

  --    ...and the cheque row(s) for it, if they carry 916.87 too.
  update public.cheques
     set amount = 916.00
   where amount = 916.87
     and (   invoice_number = '22156812'
          or id in (select ci.cheque_id from public.cheque_invoices ci
                    join public.invoices i on i.id = ci.invoice_id
                    where i.invoice_number = '22156812'));
end $$;

commit;

-- ── STEP 3: VERIFY ────────────────────────────────────────────
select i.invoice_number, i.status::text, i.invoice_amount, i.advance_amount,
       string_agg(distinct c.check_number, ', ') as cheques
from public.invoices i
left join public.cheque_invoices ci on ci.invoice_id = i.id
left join public.cheques c on c.id = ci.cheque_id
where i.invoice_number in ('22156854', '22156812')
group by i.invoice_number, i.status, i.invoice_amount, i.advance_amount;
