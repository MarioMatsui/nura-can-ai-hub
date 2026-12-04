-- Impressão digital determinística do schema da aplicação (sem dados).
-- Uso: executar a mesma consulta na stack local de referência e no projeto remoto
-- e comparar as linhas (classe, quantidade, md5). Qualquer diferença bloqueia a carga.
-- Objetos de extensões (vector, pg_trgm, etc.) são excluídos via pg_depend (deptype 'e').
-- Versões de extensões são omitidas (podem diferir entre imagem local e plataforma).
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
  -- Índices
  SELECT 'indexes', indexdef FROM pg_indexes WHERE schemaname = 'public'
  UNION ALL
  -- Funções da aplicação (definição completa)
  SELECT 'functions', pg_get_functiondef(oid) FROM app_funcs
  UNION ALL
  -- Grants de funções da aplicação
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
  -- Views e sequências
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
  -- Publicação Realtime
  SELECT 'publication', format('%s.%s', schemaname, tablename)
  FROM pg_publication_tables WHERE pubname = 'supabase_realtime'
  UNION ALL
  -- Extensões (nome e schema, sem versão)
  SELECT 'extensions', format('%s|%s', e.extname, n.nspname)
  FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
  UNION ALL
  -- Jobs de cron (devem ser zero)
  SELECT 'cron_jobs', format('%s|%s', jobname, active) FROM cron.job
)
SELECT cls, count(*) AS n, md5(string_agg(item, E'\n' ORDER BY item COLLATE "C")) AS md5
FROM items
GROUP BY cls
ORDER BY cls;
