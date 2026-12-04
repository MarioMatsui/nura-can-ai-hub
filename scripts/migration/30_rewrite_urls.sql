-- 30_rewrite_urls.sql - controlled correction of Storage URLs that point to the old project.
--
-- Scope (inventory of Phases 0 and 3): the only absolute URLs of the old project in the database
-- are messages.attachments[].storage_url (chat-attachments). The application reads
-- attachments[].file_path, never storage_url; the value is the getPublicUrl() form of a PRIVATE
-- bucket, so it did not work in the old project either. Only the host is replaced, keeping the
-- exact same form, so the data stays consistent with the project that now holds the files.
--
-- Rules
--  - Must run inside an explicit transaction (psql -1, or BEGIN ... COMMIT). Aborts otherwise.
--  - Only elements whose storage_url is EXACTLY
--      https://dikgmythsvmdbdpjdjmc.supabase.co/storage/v1/object/public/chat-attachments/<file_path>
--    are changed. If any reference to the old host exists in any other form or in any other
--    text/json column of public, the script aborts without changing anything.
--  - Idempotent: a second run changes 0 rows.
--  - messages has no triggers; nothing else in the row changes.
--  - Prints only counts.
-- Run again after the final reload at the cutover (Phase 8).

SET LOCAL nura_migration.in_tx = 'on';

DO $chk$
BEGIN
  IF current_setting('nura_migration.in_tx', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'ABORTADO: execute dentro de uma transacao explicita (psql -1 ou BEGIN/COMMIT)';
  END IF;
END
$chk$;

DO $rw$
DECLARE
  v_old_host  constant text := 'https://dikgmythsvmdbdpjdjmc.supabase.co/';
  v_old       constant text := 'https://dikgmythsvmdbdpjdjmc.supabase.co/storage/v1/object/public/chat-attachments/';
  v_new       constant text := 'https://pbmaoogulctyeclskstq.supabase.co/storage/v1/object/public/chat-attachments/';
  v_elems_old int;
  v_elems_ok  int;
  v_rows      int;
  v_left      int;
  v_other     text := '';
  r           record;
  n           bigint;
BEGIN
  -- 1. Any reference to the old host outside messages.attachments? Abort.
  FOR r IN
    SELECT c.table_name, c.column_name
    FROM information_schema.columns c
    JOIN pg_class k ON k.relname = c.table_name AND k.relnamespace = 'public'::regnamespace AND k.relkind = 'r'
    WHERE c.table_schema = 'public'
      AND c.data_type IN ('text', 'jsonb', 'json', 'character varying', 'ARRAY')
      AND NOT (c.table_name = 'messages' AND c.column_name = 'attachments')
  LOOP
    EXECUTE format('SELECT count(*) FROM public.%I WHERE %I::text LIKE %L', r.table_name, r.column_name, '%dikgmythsvmdbdpjdjmc%')
      INTO n;
    IF n > 0 THEN
      v_other := v_other || format('%s.%s (%s); ', r.table_name, r.column_name, n);
    END IF;
  END LOOP;
  IF v_other <> '' THEN
    RAISE EXCEPTION 'ABORTADO: referencias ao projeto antigo fora de messages.attachments: %', v_other;
  END IF;

  -- 2. Every old-host element of messages.attachments must be in the expected exact form.
  SELECT count(*) FILTER (WHERE e->>'storage_url' LIKE v_old_host || '%'),
         count(*) FILTER (WHERE e->>'storage_url' = v_old || (e->>'file_path'))
    INTO v_elems_old, v_elems_ok
  FROM public.messages m,
       jsonb_array_elements(CASE WHEN jsonb_typeof(m.attachments) = 'array' THEN m.attachments ELSE '[]'::jsonb END) e;

  IF (SELECT count(*) FROM public.messages
       WHERE attachments IS NOT NULL AND jsonb_typeof(attachments) <> 'array'
         AND attachments::text LIKE '%dikgmythsvmdbdpjdjmc%') > 0 THEN
    RAISE EXCEPTION 'ABORTADO: attachments fora do formato de lista contem o host antigo';
  END IF;
  IF v_elems_old <> v_elems_ok THEN
    RAISE EXCEPTION 'ABORTADO: % URLs antigas, mas so % na forma esperada', v_elems_old, v_elems_ok;
  END IF;

  -- 3. Replace the host only.
  UPDATE public.messages m
     SET attachments = (
           SELECT jsonb_agg(
                    CASE WHEN e->>'storage_url' = v_old || (e->>'file_path')
                         THEN jsonb_set(e, '{storage_url}', to_jsonb(v_new || (e->>'file_path')))
                         ELSE e END
                    ORDER BY t.ord)
           FROM jsonb_array_elements(m.attachments) WITH ORDINALITY AS t(e, ord))
   WHERE jsonb_typeof(m.attachments) = 'array'
     AND EXISTS (SELECT 1 FROM jsonb_array_elements(m.attachments) x
                  WHERE x->>'storage_url' = v_old || (x->>'file_path'));
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  SELECT count(*) INTO v_left FROM public.messages WHERE attachments::text LIKE '%dikgmythsvmdbdpjdjmc%';
  IF v_left <> 0 THEN
    RAISE EXCEPTION 'ABORTADO: restaram % mensagens com o host antigo', v_left;
  END IF;

  RAISE NOTICE 'URLs corrigidas: % elementos em % mensagens; restantes com host antigo: 0', v_elems_ok, v_rows;
END
$rw$;
