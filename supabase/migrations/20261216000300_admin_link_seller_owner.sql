-- Admin links an existing shop to the Google account that owns it, by email.
-- The person must have signed in once so a profile exists. An approved shop
-- owner is also given the 'seller' role. The change is audited.
create or replace function public.admin_link_seller_owner(p_seller_id uuid, p_email text)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare v_user uuid; v_status text;
begin
  if not private.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  select id into v_user from public.profiles where lower(email) = lower(btrim(p_email));
  if v_user is null then raise exception 'user_not_found'; end if;
  if exists (select 1 from public.sellers where user_id = v_user and id <> p_seller_id) then
    raise exception 'user_already_owns_a_shop';
  end if;
  update public.sellers set user_id = v_user where id = p_seller_id and not is_house;
  if not found then raise exception 'seller_not_found'; end if;
  select status into v_status from public.seller_accounts where seller_id = p_seller_id;
  if v_status = 'approved' then
    insert into public.user_roles (user_id, role) values (v_user, 'seller') on conflict do nothing;
  end if;
  perform private.audit('seller_owner_linked', 'seller', p_seller_id::text, jsonb_build_object('user_id', v_user));
end
$function$;

revoke all on function public.admin_link_seller_owner(uuid, text) from public, anon;
grant execute on function public.admin_link_seller_owner(uuid, text) to authenticated, service_role;
