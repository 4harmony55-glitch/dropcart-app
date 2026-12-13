import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { safeNext } from '@/lib/format';
import GoogleButton from '@/components/GoogleButton';

export const metadata = { title: 'Sign in' };

export default async function Login({ searchParams }: { searchParams: Promise<{ next?: string; error?: string }> }) {
  const sp = await searchParams;
  const next = safeNext(sp.next);
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (user) redirect(next);

  return (
    <section className="authbox">
      <h1>Sign in to DropCart</h1>
      <p className="muted">Tap the button, then choose the Gmail you want to use. No password or code needed.</p>
      {sp.error && <p className="err" role="alert">Sign-in did not complete. Please try again.</p>}
      <GoogleButton next={next} />
    </section>
  );
}
