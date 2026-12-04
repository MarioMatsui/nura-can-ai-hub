-- Guarda de homologação (temporária) — projeto Supabase novo, ANTES do corte.
--
-- Objetivo: enquanto o projeto contém dados reais em homologação, só contas de teste
-- recebem sessão. O Custom Access Token Hook roda "each time a new JWT is created"
-- (login por senha, OAuth, refresh) e, para qualquer usuário fora da allowlist, devolve
-- erro 403 em vez do token.
--
-- Ativação (dashboard): Authentication → Auth Hooks → Customize Access Token
--   tipo Postgres, schema homolog_guard, função access_token_hook.
-- Remoção no corte: desativar o hook no dashboard e depois
--   DROP SCHEMA homolog_guard CASCADE;
--
-- Contas de teste: nura-homolog-NN@example.com (domínio reservado, RFC 2606, nunca entrega
-- e-mail). Outras contas só entram por inserção explícita em homolog_guard.allowed_emails.
-- Referência: https://supabase.com/docs/guides/auth/auth-hooks/custom-access-token-hook

CREATE SCHEMA IF NOT EXISTS homolog_guard;
REVOKE ALL ON SCHEMA homolog_guard FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA homolog_guard TO supabase_auth_admin;

CREATE TABLE IF NOT EXISTS homolog_guard.allowed_emails (
  email    text PRIMARY KEY CHECK (email = lower(email)),
  note     text,
  added_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON TABLE homolog_guard.allowed_emails FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE homolog_guard.allowed_emails TO supabase_auth_admin;

CREATE OR REPLACE FUNCTION homolog_guard.access_token_hook(event jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
DECLARE
  v_email text;
BEGIN
  SELECT lower(u.email) INTO v_email
  FROM auth.users u
  WHERE u.id = (event->>'user_id')::uuid;

  IF v_email IS NOT NULL AND (
       v_email LIKE 'nura-homolog-%@example.com'
       OR EXISTS (SELECT 1 FROM homolog_guard.allowed_emails a WHERE a.email = v_email)
     ) THEN
    RETURN event;
  END IF;

  RETURN jsonb_build_object(
    'error', jsonb_build_object('http_code', 403, 'message', 'Ambiente de homologação restrito')
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION homolog_guard.access_token_hook(jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION homolog_guard.access_token_hook(jsonb) TO supabase_auth_admin;
