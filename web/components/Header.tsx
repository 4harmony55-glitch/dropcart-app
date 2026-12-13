import Link from 'next/link';
import { createClient } from '@/lib/supabase/server';
import CartCount from './CartCount';

export default async function Header() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  return (
    <header className="site-header">
      <div className="wrap bar">
        <Link href="/" className="brand">
          Drop<span>Cart</span>
        </Link>
        <form action="/" className="search" role="search">
          <input name="q" type="search" placeholder="Search products" aria-label="Search products" />
        </form>
        <nav className="nav">
          <Link href="/cart" className="cartlink">
            Cart <CartCount />
          </Link>
          {user ? (
            <>
              <Link href="/orders">Orders</Link>
              <form action="/auth/signout" method="post">
                <button className="linklike" type="submit">Sign out</button>
              </form>
            </>
          ) : (
            <Link href="/login" className="btn small primary">Sign in</Link>
          )}
        </nav>
      </div>
    </header>
  );
}
