-- Accept Paystack as a third payment provider (alongside Flutterwave and Korapay).
alter table public.payments drop constraint if exists payments_provider_check;
alter table public.payments add constraint payments_provider_check
  check (provider = any (array['flutterwave'::text, 'korapay'::text, 'paystack'::text]));

-- apply_payment is the only door money comes in through. Its body is unchanged
-- except for the list of providers it accepts. Re-create it from its own
-- current definition so nothing else can drift, and refuse to continue if the
-- text we expect to change is not there.
do $m$
declare
  def text := pg_get_functiondef('public.apply_payment(text,text,text,bigint,text,text,jsonb)'::regprocedure);
  old_txt constant text := $$p_provider not in ('flutterwave', 'korapay')$$;
  new_txt constant text := $$p_provider not in ('flutterwave', 'korapay', 'paystack')$$;
begin
  if position(old_txt in def) = 0 then
    raise exception 'apply_payment does not look as expected; not changing it';
  end if;
  execute replace(def, old_txt, new_txt);
end
$m$;
