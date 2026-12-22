#!/usr/bin/env bash
# Adds people to Paperclip while sign-up is off. They sign in with Microsoft; the
# account gets no password. Run on the Paperclip host.
#
#   add-user.sh [--dry-run] create <email> <name> --company <id> --role <owner|admin|operator|viewer>
#   add-user.sh [--dry-run] verify <email>     mark an existing account's email as verified
#
# Have the person sign in right away: the first Microsoft sign-in ties the
# account to them, and only the email decides until then.
# A real run saves a database backup to BACKUP_DIR first and changes everything
# or nothing. Settings (environment): EMAIL_DOMAIN (required, the same domain as
# PAPERCLIP_AUTH_OIDC_TRUSTED_EMAIL_DOMAIN), DB_CONTAINER, DB_USER, DB_NAME, BACKUP_DIR.
set -euo pipefail
umask 077

DB_CONTAINER="${DB_CONTAINER:-paperclip-db}"
DB_USER="${DB_USER:-paperclip}"
DB_NAME="${DB_NAME:-paperclip}"
BACKUP_DIR="${BACKUP_DIR:-./backups}"

die() { echo "Error: $*" >&2; exit 1; }
usage() { sed -n '5,6p' "$0" | sed 's/^# *//' >&2; exit 2; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

dry=0
if [ "${1:-}" = --dry-run ]; then dry=1; shift; fi
action="${1:-}"; [ $# -gt 0 ] && shift
name='' company='' role=''
case "$action" in
  create)
    [ $# -ge 2 ] || usage
    email="$1" name="$2"; shift 2
    while [ $# -gt 0 ]; do
      [ $# -ge 2 ] || usage
      case "$1" in --company) company="$(lower "$2")" ;; --role) role="$2" ;; *) usage ;; esac
      shift 2
    done
    [ -n "$name" ] || die "the name is missing."
    [[ "$company" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || die "--company <company id> is required."
    [[ "$role" =~ ^(owner|admin|operator|viewer)$ ]] || die "--role must be owner, admin, operator or viewer."
    ;;
  verify) [ $# -eq 1 ] || usage; email="$1" ;;
  *) usage ;;
esac
email="$(lower "$email")"
domain="$(lower "${EMAIL_DOMAIN:-}")"
[ -n "$domain" ] || die "set EMAIL_DOMAIN, for example EMAIL_DOMAIN=contoso.com."
[[ "${email%@*}" =~ ^[a-z0-9._+-]+$ && "$email" = "${email%@*}@$domain" ]] || die "only @$domain addresses can sign in with Microsoft."

if [ "$dry" -eq 0 ]; then
  mkdir -p "$BACKUP_DIR"
  backup="$BACKUP_DIR/before-add-user-$(date +%Y%m%d-%H%M%S)-$$.dump"
  docker exec "$DB_CONTAINER" pg_dump -Fc -U "$DB_USER" -d "$DB_NAME" > "$backup.part" \
    || { rm -f "$backup.part"; die "the backup failed; nothing was changed."; }
  mv "$backup.part" "$backup"
  echo "Backup: $backup"
fi

# Values travel as psql variables, never inside the SQL text.
docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -qAt -v ON_ERROR_STOP=1 \
  -v action="$action" -v email="$email" -v name="$name" -v company="$company" -v role="$role" \
  -v finish="$([ "$dry" -eq 1 ] && echo ROLLBACK || echo COMMIT)" <<'SQL'
BEGIN;
SELECT set_config('add.action', :'action', true), set_config('add.email', :'email', true), set_config('add.name', :'name', true),
  set_config('add.company', :'company', true), set_config('add.role', :'role', true) \g /dev/null
DO $$
DECLARE
  v_email text := current_setting('add.email');
  v_company uuid := nullif(current_setting('add.company'), '')::uuid;
  v_role text := current_setting('add.role');
  v_user text;
  v_old text;
  v_schema text;
  -- What this script fills in, or may leave to a default. A column that is
  -- required and unknown here means Paperclip changed: read its code first.
  c_schema constant text := 'company_memberships:company_id,principal_id,principal_type'
    || ' principal_permission_grants:company_id,permission_key,principal_id,principal_type'
    || ' user:created_at,email,id,name,updated_at';
  c_grants text[];
BEGIN
  SELECT string_agg(t || ':' || cols, ' ' ORDER BY t) INTO v_schema FROM (
    SELECT table_name::text AS t, string_agg(column_name::text, ',' ORDER BY column_name::text COLLATE "C") AS cols
    FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name IN ('user', 'company_memberships', 'principal_permission_grants')
      AND is_nullable = 'NO' AND column_default IS NULL
    GROUP BY table_name) s;
  IF v_schema IS DISTINCT FROM c_schema OR (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
      AND (table_name, column_name) IN (('user', 'email_verified'), ('company_memberships', 'membership_role'), ('company_memberships', 'status'))) <> 3 THEN
    RAISE EXCEPTION 'The Paperclip schema is not the expected one, stopping: %', v_schema;
  END IF;

  SELECT id INTO v_user FROM "user" WHERE lower(email) = v_email FOR UPDATE;
  IF current_setting('add.action') = 'verify' THEN
    IF v_user IS NULL THEN RAISE EXCEPTION 'No account %', v_email; END IF;
    UPDATE "user" SET email_verified = true, updated_at = now() WHERE id = v_user AND NOT email_verified;
    RETURN;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM companies WHERE id = v_company) THEN RAISE EXCEPTION 'No company %', v_company; END IF;
  IF v_user IS NULL THEN
    v_user := replace(gen_random_uuid()::text, '-', '');
    INSERT INTO "user" (id, name, email, email_verified, created_at, updated_at) VALUES (v_user, current_setting('add.name'), v_email, true, now(), now());
  ELSIF NOT (SELECT email_verified FROM "user" WHERE id = v_user) THEN
    -- Someone else may have made it and still know its password.
    RAISE EXCEPTION 'Account % exists with an unverified email. Check who made it, then run verify first.', v_email;
  END IF;

  SELECT coalesce(membership_role, 'operator') || CASE WHEN status = 'active' THEN '' ELSE ' (' || status || ')' END INTO v_old
    FROM company_memberships WHERE company_id = v_company AND principal_type = 'user' AND principal_id = v_user;
  IF v_old = v_role THEN RETURN; END IF;
  IF v_old IS NOT NULL THEN RAISE EXCEPTION 'This person is already in the company as %. Change the role in Paperclip.', v_old; END IF;
  INSERT INTO company_memberships (company_id, principal_type, principal_id, status, membership_role) VALUES (v_company, 'user', v_user, 'active', v_role);

  -- The same list as grantsForHumanRole in Paperclip; the test compares them.
  c_grants := CASE v_role
    WHEN 'viewer' THEN ARRAY['commentary:view']
    ELSE ARRAY['agents:create', 'agents:configure', 'skills:create', 'environments:manage', 'users:invite', 'tasks:assign',
      'tools:manage_connections', 'tools:manage_runtime', 'tools:use', 'tools:admin', 'commentary:view']
      || CASE v_role
        WHEN 'owner' THEN ARRAY['users:manage_permissions', 'joins:approve']
        WHEN 'admin' THEN ARRAY['joins:approve']
        ELSE ARRAY['tools:manage_profiles', 'tools:view_audit', 'audit:view_agent_actions'] END
    END;
  INSERT INTO principal_permission_grants (company_id, principal_type, principal_id, permission_key)
    SELECT v_company, 'user', v_user, unnest(c_grants) ON CONFLICT DO NOTHING;
END $$;
SELECT 'Account ' || email || ': email ' || CASE WHEN email_verified THEN 'verified' ELSE 'not verified' END || '; companies: '
  || coalesce((SELECT string_agg(company_id || ' ' || coalesce(membership_role, '?'), ', ') FROM company_memberships WHERE principal_type = 'user' AND principal_id = u.id), 'none')
  FROM "user" u WHERE lower(email) = :'email';
:finish;
SQL
if [ "$dry" -eq 1 ]; then echo "Dry run: nothing was written."; else echo "Done."; fi
