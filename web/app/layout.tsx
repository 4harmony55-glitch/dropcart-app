import type { Metadata, Viewport } from 'next';
import type { ReactNode } from 'react';
import { CartProvider } from '@/lib/cart';
import Header from '@/components/Header';
import './globals.css';

export const metadata: Metadata = {
  title: { default: 'DropCart: campus shopping, delivered to your hall', template: '%s | DropCart' },
  description: 'Order from campus sellers and get it delivered to your hall. Starting at the University of Ibadan.',
};
export const viewport: Viewport = { width: 'device-width', initialScale: 1, themeColor: '#3b2a20' };

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body>
        <CartProvider>
          <Header />
          <main className="wrap">{children}</main>
          <footer className="site-footer">
            <div className="wrap">DropCart, a Drop Inc company. Campus delivery, University of Ibadan.</div>
          </footer>
        </CartProvider>
      </body>
    </html>
  );
}
