import pg from 'pg';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, '..');
const conn = { host: '127.0.0.1', port: Number(process.env.PGPORT || 54329), user: 'postgres' };

export async function freshDb(name = 'dropcart_test', { withLegacy = true, migrations = true } = {}) {
  const admin = new pg.Client({ ...conn, database: 'postgres' });
  await admin.connect();
  await admin.query(`drop database if exists ${name} with (force)`);
  await admin.query(`create database ${name}`);
  await admin.end();
  // roles are cluster-wide: create once
  const boot = new pg.Client({ ...conn, database: name });
  await boot.connect();
  const sql = (f) => fs.readFileSync(path.join(here, f), 'utf8');
  await boot.query(sql('stub_supabase.sql'));
  if (withLegacy) await boot.query(sql('stub_legacy.sql'));
  if (migrations) {
    const dir = process.env.MIGRATIONS_DIR || path.join(root, 'supabase', 'migrations');
    for (const f of fs.readdirSync(dir).sort()) {
      try { await boot.query(fs.readFileSync(path.join(dir, f), 'utf8')); }
      catch (e) { e.message = `migration ${f}: ${e.message}`; throw e; }
    }
  }
  await boot.end();
  return {
    name,
    async client() { const c = new pg.Client({ ...conn, database: name }); await c.connect(); return c; },
  };
}

// Run fn(client) inside one transaction as a given database role and signed-in user (uid may be null = signed out).
export async function as(c, role, uid, fn) {
  await c.query('begin');
  try {
    await c.query(`set local role ${role}`);
    await c.query(`select set_config('request.jwt.claim.sub', $1, true)`, [uid || '']);
    const out = await fn(c);
    await c.query('commit');
    return out;
  } catch (e) {
    await c.query('rollback');
    throw e;
  }
}
