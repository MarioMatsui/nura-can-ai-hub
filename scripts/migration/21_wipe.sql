-- 21_wipe.sql - limpeza do destino antes da carga de dados (homologacao e corte).
--
-- Executado SEMPRE dentro da mesma transacao unica da carga:
--   psql -X -1 -v ON_ERROR_STOP=1 -f 21_wipe.sql -f data.sql -f 22_post_load.sql
-- Qualquer erro (inclusive nas verificacoes abaixo) desfaz tudo: o banco volta ao estado anterior.
--
-- 1. Verificacoes de seguranca (abortam sem alterar nada):
--    - schema homolog_guard presente (destino e o projeto preparado para a homologacao);
--    - 65 migrations registradas, ultima = 20260516000001;
--    - impressao digital do schema igual a da stack local de referencia (743c2c56...).
--      O bloco WITH abaixo e copia literal das linhas 6-88 de schema_fingerprint.sql.
--      Se o schema mudar (ex.: migrations aditivas da Fase 4A), recalcule o valor esperado.
-- 2. TRUNCATE de todas as tabelas de public e DELETE FROM auth.users (cascata para identities,
--    sessions, mfa_factors etc.), ainda com session_replication_role = origin para que as
--    cascatas de FK funcionem.
-- 3. SET LOCAL session_replication_role = replica: a carga nao dispara triggers de usuario
--    (handle_new_user, updated_at, auditoria, bloqueios) nem checagens de FK. As FKs sao
--    verificadas integralmente depois, em 22_post_load.sql.
--    O Supabase permite este parametro ao papel postgres (supautils.privileged_role_allowed_configs).

-- 0. Exige transacao explicita (psql -1). Fora de um bloco de transacao, SET LOCAL nao tem efeito
--    e a verificacao seguinte aborta ANTES de qualquer alteracao.
SET LOCAL nura_migration.in_tx = 'on';
DO $tx$
BEGIN
  IF coalesce(current_setting('nura_migration.in_tx', true), '') <> 'on' THEN
    RAISE EXCEPTION 'ABORTADO: execute com psql -1 (--single-transaction); nada foi alterado';
  END IF;
END
$tx$;

DO $guard$
DECLARE
  v_count int;
  v_last  text;
  v_fp    text;
