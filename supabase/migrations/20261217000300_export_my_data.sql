-- Nigeria Data Protection Act: people may ask for a copy of the data held about
-- them. This returns the signed-in person's own data as one JSON document.
-- It can only ever return the caller's own rows (auth.uid()), never anyone else's.
create or replace function public.export_my_data()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'not_authenticated' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'exported_at', now(),
    'account_id', uid,
    'profile',  (select to_jsonb(p) from public.profiles p where p.id = uid),
    'roles',    (select coalesce(jsonb_agg(r.role), '[]'::jsonb) from public.user_roles r where r.user_id = uid),
    'shop',     (select to_jsonb(s) from public.sellers s where s.user_id = uid),
    'orders',   (select coalesce(jsonb_agg(
                    to_jsonb(o) || jsonb_build_object('items', (
                      select coalesce(jsonb_agg(to_jsonb(i) - 'commission_kobo' - 'commission_bps'), '[]'::jsonb)
                      from public.order_items i where i.order_id = o.id))
                    order by o.created_at desc), '[]'::jsonb)
                 from public.orders o where o.user_id = uid),
    'wallet',   (select coalesce(jsonb_agg(to_jsonb(w) - 'created_by' order by w.created_at), '[]'::jsonb)
                 from public.wallet_ledger w where w.user_id = uid),
    'reviews',  (select coalesce(jsonb_agg(to_jsonb(v) order by v.created_at desc), '[]'::jsonb)
                 from public.reviews v where v.user_id = uid),
    'referrals', (select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at), '[]'::jsonb)
                 from public.referrals f where f.referrer_id = uid or f.referred_id = uid),
    'promo_uses', (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at), '[]'::jsonb)
                 from public.promo_redemptions x where x.user_id = uid)
  );
end
$function$;

revoke all on function public.export_my_data() from public, anon;
grant execute on function public.export_my_data() to authenticated;
