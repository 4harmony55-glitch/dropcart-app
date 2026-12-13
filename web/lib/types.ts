export type ProductImage = { url: string; sort_order: number };

export type ProductCardData = {
  id: string;
  name: string;
  price_kobo: number;
  compare_at_kobo: number | null;
  stock: number;
  product_images: ProductImage[];
  sellers: { business_name: string; is_house: boolean } | null;
};

export type CartProduct = {
  id: string;
  name: string;
  price_kobo: number;
  stock: number;
  status: string;
  product_images: ProductImage[];
};

export type FeeRule = {
  institution_id: string | null;
  zone: string;
  min_subtotal_kobo: number;
  fee_kobo: number;
  is_active: boolean;
};

export type HallOption = {
  id: string;
  name: string;
  zone: string;
  institution_id: string;
  institution_name: string;
};

export function firstImage(images: ProductImage[] | null | undefined): string | null {
  if (!images || images.length === 0) return null;
  return [...images].sort((a, b) => a.sort_order - b.sort_order)[0].url;
}