BEGIN
  IF to_regnamespace('homolog_guard') IS NULL THEN
    RAISE EXCEPTION 'ABORTADO: schema homolog_guard ausente; o destino nao e o projeto de homologacao preparado';
  END IF;

  SELECT count(*), max(version) INTO v_count, v_last FROM supabase_migrations.schema_migrations;
  IF v_count <> 65 OR v_last <> '20260516000001' THEN
    RAISE EXCEPTION 'ABORTADO: migrations registradas = % (ultima %), esperado 65 (20260516000001)', v_count, v_last;
  END IF;

  -- Inicio da copia literal de schema_fingerprint.sql (linhas 6-88)
  WITH
  ext_objs AS (
    SELECT objid FROM pg_depend WHERE deptype = 'e'
  ),
  app_funcs AS (
    SELECT p.oid, p.proname, pg_get_function_identity_arguments(p.oid) AS args
    FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace
      AND p.oid NOT IN (SELECT objid FROM ext_objs)
  ),
  items(cls, item) AS (
    -- Tabelas e colunas
    SELECT 'columns', format('%s.%s|%s|%s|%s|%s|%s', c.table_name, c.column_name, c.ordinal_position,
           c.data_type, c.udt_name, c.is_nullable, coalesce(c.column_default, ''))
    FROM information_schema.columns c
    JOIN pg_class r ON r.relname = c.table_name AND r.relnamespace = 'public'::regnamespace
    WHERE c.table_schema = 'public' AND r.relkind IN ('r', 'p', 'v', 'm')
    UNION ALL
    -- Constraints
    SELECT 'constraints', format('%s|%s|%s', conrelid::regclass, conname, pg_get_constraintdef(oid))
    FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND conrelid <> 0
    UNION ALL
    -- Indices
    SELECT 'indexes', indexdef FROM pg_indexes WHERE schemaname = 'public'
    UNION ALL
    -- Funcoes da aplicacao (definicao completa)
    SELECT 'functions', pg_get_functiondef(oid) FROM app_funcs
    UNION ALL
    -- Grants de funcoes da aplicacao
    SELECT 'function_acl', format('%s(%s)|%s', proname, args, coalesce((SELECT proacl::text FROM pg_proc WHERE oid = app_funcs.oid), 'default'))
    FROM app_funcs
    UNION ALL
    -- Triggers em public e em auth (ex.: on_auth_user_created)
    SELECT 'triggers', pg_get_triggerdef(t.oid)
    FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
    WHERE NOT t.tgisinternal AND c.relnamespace IN ('public'::regnamespace, 'auth'::regnamespace)
    UNION ALL
    -- Event triggers
    SELECT 'event_triggers', format('%s|%s|%s|%s', evtname, evtevent, evtfoid::regproc, coalesce(evttags::text, ''))
    FROM pg_event_trigger
    WHERE evtname = 'ensure_rls'
    UNION ALL
    -- Policies (public e storage)
    SELECT 'policies', format('%s.%s|%s|%s|%s|%s|%s|%s', schemaname, tablename, policyname, permissive,
           roles::text, cmd, coalesce(qual, ''), coalesce(with_check, ''))
    FROM pg_policies WHERE schemaname IN ('public', 'storage')
    UNION ALL
    -- RLS por tabela
    SELECT 'rls', format('%s|%s|%s', relname, relrowsecurity, relforcerowsecurity)
    FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p')
    UNION ALL
    -- Grants de tabelas
    SELECT 'table_grants', format('%s|%s|%s', table_name, grantee, privilege_type)
    FROM information_schema.role_table_grants
    WHERE table_schema = 'public' AND grantee IN ('anon', 'authenticated', 'service_role', 'PUBLIC')
    UNION ALL
    -- Tipos enum
    SELECT 'enums', format('%s|%s|%s', t.typname, e.enumsortorder, e.enumlabel)
    FROM pg_type t JOIN pg_enum e ON e.enumtypid = t.oid
    WHERE t.typnamespace = 'public'::regnamespace
    UNION ALL
    -- Views e sequencias
    SELECT 'views', format('%s|%s', viewname, definition) FROM pg_views WHERE schemaname = 'public'
    UNION ALL
    SELECT 'sequences', format('%s|%s|%s|%s', sequencename, data_type, increment_by, cycle)
    FROM pg_sequences WHERE schemaname = 'public'
    UNION ALL
    -- Buckets do Storage
    SELECT 'buckets', format('%s|%s|%s|%s', id, public, coalesce(file_size_limit::text, ''),
           coalesce(allowed_mime_types::text, ''))
    FROM storage.buckets
    UNION ALL
    -- Publicacao Realtime
    SELECT 'publication', format('%s.%s', schemaname, tablename)
    FROM pg_publication_tables WHERE pubname = 'supabase_realtime'
    UNION ALL
    -- Extensoes (nome e schema, sem versao)
    SELECT 'extensions', format('%s|%s', e.extname, n.nspname)
    FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
    UNION ALL
    -- Jobs de cron (devem ser zero)
    SELECT 'cron_jobs', format('%s|%s', jobname, active) FROM cron.job
  )
  -- Fim da copia
  , per_class AS (
    SELECT cls, count(*) AS n, md5(string_agg(item, E'\n' ORDER BY item COLLATE "C")) AS h
    FROM items GROUP BY cls
  )
  SELECT md5(string_agg(cls || '|' || n || '|' || h, E'\n' ORDER BY cls COLLATE "C"))
  INTO v_fp
  FROM per_class;

  IF v_fp IS DISTINCT FROM '743c2c566fd5a379d72f5b3a5ccedcfd' THEN
    RAISE EXCEPTION 'ABORTADO: impressao digital do schema divergente (%); rode schema_fingerprint.sql e compare', v_fp;
  END IF;

  RAISE NOTICE 'Verificacoes OK: homolog_guard presente, 65 migrations, schema 743c2c56';
END
$guard$;

-- Limpeza (ainda em session_replication_role = origin)
DO $wipe$
DECLARE
  v_list text;
  v_n    int;
BEGIN
  SELECT string_agg(format('%I.%I', n.nspname, c.relname), ', ' ORDER BY c.relname), count(*)
    INTO v_list, v_n
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p');

  IF v_n <> 30 THEN
    RAISE EXCEPTION 'ABORTADO: esperado 30 tabelas em public, encontrado %', v_n;
  END IF;

  -- O TRUNCATE recria os indices ivfflat vazios e o pgvector emite avisos informativos
  -- ("ivfflat index created with little data"); sao omitidos para nao confundir a saida.
  PERFORM set_config('client_min_messages', 'warning', true);
  EXECUTE 'TRUNCATE TABLE ' || v_list;
  PERFORM set_config('client_min_messages', 'notice', true);
  RAISE NOTICE 'TRUNCATE de % tabelas de public', v_n;
END
$wipe$;

DELETE FROM auth.users;

-- Carga sem triggers de usuario e sem checagem de FK (so nesta transacao)
SET LOCAL session_replication_role = replica;

DO $check$
BEGIN
  IF current_setting('session_replication_role') <> 'replica' THEN
    RAISE EXCEPTION 'ABORTADO: session_replication_role nao ficou em replica (execute com psql -1 / --single-transaction)';
  END IF;
END
$check$;
