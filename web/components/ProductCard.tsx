import Link from 'next/link';
import { naira } from '@/lib/format';
import { firstImage, type ProductCardData } from '@/lib/types';

export default function ProductCard({ p }: { p: ProductCardData }) {
  const img = firstImage(p.product_images);
  const soldOut = p.stock < 1;
  const onSale = p.compare_at_kobo !== null && p.compare_at_kobo > p.price_kobo;
  return (
    <Link href={`/product/${p.id}`} className="card">
      <div className="thumb">
        {img ? <img src={img} alt={p.name} loading="lazy" /> : <div className="noimg">No photo</div>}
        {soldOut && <span className="tag out">Sold out</span>}
        {!soldOut && onSale && <span className="tag sale">Sale</span>}
      </div>
      <div className="meta">
        <h3>{p.name}</h3>
        <p className="price">
          {naira(p.price_kobo)}
          {onSale && <s>{naira(p.compare_at_kobo as number)}</s>}
        </p>
        {p.sellers && !p.sellers.is_house && <p className="seller">by {p.sellers.business_name}</p>}
      </div>
    </Link>
  );
}
