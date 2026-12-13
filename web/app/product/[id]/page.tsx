import Link from 'next/link';
import { notFound } from 'next/navigation';
import type { Metadata } from 'next';
import { createClient } from '@/lib/supabase/server';
import { isUuid, naira } from '@/lib/format';
import AddToCart from '@/components/AddToCart';
import type { ProductImage } from '@/lib/types';

type Row = {
  id: string; name: string; description: string; price_kobo: number; compare_at_kobo: number | null;
  stock: number; status: string; product_images: ProductImage[];
  categories: { name: string; slug: string } | null;
  sellers: { business_name: string; is_house: boolean } | null;
};

async function load(id: string): Promise<Row | null> {
  if (!isUuid(id)) return null;
  const supabase = await createClient();
  const { data } = await supabase
    .from('products')
    .select('id,name,description,price_kobo,compare_at_kobo,stock,status,product_images(url,sort_order),categories(name,slug),sellers(business_name,is_house)')
    .eq('id', id)
    .maybeSingle();
  const row = data as unknown as Row | null;
  return row && row.status === 'active' ? row : null;
}

export async function generateMetadata({ params }: { params: Promise<{ id: string }> }): Promise<Metadata> {
  const p = await load((await params).id);
  return { title: p?.name ?? 'Product' };
}

export default async function ProductPage({ params }: { params: Promise<{ id: string }> }) {
  const p = await load((await params).id);
  if (!p) notFound();
  const images = [...p.product_images].sort((a, b) => a.sort_order - b.sort_order);
  const onSale = p.compare_at_kobo !== null && p.compare_at_kobo > p.price_kobo;

  return (
    <article className="product">
      <p className="crumbs">
        <Link href="/">Shop</Link>
        {p.categories && <> / <Link href={`/?category=${p.categories.slug}`}>{p.categories.name}</Link></>}
      </p>
      <div className="pgrid">
        <div className="gallery">
          {images.length === 0 ? <div className="noimg big">No photo</div> : images.map((im, i) => <img key={i} src={im.url} alt={`${p.name} photo ${i + 1}`} />)}
        </div>
        <div className="info">
          <h1>{p.name}</h1>
          <p className="price big">
            {naira(p.price_kobo)}
            {onSale && <s>{naira(p.compare_at_kobo as number)}</s>}
          </p>
          {p.sellers && !p.sellers.is_house && <p className="muted">Sold by {p.sellers.business_name}</p>}
          <AddToCart id={p.id} stock={p.stock} />
          {p.description && (
            <section className="desc">
              <h2>About this item</h2>
              <p>{p.description}</p>
            </section>
          )}
          <p className="muted small">Delivered to your hall on campus. You see the delivery fee at checkout.</p>
        </div>
      </div>
    </article>
  );
}
