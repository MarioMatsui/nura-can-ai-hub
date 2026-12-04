-- 22_post_load.sql - verificacao e finalizacao, na MESMA transacao da carga (ver 21_wipe.sql).
--
-- 1. Volta session_replication_role para origin e client_min_messages para notice.
-- 2. Verifica TODAS as foreign keys cujas tabelas filhas estao em public ou auth: como a carga
--    rodou em modo replica (sem checagem de FK), um unico orfao aborta a transacao inteira e
--    nada e gravado. Semantica MATCH SIMPLE: linhas com alguma coluna da FK nula sao ignoradas,
--    como no proprio Postgres.
-- 3. ANALYZE das tabelas de public (estatisticas do planejador).
-- 4. Imprime somente contagens por tabela (nenhum dado pessoal).

SET LOCAL session_replication_role = origin;
-- O data.sql gerado pelo pg_restore faz SET client_min_messages = warning; restaura os avisos.
SET LOCAL client_min_messages = notice;

DO $fk$
DECLARE
  r        record;
  v_sql    text;
  v_orph   bigint;
  v_bad    text := '';
  v_checked int := 0;
BEGIN
  FOR r IN
    SELECT con.conname,
           con.conrelid::regclass  AS child,
           con.confrelid::regclass AS parent,
           (SELECT string_agg(format('c.%I IS NOT NULL', a.attname), ' AND ' ORDER BY k.ord)
              FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, ord)
              JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum) AS not_null,
           (SELECT string_agg(format('p.%I = c.%I', pa.attname, ca.attname), ' AND ' ORDER BY k.ord)
              FROM unnest(con.conkey, con.confkey) WITH ORDINALITY AS k(cnum, pnum, ord)
              JOIN pg_attribute ca ON ca.attrelid = con.conrelid  AND ca.attnum = k.cnum
              JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.pnum) AS join_cond
    FROM pg_constraint con
    JOIN pg_class cl ON cl.oid = con.conrelid
    WHERE con.contype = 'f'
      AND cl.relnamespace IN ('public'::regnamespace, 'auth'::regnamespace)
    ORDER BY 1
  LOOP
    v_sql := format('SELECT count(*) FROM %s c WHERE %s AND NOT EXISTS (SELECT 1 FROM %s p WHERE %s)',
                    r.child, r.not_null, r.parent, r.join_cond);
    EXECUTE v_sql INTO v_orph;
    v_checked := v_checked + 1;
    IF v_orph > 0 THEN
      v_bad := v_bad || format('%s (%s -> %s): %s orfao(s); ', r.conname, r.child, r.parent, v_orph);
    END IF;
  END LOOP;

  IF v_bad <> '' THEN
    RAISE EXCEPTION 'ABORTADO: violacao de foreign key apos a carga: %', v_bad;
  END IF;
  RAISE NOTICE 'Foreign keys verificadas: % constraints, zero orfaos', v_checked;
END
$fk$;

DO $an$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT format('%I.%I', n.nspname, c.relname) AS t
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    ORDER BY 1
  LOOP
    EXECUTE 'ANALYZE ' || r.t;
  END LOOP;
END
$an$;

-- Contagens (somente numeros)
SELECT format('%I.%I', n.nspname, c.relname) AS tabela,
       (xpath('/row/n/text()',
              query_to_xml(format('SELECT count(*) AS n FROM %I.%I', n.nspname, c.relname), false, true, '')
       ))[1]::text::bigint AS linhas
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE (n.nspname = 'public' AND c.relkind IN ('r', 'p'))
   OR (n.nspname = 'auth' AND c.relname IN ('users', 'identities', 'mfa_factors'))
ORDER BY n.nspname DESC, c.relname;
