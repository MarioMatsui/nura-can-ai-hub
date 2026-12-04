-- Enable pg_cron extension if not already enabled
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- Enable pg_net extension for HTTP requests
CREATE EXTENSION IF NOT EXISTS pg_net;

-- [Reconciliação 2026-12 — ver supabase/MIGRATIONS_RECONCILIATION.md]
-- O reagendamento original foi removido deste arquivo. Ele chamava, de hora em hora,
-- a URL fixa do projeto antigo (dikgmythsvmdbdpjdjmc.supabase.co/functions/v1/finalize-cancellations)
-- com o JWT anon antigo e sem o header x-internal-secret que a função exige.
-- Num projeto novo ele chamaria a produção antiga. O job 'finalize-cancellations-hourly'
-- é criado por scripts/migration/50_cron.sql (URL e segredo no Vault, header
-- x-internal-secret), inicialmente desativado até o corte.
