import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import CheckoutForm from '@/components/CheckoutForm';
import type { FeeRule, HallOption } from '@/lib/types';

export const metadata = { title: 'Checkout' };

type HallRow = {
  id: string; name: string; zone: string; institution_id: string;
  institutions: { name: string; status: string } | null;
};

export default async function Checkout() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect('/login?next=/checkout');

  const [hallsRes, rulesRes, profileRes, walletRes] = await Promise.all([
    supabase.from('halls').select('id,name,zone,institution_id,sort_order,institutions(name,status)').eq('delivery_enabled', true).order('sort_order'),
    supabase.from('delivery_fee_rules').select('institution_id,zone,min_subtotal_kobo,fee_kobo,is_active').eq('is_active', true),
    supabase.from('profiles').select('full_name,phone,hall_id').eq('id', user.id).maybeSingle(),
    supabase.rpc('wallet_balance'),
  ]);

  const halls: HallOption[] = ((hallsRes.data ?? []) as unknown as HallRow[])
    .filter((h) => h.institutions?.status === 'live')
    .map((h) => ({ id: h.id, name: h.name, zone: h.zone, institution_id: h.institution_id, institution_name: h.institutions!.name }));
  const profile = profileRes.data as { full_name: string; phone: string; hall_id: string | null } | null;
  const fallbackName = (user.user_metadata?.full_name ?? user.user_metadata?.name ?? '') as string;

  return (
    <CheckoutForm
      halls={halls}
      rules={(rulesRes.data ?? []) as FeeRule[]}
      initial={{ name: profile?.full_name || fallbackName, phone: profile?.phone ?? '', hallId: profile?.hall_id ?? '' }}
      walletKobo={Number(walletRes.data ?? 0)}
    />
  );
}
