import { useState } from 'react';
import { zodResolver } from '@hookform/resolvers/zod';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useForm } from 'react-hook-form';
import { Field } from '@/components/Field';
import { Button } from '@/components/ui/button';
import { Checkbox } from '@/components/ui/checkbox';
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { Input } from '@/components/ui/input';
import { NativeSelect } from '@/components/ui/native-select';
import { Textarea } from '@/components/ui/textarea';
import { listPriceLists } from '@/features/documents/api';
import { listStaff, routesApi } from '@/features/setup/api';
import { Combobox } from '@/components/Combobox';
import { usePermissions } from '@/features/auth/hooks';
import { searchSuppliers, type SupplierRow } from '@/features/purchases/api';
import { linkParty } from '@/features/reports/api';
import { toast, toastError } from '@/hooks/use-toast';
import { createCustomer, findByMobile, updateCustomer, type CustomerRow } from '../api';
import { CUSTOMER_DEFAULTS, customerSchema, digits, type CustomerInput } from '../schema';

function toForm(c: CustomerRow): CustomerInput {
  return {
    name: c.name ?? '',
    code: c.code ?? '',
    mobile1: c.mobile1 ?? '',
    mobile2: c.mobile2 ?? '',
    mobile3: c.mobile3 ?? '',
    town: c.town ?? '',
    address: c.address ?? '',
    route_id: c.route_id ?? '',
    sales_exec_id: c.sales_exec_id ?? '',
    price_group: c.price_group ?? 'default',
    price_list_id: c.price_list_id ?? '',
    credit_limit: Number(c.credit_limit ?? 0),
    opening_balance: Number(c.opening_balance ?? 0),
    whatsapp_opt_in: c.whatsapp_opt_in ?? true,
    language: c.language === 'en' ? 'en' : 'te',
    is_active: c.is_active ?? true,
  };
}

const orNull = (s: string) => (s.trim() === '' ? null : s.trim());

