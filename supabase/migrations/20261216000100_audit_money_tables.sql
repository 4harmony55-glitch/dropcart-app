-- Write a permanent audit entry whenever a price, promo code or delivery fee
-- rule is created or changed (who, what, from and to). Runs inside the database,
-- so it cannot be skipped by the website.
create or replace function private.audit_money_change()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if tg_table_name = 'products' then
    if tg_op = 'INSERT' then
      perform private.audit('product_created', 'product', new.id::text,
        jsonb_build_object('name', new.name, 'price_kobo', new.price_kobo, 'seller_id', new.seller_id, 'status', new.status));
    elsif new.price_kobo is distinct from old.price_kobo or new.compare_at_kobo is distinct from old.compare_at_kobo then
      perform private.audit('product_price_changed', 'product', new.id::text,
        jsonb_build_object('name', new.name, 'price_from', old.price_kobo, 'price_to', new.price_kobo,
                           'compare_from', old.compare_at_kobo, 'compare_to', new.compare_at_kobo));
    end if;
    if tg_op = 'UPDATE' and new.status is distinct from old.status then
      perform private.audit('product_status_changed', 'product', new.id::text,
        jsonb_build_object('name', new.name, 'from', old.status, 'to', new.status));
    end if;
  elsif tg_table_name = 'promo_codes' then
    perform private.audit('promo_' || lower(tg_op), 'promo_code', new.id::text,
      jsonb_build_object('code', new.code, 'kind', new.kind, 'value', new.value, 'is_active', new.is_active,
                         'max_uses', new.max_uses, 'expires_at', new.expires_at));
  elsif tg_table_name = 'delivery_fee_rules' then
    perform private.audit('delivery_fee_' || lower(tg_op), 'delivery_fee_rule', new.id::text, to_jsonb(new));
  end if;
  return new;
end
$function$;

drop trigger if exists t_audit_money on public.products;
create trigger t_audit_money after insert or update on public.products
  for each row execute function private.audit_money_change();
drop trigger if exists t_audit_money on public.promo_codes;
create trigger t_audit_money after insert or update on public.promo_codes
  for each row execute function private.audit_money_change();
drop trigger if exists t_audit_money on public.delivery_fee_rules;
create trigger t_audit_money after insert or update on public.delivery_fee_rules
  for each row execute function private.audit_money_change();
