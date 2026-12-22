// add-user.sh against a throwaway Postgres that holds Paperclip's own schema.
//   PAPERCLIP_SRC=<patched source> node --test add-user.test.mjs
// build.sh --check sets PAPERCLIP_SRC. Needs Docker.
import { test, before, after, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { readFileSync, readdirSync, mkdtempSync, rmSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';

const SRC = process.env.PAPERCLIP_SRC;
assert.ok(SRC, 'PAPERCLIP_SRC must name the Paperclip source folder');
const NAME = `paperclip-add-user-test-${process.pid}`;
const SCRIPT = new URL('./add-user.sh', import.meta.url).pathname;
const BACKUPS = mkdtempSync(join(tmpdir(), 'add-user-'));
const COMPANY = '11111111-1111-4111-8111-111111111111';

const sql = (q, db = 'work') => execFileSync('docker', ['exec', '-i', NAME, 'psql', '-U', 'postgres', '-d', db, '-qAt', '-v', 'ON_ERROR_STOP=1'], { input: `SET client_min_messages = warning;\n${q}`, encoding: 'utf8', stdio: ['pipe', 'pipe', 'pipe'] }).trim();
const run = (...args) => {
  const r = spawnSync('bash', [SCRIPT, ...args], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: process.env.HOME, EMAIL_DOMAIN: 'contoso.com', DB_CONTAINER: NAME, DB_USER: 'postgres', DB_NAME: 'work', BACKUP_DIR: BACKUPS } });
  return { ok: r.status === 0, out: r.stdout + r.stderr };
};
const create = (email = 'an@contoso.com', { company = COMPANY, role = 'viewer', flags = [] } = {}) => run(...flags, 'create', email, "An O'Neil", '--company', company, '--role', role);
const counts = () => sql(`SELECT (SELECT count(*) FROM "user"), (SELECT count(*) FROM company_memberships), (SELECT count(*) FROM principal_permission_grants), (SELECT count(*) FROM account)`);

before(() => {
  execFileSync('docker', ['run', '-d', '--rm', '--name', NAME, '-e', 'POSTGRES_HOST_AUTH_METHOD=trust', '--tmpfs', '/var/lib/postgresql/data', 'postgres:17-alpine', '-c', 'fsync=off'], { stdio: 'ignore' });
  // The image starts Postgres twice; only the second one listens on TCP.
  for (let i = 0; spawnSync('docker', ['exec', NAME, 'pg_isready', '-h', '127.0.0.1', '-U', 'postgres']).status !== 0; i++) {
    assert.ok(i < 120, 'Postgres did not start');
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
  }
  const dir = join(SRC, 'packages/db/src/migrations');
  const files = readdirSync(dir).filter((f) => /^\d+.*\.sql$/.test(f)).sort();
  assert.ok(files.length > 50);
  sql('CREATE DATABASE clean', 'postgres');
  // One transaction per file, as Paperclip does; CONCURRENTLY cannot run in one.
  sql(files.map((f) => readFileSync(join(dir, f), 'utf8')).map((q) => (/INDEX\s+CONCURRENTLY/i.test(q) ? `${q}\n;` : `BEGIN;\n${q}\n;COMMIT;`)).join('\n'), 'clean');
});
after(() => {
  spawnSync('docker', ['rm', '-f', NAME]);
  rmSync(BACKUPS, { recursive: true, force: true });
});
beforeEach(() => {
  sql('DROP DATABASE IF EXISTS work WITH (FORCE)', 'postgres');
  sql('CREATE DATABASE work TEMPLATE clean', 'postgres');
  sql(`INSERT INTO companies (id, name, issue_prefix) VALUES ('${COMPANY}', 'Test', 'TST')`);
});

test('creates a verified user without a password, in the company, with the grants of the role', () => {
  const source = readFileSync(join(SRC, 'server/src/services/company-member-roles.ts'), 'utf8');
  for (const role of ['owner', 'admin', 'operator', 'viewer']) {
    const r = create(`${role}@contoso.com`, { role });
    assert.ok(r.ok, r.out);
    const id = sql(`SELECT id FROM "user" WHERE email = '${role}@contoso.com' AND email_verified AND name = 'An O''Neil'`);
    assert.match(id, /^[0-9a-f]{32}$/);
    assert.equal(sql(`SELECT company_id, status, membership_role FROM company_memberships WHERE principal_type = 'user' AND principal_id = '${id}'`), `${COMPANY}|active|${role}`);
    const block = source.slice(source.indexOf(`case "${role}":\n`)).split('];')[0];
    const expected = [...block.matchAll(/permissionKey: "([^"]+)"/g)].map((m) => m[1]).sort();
    assert.ok(expected.length);
    assert.deepEqual(sql(`SELECT permission_key FROM principal_permission_grants WHERE principal_id = '${id}'`).split('\n').sort(), expected, role);
  }
  assert.equal(sql('SELECT count(*) FROM account'), '0');
});

test('running twice changes nothing the second time', () => {
  assert.ok(create().ok);
  const once = counts();
  assert.ok(create('AN@contoso.com').ok);
  assert.equal(counts(), once);
});