export function CustomerDialog({ customer, onClose }: { customer?: CustomerRow; onClose: () => void }) {
  const queryClient = useQueryClient();
  const routes = useQuery({ queryKey: ['setup', 'routes'], queryFn: routesApi.list });
  const priceLists = useQuery({ queryKey: ['pricing', 'lists'], queryFn: listPriceLists });
  const staff = useQuery({ queryKey: ['setup', 'staff'], queryFn: listStaff });
  const form = useForm<CustomerInput>({
    resolver: zodResolver(customerSchema),
    defaultValues: customer ? toForm(customer) : CUSTOMER_DEFAULTS,
  });
  const e = form.formState.errors;

  const save = useMutation({
    mutationFn: async (v: CustomerInput) => {
      const m1 = digits(v.mobile1);
      const dup = await findByMobile(m1, customer?.id ?? undefined);
      if (dup) throw new Error(`Mobile ${m1} already belongs to "${dup}". Open that customer instead of creating a duplicate.`);
      const values = {
        name: v.name,
        code: orNull(v.code),
        mobile1: m1,
        mobile2: orNull(digits(v.mobile2)),
        mobile3: orNull(digits(v.mobile3)),
        town: orNull(v.town),
        address: orNull(v.address),
        route_id: v.route_id || null,
        sales_exec_id: v.sales_exec_id || null,
        price_group: v.price_group || 'default',
        price_list_id: v.price_list_id || null,
        credit_limit: v.credit_limit,
        opening_balance: v.opening_balance,
        whatsapp_opt_in: v.whatsapp_opt_in,
        language: v.language,
        is_active: v.is_active,
      };
      return customer?.id ? updateCustomer(customer.id, values) : createCustomer(values);
    },
    onSuccess: async (saved) => {
      await queryClient.invalidateQueries({ queryKey: ['customers'] });
      toast({ title: `${saved.name} saved` });
      onClose();
    },
    onError: (err) => toastError(err, 'Could not save the customer'),
  });

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      {/*
        Seventeen fields. On a laptop this dialog is taller than the window,
        and DialogContent is centred by transform with no scroll of its own, so
        the Save button used to sit below the bottom edge with no way to reach
        it. Wider, and allowed to scroll.
      */}
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-3xl overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{customer ? 'Edit customer' : 'New customer'}</DialogTitle>
        </DialogHeader>
        <form onSubmit={form.handleSubmit((v) => save.mutate(v))} className="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3" noValidate>
          <Field label="Name / company" htmlFor="cu-name" error={e.name?.message} className="sm:col-span-2">
            <Input id="cu-name" autoFocus {...form.register('name')} />
          </Field>
          <Field label="Ledger code" htmlFor="cu-code" error={e.code?.message}>
            <Input id="cu-code" {...form.register('code')} />
          </Field>
          <Field label="Mobile 1" htmlFor="cu-m1" error={e.mobile1?.message} help="Duplicate check key.">
            <Input id="cu-m1" inputMode="tel" {...form.register('mobile1')} />
          </Field>
          <Field label="Mobile 2" htmlFor="cu-m2" error={e.mobile2?.message}>
            <Input id="cu-m2" inputMode="tel" {...form.register('mobile2')} />
          </Field>
          <Field label="Mobile 3" htmlFor="cu-m3" error={e.mobile3?.message}>
            <Input id="cu-m3" inputMode="tel" {...form.register('mobile3')} />
          </Field>
          <Field label="City / town" htmlFor="cu-town" error={e.town?.message}>
            <Input id="cu-town" {...form.register('town')} />
          </Field>
          <Field label="Route" htmlFor="cu-route" error={e.route_id?.message}>
            <NativeSelect id="cu-route" {...form.register('route_id')}>
              <option value="">— none —</option>
              {(routes.data ?? []).filter((r) => r.is_active).map((r) => (
                <option key={r.id} value={r.id}>
                  {r.name}
                </option>
              ))}
            </NativeSelect>
          </Field>
          <Field label="Salesman" htmlFor="cu-se" help="Bills and collections count for their incentives. Assign a whole route under Setup → Incentives.">
            <NativeSelect id="cu-se" {...form.register('sales_exec_id')}>
              <option value="">— none —</option>
              {(staff.data ?? []).filter((s) => s.is_active && (s.role === 'sales_exec' || s.role === 'driver')).map((s) => (
                <option key={s.id} value={s.id}>
                  {s.full_name}
                </option>
              ))}
            </NativeSelect>
          </Field>
          <Field label="Price list" htmlFor="cu-pl" help="Blank = the default list, then the item master.">
            <NativeSelect id="cu-pl" {...form.register('price_list_id')}>
              <option value="">— default —</option>
              {(priceLists.data ?? []).filter((p) => p.is_active).map((p) => (
                <option key={p.id ?? ''} value={p.id ?? ''}>{p.name}{p.is_default ? ' (default)' : ''}</option>
              ))}
            </NativeSelect>
          </Field>
          <Field label="Price group" htmlFor="cu-pg" error={e.price_group?.message} help="For rate overrides.">
            <Input id="cu-pg" {...form.register('price_group')} />
          </Field>
          <Field label="Message language" htmlFor="cu-lang" help="WhatsApp messages go out in this language.">
            <NativeSelect id="cu-lang" {...form.register('language')}>
              <option value="te">Telugu</option>
              <option value="en">English</option>
            </NativeSelect>
          </Field>
          <Field label="Address" htmlFor="cu-address" error={e.address?.message} className="sm:col-span-2 lg:col-span-3">
            <Textarea id="cu-address" rows={2} {...form.register('address')} />
          </Field>
          <Field label="Credit limit (₹)" htmlFor="cu-limit" error={e.credit_limit?.message}>
            <Input id="cu-limit" type="number" step="0.01" className="num" {...form.register('credit_limit')} />
          </Field>
          <Field label="Opening balance (₹)" htmlFor="cu-ob" error={e.opening_balance?.message} help="Positive = customer owes.">
            <Input id="cu-ob" type="number" step="0.01" className="num" {...form.register('opening_balance')} />
          </Field>
          <div className="flex flex-col justify-end gap-2 pb-1 text-sm sm:col-span-2 lg:col-span-1">
            <label htmlFor="cu-wa" className="flex items-center gap-2">
              <Checkbox id="cu-wa" {...form.register('whatsapp_opt_in')} />
              WhatsApp messages OK
            </label>
            <label htmlFor="cu-active" className="flex items-center gap-2">
              <Checkbox id="cu-active" {...form.register('is_active')} />
              Active
            </label>
          </div>
          {/*
            db/67: the same party on both sides of the book. Linking changes no
            figure on its own — it says that this customer row and that supplier
            row are one person, and the net outstanding follows from that. It
            sits outside the form because it saves on its own, immediately, and
            must not be lost if the form is cancelled.
          */}
          {customer?.id && (
            <div className="sm:col-span-2 lg:col-span-3">
              <AlsoASupplier customer={customer} />
            </div>
          )}

          <DialogFooter className="sm:col-span-2 lg:col-span-3">
            <Button type="button" variant="outline" onClick={onClose}>
              Cancel
            </Button>
            <Button type="submit" disabled={save.isPending}>
              {save.isPending ? 'Saving…' : 'Save'}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

/**
 * Ties this customer to the supplier row that is the same party.
 *
 * Only shown on a customer that already exists, because the link is stored on
 * the customer row and there is nothing to hang it off until it is saved.
 */
function AlsoASupplier({ customer }: { customer: CustomerRow }) {
  const queryClient = useQueryClient();
  const perms = usePermissions();
  const [supplier, setSupplier] = useState<SupplierRow | null>(
    customer.supplier_id ? ({ id: customer.supplier_id, name: customer.supplier_name } as SupplierRow) : null,
  );
  const link = useMutation({
    mutationFn: (s: SupplierRow | null) => linkParty(customer.id ?? '', s?.id ?? null),
    onSuccess: async (msg) => {
      await queryClient.invalidateQueries({ queryKey: ['customers'] });
      await queryClient.invalidateQueries({ queryKey: ['reports'] });
      toast({ title: msg });
    },
    onError: (err) => toastError(err, 'Could not link'),
  });

  if (!perms.isOwner) {
    return customer.supplier_id ? (
      <p className="text-xs text-muted-foreground">Also a supplier: {customer.supplier_name}. Only the owner can change this.</p>
    ) : null;
  }

  return (
    <div className="space-y-1 rounded-md border bg-muted/30 p-2">
      <Field label="Also a supplier (the shop buys from this party too)" htmlFor="cu-supplier">
        <Combobox<SupplierRow>
          id="cu-supplier"
          value={supplier}
          onChange={(v) => { setSupplier(v); link.mutate(v); }}
          search={searchSuppliers}
          queryKey="suppliers-link"
          getKey={(x) => x.id ?? ''}
          getLabel={(x) => x.name ?? ''}
          renderOption={(x) => <span><span className="font-medium">{x.name}</span> <span className="text-muted-foreground">{x.town}</span></span>}
          placeholder="Supplier name…"
          eager
        />
      </Field>
      <p className="text-xs text-muted-foreground">
        {supplier
          ? 'Their outstanding now shows what they owe, what the shop owes them, and the net of the two. Clearing this box puts both ledgers back exactly as they were.'
          : 'Leave blank unless the shop also buys from this party. Nothing is merged — the two ledgers stay separate and a third figure is shown from both.'}
      </p>
    </div>
  );
}
