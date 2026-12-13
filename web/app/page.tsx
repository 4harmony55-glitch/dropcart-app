import Link from 'next/link';
import { createClient } from '@/lib/supabase/server';
import ProductCard from '@/components/ProductCard';
import type { ProductCardData } from '@/lib/types';

const PAGE_SIZE = 24;

type Search = { q?: string; category?: string; page?: string };

function href(params: Search): string {
  const sp = new URLSearchParams();
  Object.entries(params).forEach(([k, v]) => v && sp.set(k, v));
  const s = sp.toString();
  return s ? `/?${s}` : '/';
}

export default async function Home({ searchParams }: { searchParams: Promise<Search> }) {
  const sp = await searchParams;
  const supabase = await createClient();

  const { data: categories } = await supabase
    .from('categories')
    .select('id,slug,name,sort_order')
    .eq('is_active', true)
    .order('sort_order');
  const active = categories?.find((c) => c.slug === sp.category);
  const q = (sp.q ?? '').trim().slice(0, 60);
  const page = Math.max(1, parseInt(sp.page ?? '1', 10) || 1);
  const from = (page - 1) * PAGE_SIZE;

  let query = supabase
    .from('products')
    .select('id,name,price_kobo,compare_at_kobo,stock,product_images(url,sort_order),sellers(business_name,is_house)', { count: 'exact' })
    .eq('status', 'active');
  if (active) query = query.eq('category_id', active.id);
  if (q) query = query.ilike('name', `%${q.replace(/[\\%_]/g, (m) => '\\' + m)}%`);
  const { data, count, error } = await query
    .order('created_at', { ascending: false })
    .order('id')
    .range(from, from + PAGE_SIZE - 1);

  const products = (data ?? []) as unknown as ProductCardData[];
  const total = count ?? 0;
  const pages = Math.max(1, Math.ceil(total / PAGE_SIZE));
  const base = { q: q || undefined, category: active?.slug };

  return (
    <>
      {!q && !active && page === 1 && (
        <section className="hero">
          <h1>Campus shopping, delivered to your hall.</h1>
          <p>Gadgets, kitchen things, fashion and more from sellers on campus. Starting at the University of Ibadan.</p>
        </section>
      )}

      <nav className="chips" aria-label="Categories">
        <Link href={href({ q: q || undefined })} className={!active ? 'chip on' : 'chip'}>All</Link>
        {(categories ?? []).map((c) => (
          <Link key={c.id} href={href({ q: q || undefined, category: c.slug })} className={active?.id === c.id ? 'chip on' : 'chip'}>
            {c.name}
          </Link>
        ))}
      </nav>

      {(q || active) && (
        <p className="muted">
          {total} result{total === 1 ? '' : 's'}
          {q && <> for “{q}”</>}
          {active && <> in {active.name}</>}
        </p>
      )}

      {error ? (
        <section className="empty">
          <h2>The shop is taking a short break</h2>
          <p>Please refresh in a moment.</p>
        </section>
      ) : products.length === 0 ? (
        <section className="empty">
          <h2>Nothing found</h2>
          <p><Link href="/">See all products</Link></p>
        </section>
      ) : (
        <div className="grid">
          {products.map((p) => (
            <ProductCard key={p.id} p={p} />
          ))}
        </div>
      )}

      {pages > 1 && (
        <nav className="pager" aria-label="Pages">
          {page > 1 ? <Link href={href({ ...base, page: String(page - 1) })}>← Previous</Link> : <span />}
          <span className="muted">Page {page} of {pages}</span>
          {page < pages ? <Link href={href({ ...base, page: String(page + 1) })}>Next →</Link> : <span />}
        </nav>
      )}
    </>
  );
}
