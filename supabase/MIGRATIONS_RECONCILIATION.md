# Reconciliação do histórico de migrations (dezembro de 2026)

Contexto: migração do Lovable Cloud (projeto `dikgmythsvmdbdpjdjmc`) para um projeto Supabase próprio. Ver `docs/MIGRATION_PLAN.md`.

A comparação entre os arquivos deste repositório e `supabase_migrations.schema_migrations` do backup de produção (export de 2026-12-03) mostrou o seguinte.

## 1. Migrations recuperadas (5)

As versões abaixo foram aplicadas em produção, mas não estavam no repositório:

- `20251013074456`
- `20251013084700`
- `20251013085109`
- `20251015223329`
- `20251016024328`

O texto delas foi extraído da coluna `statements` do backup e adicionado como `<versão>_recovered_from_backup.sql`.

- O conteúdo é **somente DDL**. O único `INSERT` cria o bucket `document-images` (`ON CONFLICT DO NOTHING`).
- Cada arquivo traz no cabeçalho o sha256 do texto original.
- Sem elas, a cadeia não cria `payments`, `processing_jobs`, `document_blocks`, `document_tables`, `document_images` e `webhook_events`, e as policies de `document_chunks`/`knowledge_documents` ficam mais permissivas que as de produção.

## 2. Arquivos alterados em relação ao texto aplicado no Lovable (3)

Alterações mínimas, cada uma marcada com `[Reconciliação 2026-12]` no próprio arquivo:

| Versão | Problema | Correção |
|---|---|---|
| `20251015003450` | `CREATE EXTENSION pg_cron WITH SCHEMA extensions` falha num banco novo, porque o pg_cron exige `pg_catalog`. O `cron.schedule` chamava a URL fixa do projeto antigo com o JWT anon antigo e sem o header `x-internal-secret` exigido pela função (respondia 401). | Extensão sem `WITH SCHEMA`. Agendamento removido. |
| `20251015154104` | Reagendava o mesmo job com a mesma URL e o mesmo JWT. | Agendamento removido. |
| `20251030024109` | `INSERT` incondicional em `user_roles` com UUID fixo, que viola a FK com `auth.users` num banco vazio. | `INSERT … SELECT … WHERE EXISTS` (no-op num banco vazio; num banco restaurado o papel já vem com os dados). |

O job `finalize-cancellations-hourly` passa a ser criado por `scripts/migration/50_cron.sql`:

- URL e segredo ficam guardados no Vault;
- envia o header `x-internal-secret`;
- é criado desativado e só é ativado no corte.

## 3. Migrations nunca registradas em produção (3)

- `20260505000001`
- `20260510000001`
- `20260516000001`

Elas existem no repositório e seus efeitos já estão no schema de produção, mas não constam em `schema_migrations`. No projeto novo são aplicadas e registradas normalmente.

## 4. Validação

A cadeia completa (65 arquivos) foi aplicada sem erros numa stack local do Supabase (CLI 3.5.0, Postgres 17) e reproduz a estrutura de produção:

- as mesmas 30 tabelas, todas com RLS;
- `vector` e `pg_trgm` em `public`, e `pg_cron` em `pg_catalog`;
- a publicação `supabase_realtime` igual à de produção;
- os 6 buckets da aplicação;
- nenhum job de cron.

O diff completo de schema contra o backup é repetido no ensaio local da Fase 2.

**Atenção:** não fazer merge destes arquivos em `main` antes do corte. O Lovable sincroniza `main` com a produção atual.
