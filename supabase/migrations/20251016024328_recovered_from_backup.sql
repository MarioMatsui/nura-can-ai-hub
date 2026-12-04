-- Migration recuperada do backup do Lovable Cloud (export de 2026-12-03).
-- Origem: coluna statements de supabase_migrations.schema_migrations, versão 20251016024328.
-- Aplicada na produção Lovable, mas ausente deste repositório. Conteúdo somente DDL, sem dados.
-- sha256 do texto original (sem este cabeçalho): 0690e44a5f2cd1c235567c393f5d7e9947fe8b959b756feddb6ac08f1862eba1

-- Add unique constraint on charge_id for payments table
CREATE UNIQUE INDEX IF NOT EXISTS payments_charge_id_unique ON public.payments(charge_id);