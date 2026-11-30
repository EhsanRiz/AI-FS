-- =============================================================================
-- FS Field Monitoring — schema v14: deactivated-account login alerts
-- 4D Climate Solutions — AI-Powered Extension for Agricultural Resilience
--
-- WHAT THIS ADDS
-- When someone tries to sign in to a DEACTIVATED account (e.g. a staff member
-- who has left the programme), the attempt is:
--   * recorded in fs_login_alerts (who, the login text typed, whether the PIN
--     was actually correct, when), and
--   * emailed to info@4dcs.co.za via the Resend API (pg_net + Vault), at most
--     one email per account per 30 minutes so repeated taps cannot flood the
--     inbox. The person trying still sees only the generic
--     "Invalid name/phone or PIN" — they cannot tell the account was
--     deactivated or that anyone was notified.
--
-- WHY fs_login RETURNS THE ERROR AS DATA FOR THIS ONE CASE
-- PostgREST rolls back the whole transaction when a function raises, which
-- would erase the alert row and the queued email. So the deactivated branch
-- returns {'error': …} with HTTP 200 and commits; app.js (v22) turns that
-- into the same red error box. All other failure paths still raise as before.
-- (Known pre-existing quirk, NOT fixed here: the failed-attempts lockout
-- counter is written in a branch that raises, so it rolls back the same way.
-- Fixing it needs the same error-as-data treatment once all phones run v22+.)
--
-- EMAIL SETUP (one-time, in the Supabase SQL editor):
--   1. Create a Resend account (resend.com), verify the 4dcs.co.za domain,
--      create an API key.
--   2. Store it in Vault:  select vault.create_secret('<API KEY>', 'fs_alert_resend_key');
-- Until the key exists, attempts are still logged — only the email is skipped.
--
-- RUN ORDER: after schema_v13_manager_farmer_admin.sql. Safe to run more than once.
-- =============================================================================

begin;

-- ---------------------------------------------------------------------------
-- v14a: the alert log
-- ---------------------------------------------------------------------------

create table if not exists fs_login_alerts (
  id               uuid primary key default gen_random_uuid(),
  supervisor_id    uuid not null references fs_supervisors(id),
  username_entered text,
  pin_correct      boolean not null,   -- did they know the account's real PIN?
  attempted_at     timestamptz not null default now(),
  emailed          boolean not null default false
);

create index if not exists fs_login_alerts_sup_idx
  on fs_login_alerts (supervisor_id, attempted_at desc);

alter table fs_login_alerts enable row level security;
revoke all on fs_login_alerts from anon, authenticated;

-- pg_net gives Postgres an async outbound HTTP queue (net.http_post returns
-- immediately; a worker sends it after commit). Missing extension only
-- disables email, never login handling.
do $$ begin
  create extension if not exists pg_net;
exception when others then
  raise notice 'pg_net unavailable (%) — alerts will be logged, not emailed', sqlerrm;
end $$;

-- ---------------------------------------------------------------------------
-- v14b: email dispatch. Returns true only when an email was actually queued.
-- Every failure mode (no pg_net, no Vault key, API hiccup) degrades to false.
-- ---------------------------------------------------------------------------

create or replace function fs_notify_deactivated_login(p_sup fs_supervisors,
                                                       p_username text,
                                                       p_pin_ok boolean)
returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_key text;
begin
  -- throttle: at most one email per account per 30 minutes
  if exists (select 1 from fs_login_alerts
              where supervisor_id = p_sup.id and emailed
                and attempted_at > now() - interval '30 minutes') then
    return false;
  end if;

  select decrypted_secret into v_key
    from vault.decrypted_secrets where name = 'fs_alert_resend_key' limit 1;
  if v_key is null then
    return false;
  end if;

  perform net.http_post(
    url     := 'https://api.resend.com/emails',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_key,
      'Content-Type',  'application/json'),
    body    := jsonb_build_object(
      'from',    'FS Monitoring <alerts@4dcs.co.za>',
      'to',      jsonb_build_array('info@4dcs.co.za'),
      'subject', 'FS app: sign-in attempt on deactivated account — ' || p_sup.name,
      'html',
        '<p><b>' || p_sup.name || '</b> (deactivated account, username <b>' ||
        coalesce(p_sup.username, p_sup.phone, '?') || '</b>) just tried to sign in to the ' ||
        'FS Field Monitoring app.</p>' ||
        '<ul><li>Typed into the login field: <b>' || coalesce(p_username,'') || '</b></li>' ||
        '<li>PIN entered was ' ||
          case when p_pin_ok then 'the account''s <b>correct</b> PIN'
               else 'incorrect' end || '</li>' ||
        '<li>Time: ' || to_char(now() at time zone 'Africa/Maseru',
                                'DD Mon YYYY, HH24:MI') || ' (Lesotho)</li></ul>' ||
        '<p>The attempt was refused; they saw only "Invalid name/phone or PIN". ' ||
        'Repeated attempts within 30 minutes are logged in fs_login_alerts ' ||
        'without further email.</p>'
    ));
  return true;
exception when others then
  return false;
end $$;

revoke execute on function fs_notify_deactivated_login(fs_supervisors, text, boolean)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- v14c: fs_login — the deactivated branch logs + notifies + returns the error
-- as data (committed). Everything else is unchanged from v8.
-- ---------------------------------------------------------------------------

create or replace function fs_login(p_phone text, p_pin text)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_sup fs_supervisors;
  v_login text;
  v_token text;
begin
  v_login := trim(coalesce(p_phone,''));
  if v_login ~ '[a-zA-Z]' then
    select * into v_sup from fs_supervisors where username = fs_norm_username(v_login);
  else
    select * into v_sup from fs_supervisors where phone = fs_norm_phone(v_login);
  end if;
  if not found then
    raise exception 'Invalid name/phone or PIN' using errcode = '28000';
  end if;

  if not v_sup.active then
    begin
      insert into fs_login_alerts (supervisor_id, username_entered, pin_correct, emailed)
      values (v_sup.id, v_login,
              v_sup.pin_hash = crypt(coalesce(p_pin,''), v_sup.pin_hash),
              fs_notify_deactivated_login(
                v_sup, v_login,
                v_sup.pin_hash = crypt(coalesce(p_pin,''), v_sup.pin_hash)));
    exception when others then
      null;   -- alerting must never change what the caller sees
    end;
    -- returned, not raised, so the alert above commits (see header)
    return jsonb_build_object('error', 'Invalid name/phone or PIN');
  end if;

  if v_sup.locked_until is not null and v_sup.locked_until > now() then
    raise exception 'Too many attempts. Try again in a few minutes.' using errcode = '28000';
  end if;
  if v_sup.pin_hash <> crypt(coalesce(p_pin,''), v_sup.pin_hash) then
    update fs_supervisors
       set failed_attempts = failed_attempts + 1,
           locked_until = case when failed_attempts + 1 >= 8
                               then now() + interval '15 minutes' else null end
     where id = v_sup.id;
    raise exception 'Invalid name/phone or PIN' using errcode = '28000';
  end if;

  update fs_supervisors set failed_attempts = 0, locked_until = null where id = v_sup.id;
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into fs_sessions (token_hash, supervisor_id, expires_at)
  values (fs_token_hash(v_token), v_sup.id, now() + interval '60 days');
  delete from fs_sessions where expires_at < now();

  return jsonb_build_object(
    'token', v_token,
    'supervisor', jsonb_build_object('id', v_sup.id, 'name', v_sup.name, 'role', v_sup.role,
                                     'username', v_sup.username,
                                     'assigned_site_ids', to_jsonb(v_sup.assigned_site_ids))
  );
end $$;

commit;
