-- What the live project looks like today: the unused auth scaffold plus the old Apps Script tables.
create type public.app_role as enum ('admin','seller','deliverer','user');
create table public.profiles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null, full_name text not null default '', email text not null default '',
  phone text not null default '', hall text not null default '', gender text not null default '',
  referral_code text not null default '', referral_balance numeric not null default 0,
  referral_count integer not null default 0,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.user_roles (
  id uuid primary key default gen_random_uuid(), user_id uuid not null,
  role public.app_role not null, created_at timestamptz not null default now());
alter table public.profiles enable row level security;
alter table public.user_roles enable row level security;
create function public.has_role(_user_id uuid, _role public.app_role) returns boolean
  language sql stable security definer set search_path to 'public' as
$$ select exists (select 1 from public.user_roles where user_id = _user_id and role = _role) $$;
create function public.update_updated_at_column() returns trigger language plpgsql as $$ begin new.updated_at = now(); return new; end $$;
create function public.handle_new_user() returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  insert into public.profiles (user_id, full_name, email) values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), coalesce(new.email,''));
  insert into public.user_roles (user_id, role) values (new.id, 'user');
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();
create policy "Admins can manage roles" on public.user_roles for all using (public.has_role(auth.uid(), 'admin'));
create policy "Users can view own roles" on public.user_roles for select using (auth.uid() = user_id);
create policy "Users can view own profile" on public.profiles for select using (auth.uid() = user_id);
create policy "Admins can view all profiles" on public.profiles for select using (public.has_role(auth.uid(), 'admin'));
create policy "Users can update own profile" on public.profiles for update using (auth.uid() = user_id);
create policy "Admins can view all receipts" on storage.objects for select using (bucket_id = 'receipt-uploads' and exists (select 1 from public.user_roles where user_id = auth.uid() and role = 'admin'));
create policy "Public can view product images" on storage.objects for select using (bucket_id = 'product-images');
create policy "Sellers can upload product images" on storage.objects for insert with check (bucket_id = 'product-images' and auth.role() = 'authenticated');
create policy "Users can upload receipts" on storage.objects for insert with check (bucket_id = 'receipt-uploads' and auth.uid()::text = (storage.foldername(name))[1]);
create policy "Users can view own receipts" on storage.objects for select using (bucket_id = 'receipt-uploads' and auth.uid()::text = (storage.foldername(name))[1]);

-- Old Apps Script tables (names collide with the new ones on purpose).
do $$ declare t text; begin
  foreach t in array array['users','sellers','admins','deliverers','orders','products','reviews','promotions','promo_codes','push_tokens','support_queries','notification_log','audit_logs'] loop
    execute format('create table public.%I (id serial primary key, hashed_password text, price numeric, data jsonb)', t);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy "open" on public.%I for all using (true)', t);
  end loop; end $$;
insert into public.users (hashed_password) values ('sha256:abc');