test('an existing member with another role is left alone', () => {
  assert.ok(create().ok);
  const r = create(undefined, { role: 'owner' });
  assert.ok(!r.ok);
  assert.match(r.out, /viewer/);
  assert.equal(sql('SELECT membership_role FROM company_memberships'), 'viewer');
});

test('refuses missing or wrong arguments', () => {
  const before = counts();
  for (const args of [
    ['create', 'an@contoso.com', 'An'],
    ['create', 'an@contoso.com', 'An', '--company', COMPANY],
    ['create', 'an@contoso.com', 'An', '--role', 'viewer'],
    ['create', 'an@contoso.com', 'An', '--company', COMPANY, '--role', 'member'],
    ['create', 'an@contoso.com', 'An', '--company', COMPANY, '--role', 'root'],
    ['create', 'an@contoso.com', 'An', '--company', '22222222-2222-4222-8222-222222222222', '--role', 'viewer'],
    ['create', 'an@contoso.com', 'An', '--company', "x' OR 1=1", '--role', 'viewer'],
    ['create', 'an@contoso.com', '', '--company', COMPANY, '--role', 'viewer'],
    ['create', 'an@gmail.com', 'An', '--company', COMPANY, '--role', 'viewer'],
    ['create', 'an@contosoXcom', 'An', '--company', COMPANY, '--role', 'viewer'],
    ['create', 'an@x@contoso.com', 'An', '--company', COMPANY, '--role', 'viewer'],
    ['verify', 'nobody@contoso.com'], ['verify'], [],
  ]) assert.ok(!run(...args).ok, args.join(' '));
  assert.equal(counts(), before);
});

test('a failure half way leaves no row behind', () => {
  sql(`CREATE FUNCTION boom() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'boom'; END $$;
    CREATE TRIGGER boom BEFORE INSERT ON principal_permission_grants FOR EACH ROW EXECUTE FUNCTION boom();`);
  const before = counts();
  assert.ok(!create().ok);
  assert.equal(counts(), before);
});

test('a schema that is not the expected one stops the script', () => {
  for (const change of ['ALTER TABLE "user" ADD COLUMN tier text NOT NULL', 'ALTER TABLE company_memberships RENAME COLUMN membership_role TO role']) {
    sql(change);
    const r = create();
    assert.ok(!r.ok);
    assert.match(r.out, /schema/i);
  }
  assert.equal(sql('SELECT count(*) FROM "user"'), '0');
});

test('verify marks one account and nothing else', () => {
  sql(`INSERT INTO "user" (id, name, email, email_verified, created_at, updated_at) VALUES ('a', 'A', 'admin@contoso.com', false, now(), now()), ('b', 'B', 'b@contoso.com', false, now(), now())`);
  assert.ok(run('verify', 'Admin@contoso.com').ok);
  assert.equal(sql('SELECT id, email_verified FROM "user" ORDER BY id'), 'a|t\nb|f');
  assert.ok(run('verify', 'admin@contoso.com').ok);
});

test('a dry run writes nothing; a real run saves a private, readable backup first', () => {
  const saved = () => readdirSync(BACKUPS).length;
  const [rows, files] = [counts(), saved()];
  const r = create(undefined, { flags: ['--dry-run'] });
  assert.ok(r.ok, r.out);
  assert.match(r.out, /dry run/i);
  assert.deepEqual([counts(), saved()], [rows, files]);
  assert.ok(create().ok);
  const newest = readdirSync(BACKUPS).sort().at(-1);
  assert.equal(saved(), files + 1);
  assert.equal(statSync(join(BACKUPS, newest)).mode & 0o077, 0);
  assert.match(execFileSync('docker', ['exec', '-i', NAME, 'pg_restore', '--list'], { input: readFileSync(join(BACKUPS, newest)) }).toString(), /TABLE DATA public user/);
});

test('an account whose email was never verified is not taken over', () => {
  sql(`INSERT INTO "user" (id, name, email, email_verified, created_at, updated_at) VALUES ('x', 'X', 'an@contoso.com', false, now(), now())`);
  const before = counts();
  const r = create(undefined, { role: 'owner' });
  assert.ok(!r.ok);
  assert.match(r.out, /verify/);
  assert.equal(counts(), before);
  assert.equal(sql('SELECT email_verified FROM "user"'), 'f');
  assert.ok(run('verify', 'an@contoso.com').ok);
  assert.ok(create().ok);
});

test('a backup that fails changes nothing and leaves no half file', () => {
  const files = readdirSync(BACKUPS).length;
  const r = spawnSync('bash', [SCRIPT, 'create', 'an@contoso.com', 'An', '--company', COMPANY, '--role', 'viewer'], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: process.env.HOME, EMAIL_DOMAIN: 'contoso.com', DB_CONTAINER: NAME, DB_USER: 'postgres', DB_NAME: 'missing', BACKUP_DIR: BACKUPS } });
  assert.notEqual(r.status, 0);
  assert.equal(readdirSync(BACKUPS).length, files);
});

test('refuses to guess the email domain', () => {
  const r = spawnSync('bash', [SCRIPT, 'create', 'an@contoso.com', 'An', '--company', COMPANY, '--role', 'viewer'], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: process.env.HOME, DB_CONTAINER: NAME, DB_USER: 'postgres', DB_NAME: 'work', BACKUP_DIR: BACKUPS } });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /EMAIL_DOMAIN/);
});
