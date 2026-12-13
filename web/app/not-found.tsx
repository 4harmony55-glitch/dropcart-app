import Link from 'next/link';

export default function NotFound() {
  return (
    <section className="empty">
      <h1>We could not find that page</h1>
      <p><Link href="/">Back to the shop</Link></p>
    </section>
  );
}
