-- Speed and clarity: the "admin can do everything" rule on reference tables was
-- one ALL policy that also overlapped the public read rule, so the database
-- evaluated two rules on every read. Split it into separate add / change /
-- delete rules. Who can do what does not change; it is just cheaper to check.
do $m$
declare t text;
begin
  foreach t in array array['app_config','categories','countries','delivery_fee_rules','halls','institutions','regions','seller_tiers'] loop
    execute format('drop policy if exists admin_write on public.%I', t);
    execute format('create policy admin_insert on public.%I for insert to authenticated with check ((select private.is_admin()))', t);
    execute format('create policy admin_update on public.%I for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()))', t);
    execute format('create policy admin_delete on public.%I for delete to authenticated using ((select private.is_admin()))', t);
  end loop;
end $m$;

-- Shop owners (and admins) manage the pictures of their own products.
drop policy if exists seller_write on public.product_images;
create policy seller_insert on public.product_images for insert to authenticated
  with check (exists (select 1 from public.products p where p.id = product_images.product_id
    and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))));
create policy seller_update on public.product_images for update to authenticated
  using (exists (select 1 from public.products p where p.id = product_images.product_id
    and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))))
  with check (exists (select 1 from public.products p where p.id = product_images.product_id
    and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))));
create policy seller_delete on public.product_images for delete to authenticated
  using (exists (select 1 from public.products p where p.id = product_images.product_id
    and (p.seller_id = (select private.my_seller_id()) or (select private.is_admin()))));
