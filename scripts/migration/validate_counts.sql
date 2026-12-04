-- validate_counts.sql — contagem e checksum por tabela, calculados no servidor (somente leitura).
--
-- Mesma consulta no banco local de ensaio e no projeto remoto após a carga: os resultados
-- devem ser idênticos. Imprime apenas agregados (nenhum dado pessoal).
--
-- Tabelas: as 30 de public + auth.users, auth.identities, auth.mfa_factors.
-- Colunas: todas as não geradas, na ordem física (= lista de colunas do COPY do backup;
-- confirmado no ensaio). Checksum independente da ordem das linhas:
--   md5(string_agg(md5(ROW(colunas)::text), '' ORDER BY 1))
-- Formatos de saída fixados para que o texto das linhas não dependa da sessão.
-- Execute numa transação (os SET LOCAL valem só nela); via MCP, a chamada já é uma transação.

SET LOCAL TimeZone = 'UTC';
SET LOCAL DateStyle = 'ISO, MDY';
SET LOCAL IntervalStyle = 'postgres';
SET LOCAL extra_float_digits = 1;
SET LOCAL bytea_output = 'hex';

WITH tabs AS (
  SELECT c.oid, n.nspname, c.relname
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE (n.nspname = 'public' AND c.relkind IN ('r', 'p'))
     OR (n.nspname = 'auth' AND c.relname IN ('users', 'identities', 'mfa_factors'))
),
cols AS (
  SELECT t.oid, t.nspname, t.relname,
         string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum) AS col_list
  FROM tabs t
  JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = ''
  GROUP BY 1, 2, 3
),
res AS (
  SELECT nspname, relname,
         query_to_xml(format(
           'SELECT count(*) AS n, coalesce(md5(string_agg(h, '''' ORDER BY h)), '''') AS h '
           'FROM (SELECT md5(ROW(%s)::text) AS h FROM %I.%I) s', col_list, nspname, relname),
           false, true, '') AS x
  FROM cols
)
SELECT nspname || '.' || relname AS tabela,
       (xpath('/row/n/text()', x))[1]::text::bigint AS linhas,
       coalesce((xpath('/row/h/text()', x))[1]::text, '') AS checksum
FROM res
UNION ALL
SELECT '~ auth.users com hash bcrypt $2a$', count(*), ''
FROM auth.users WHERE encrypted_password LIKE '$2a$%'
UNION ALL
SELECT '~ auth.users barrados pelo homolog_guard (403)', count(*), ''
FROM auth.users u
WHERE to_regnamespace('homolog_guard') IS NOT NULL
  AND (homolog_guard.access_token_hook(jsonb_build_object('user_id', u.id, 'claims', '{}'::jsonb)) -> 'error' ->> 'http_code') = '403'
ORDER BY 1;
