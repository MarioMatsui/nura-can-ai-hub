# Plano de migração — nura-can-ai-hub: Lovable Cloud → Netlify + Supabase próprio

## Contexto

A aplicação (React 18 + Vite 5 + 18 Edge Functions + Postgres/Auth/Storage) roda hoje no Lovable Cloud, projeto Supabase gerenciado `dikgmythsvmdbdpjdjmc`. O objetivo é operar 100% fora do Lovable, preservando dados, contas (inclusive hashes de senha), assinaturas Stripe, arquivos, regras de negócio, UX/UI e desempenho.

Esta etapa é **somente planejamento**. Após a aprovação, a única ação será gravar este plano em `docs/MIGRATION_PLAN.md` no branch `claude/dazzling-hopper-jjq0aq`, sem alterar código. Cada fase de execução exige uma nova autorização explícita.

**Decisões confirmadas pelo usuário**

| Tema | Decisão |
|---|---|
| IA | Google Gemini API direta (AI Studio), pelo endpoint compatível com OpenAI |
| Storage | Função temporária no projeto Lovable, protegida por segredo e removida ao final |
| Insumos já disponíveis | Backup `.backup` do Lovable e projeto Supabase novo e vazio |

**Fontes oficiais consultadas**
- [Lovable – exportação/backups](https://docs.lovable.dev/features/database-backups.md): a exportação é um arquivo pg_restore em formato custom, com schema, dados, usuários e hashes de senha. Ela **não inclui** Storage, código das functions, secrets, configuração dos provedores de login nem API keys.
- [Lovable – Cloud](https://docs.lovable.dev/integrations/cloud.md) e [hospedagem externa](https://docs.lovable.dev/tips-tricks/external-deployment-hosting.md): não há migração em um passo. Auth, secrets e IA precisam ser reconfigurados.
- [Lovable AI](https://docs.lovable.dev/features/ai.md): o gateway responde 429 (limite de taxa) e 402 (créditos esgotados) e recomenda substituí-lo por uma chave própria em uma Edge Function.
- [Supabase – backup/restore](https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore.md) e [migração de usuários de Auth](https://supabase.com/docs/guides/troubleshooting/migrating-auth-users-between-projects.md): os tokens antigos são invalidados quando a chave de assinatura muda; o Storage precisa ser migrado à parte; extensões, webhooks e configuração de Auth são refeitos manualmente.
- [Supabase – secrets](https://supabase.com/docs/guides/functions/secrets) e [API keys](https://supabase.com/docs/guides/api/api-keys): as chaves `anon` e `service_role` serão descontinuadas no **início de 2027**, e já existem as chaves `sb_publishable_`/`sb_secret_`.
- [Supabase – Google](https://supabase.com/docs/guides/auth/social-login/auth-google) e [redirect URLs](https://supabase.com/docs/guides/auth/redirect-urls).
- [Netlify – Vite](https://docs.netlify.com/build/frameworks/framework-setup-guides/vite/), [rewrites para SPA](https://docs.netlify.com/routing/redirects/rewrites-proxies/) e [variáveis de ambiente](https://docs.netlify.com/environment-variables/overview/).
- [Gemini – compatibilidade com OpenAI](https://ai.google.dev/gemini-api/docs/openai): URL base `https://generativelanguage.googleapis.com/v1beta/openai/`, com streaming e entrada de imagem. O suporte ainda está em beta.

---

## 1. Achados da auditoria (com evidências)

### 1.1 Dependências remanescentes do Lovable

| # | Evidência | Impacto | Ação |
|---|---|---|---|
| L1 | `package.json` → `"@lovable.dev/cloud-auth-js": "^1.1.1"`; `src/integrations/lovable/index.ts` (`createLovableAuth()` → `lovableAuth.signInWithOAuth` → `supabase.auth.setSession(result.tokens)`) | O login com Google passa pelo broker OAuth do Lovable e deixa de funcionar fora dele | Substituir por `supabase.auth.signInWithOAuth` nativo |
| L2 | `src/components/auth/GoogleAuthButton.tsx:5,17-19` → `lovable.auth.signInWithOAuth("google", { redirect_uri: window.location.origin + "/auth/login-callback" })` | Único consumidor de L1 | Trocar a chamada, mantendo o botão e o callback como estão |
| L3 | `supabase/functions/chat-ai/index.ts:301,642,1007-1018` → `fetch('https://ai.gateway.lovable.dev/v1/chat/completions')`, `LOVABLE_API_KEY`, `model 'google/gemini-2.5-pro'`, `max_tokens: 8000`, `stream: true` | O chat inteiro depende do gateway | Apontar para a API Gemini direta |
| L4 | `supabase/functions/generate-prescription/index.ts:10,345-352` (extração com `google/gemini-2.5-flash`, multimodal) e `:1128-1139` (geração com `google/gemini-2.5-pro`, `max_tokens: 8000`, sem streaming) | A geração de prescrições depende do gateway | Idem |
| L5 | `vite.config.ts:4,12` → `componentTagger()` de `lovable-tagger` (somente em modo development) | Não afeta o build de produção | Remover o plugin e a devDependency (baixo risco) |
| L6 | `index.html:24,26,27` → `og:image`/`twitter:image` em `https://lovable.dev/opengraph-image-p98pqg.png`, `twitter:site @lovable_dev`; `index.html:50` CSP `connect-src … https://*.lovableai.com https://*.lovable.app` | Prévia de compartilhamento com a marca Lovable e CSP com domínios legados | Trocar a imagem OG por um asset próprio em `public/` (é metadado, não UI) e remover os domínios Lovable da CSP |
| L7 | `supabase/config.toml:1` → `project_id = "dikgmythsvmdbdpjdjmc"` | O CLI apontaria para o projeto antigo | Atualizar para o novo ref |
| L8 | `supabase/migrations/20251015003450_*.sql:15` e `20251015154104_*.sql:14` → `net.http_post(url:='https://dikgmythsvmdbdpjdjmc.supabase.co/functions/v1/finalize-cancellations', headers … "Bearer eyJ…"` (JWT com `role: anon`, decodificado) | O cron aponta para o projeto antigo, com URL e chave fixas | Recriar o job no projeto novo (Fase 4) |
| L9 | `.env` (versionado, **repositório público**) → `VITE_SUPABASE_URL/PROJECT_ID/PUBLISHABLE_KEY` do projeto antigo e mais 11 `VITE_*` | Valores públicos (anon, `pk_live`, price IDs); o histórico do Git não contém `sk_live`, `whsec_`, `service_role` nem `LOVABLE_API_KEY` (verificado com `git log -S`) | Passar a usar as variáveis de ambiente da Netlify e um `.env.example` |
| L10 | `src/integrations/supabase/client.ts:1` e `src/integrations/lovable/index.ts:1` → "auto-generated by Lovable" | O editor Lovable pode regenerar esses arquivos se continuar conectado ao GitHub | Desconectar o Lovable do repositório após a migração |
| L11 | Documentação (`README.md`, `DEPLOY.md`, `ARCHITECTURE.md`, `baseline/*`, `.lovable/`) cita o Lovable e `LOVABLE_API_KEY` | Apenas documentação | Atualizar o `DEPLOY.md`/`README` na fase final |

### 1.2 Achados críticos (bloqueiam ou tornam arriscada a migração)

1. **As migrations NÃO reconstroem o banco.** Seis tabelas presentes em `src/integrations/supabase/types.ts` não são criadas por nenhuma migration: `payments` (usada em `stripe-webhook/index.ts:138`), `document_blocks`, `document_images`, `document_tables`, `processing_jobs` e `webhook_events`. Além disso:
   - O bucket `document-images` só aparece em policies (`20260429003010_*.sql:137,160`) e nunca é criado.
   - `20251030024109_*.sql` insere `user_roles` com um UUID fixo, sem `WHERE EXISTS`. Em um banco vazio, isso viola a FK com `auth.users`.
   - Há DML de dados de produção: `20251015154146_*.sql` faz `DELETE` por id fixo, e há vários `UPDATE public.profiles/user_plans`.
   - **Consequência:** a fonte da verdade é o `.backup`, e não as migrations.
2. **O cron de cancelamento provavelmente está quebrado em produção.** `finalize-cancellations/index.ts:16-19` exige o header `x-internal-secret`, mas o job versionado envia apenas `Authorization: Bearer <anon>`, o que resulta em 401 a cada hora. É preciso confirmar no backup (`cron.job`) se alguém corrigiu o job manualmente.
   - **Risco na migração:** se `cron.job` for restaurado, o banco novo continuará chamando o projeto **antigo**.
3. **URLs absolutas do projeto antigo gravadas em dados.** `ChatArea.tsx:203` e `BlogEditor.tsx:163` usam `getPublicUrl()` e persistem URLs `https://dikgmythsvmdbdpjdjmc.supabase.co/storage/v1/...` (em `messages.attachments[].storage_url` e nos posts do blog). Essas URLs quebram quando o Lovable for desligado e exigem reescrita controlada.
4. **Fim das chaves legadas no início de 2027.** Hoje (2026-12-03), 17 functions usam `SUPABASE_SERVICE_ROLE_KEY` e o frontend usa a chave `anon` (JWT). O projeto novo deve nascer com `sb_publishable_`/`sb_secret_`, com fallback para as legadas.
5. **Anexos PDF e DOCX no chat** são enviados como `image_url` com data URI (`chat-ai/index.ts:900-960`). O endpoint OpenAI-compat do Gemini documenta entrada de **imagem**; para PDF isso não está garantido, e o Gemini não suporta DOCX nativamente.
   - **Conclusão:** é preciso testar o comportamento atual em produção e no Gemini direto antes do corte. Se o PDF falhar no endpoint compatível, usar um adaptador para a API nativa (`streamGenerateContent?alt=sse` com `inline_data`) que reemita deltas no formato OpenAI, sem mudar o frontend.
6. **Contabilização de uso:** `chat-ai/index.ts:~1100` lê `json.usage` do stream para gravar `ai_usage`. No Gemini direto é preciso enviar `stream_options: { include_usage: true }` e validar que `usage` chega no último chunk.

### 1.3 Outros achados (pré-existentes — registrar, não corrigir sem aprovação)

- **Senha:** `ForgotPassword.tsx:45` redireciona para `/auth/reset-password`, mas essa rota **não existe** em `App.tsx` (vai para `NotFound`). O fluxo de recuperação de senha já está quebrado hoje.
- **Checkout:** `create-checkout-session` usa `verify_jwt=false`, não autentica e aceita `metadata.user_id` e `customer_email` vindos do cliente. Um usuário poderia vincular uma assinatura a outro `user_id`. Recomenda-se uma correção separada.
- **Idempotência do webhook:** `stripe-webhook/index.ts:82-104` grava `processed_webhooks` **antes** de processar. Se o processamento falhar, o retry do Stripe é descartado como duplicado.
- **Price IDs:** `stripe-webhook` lê os price IDs de secrets chamados `VITE_PRICE_*` (`:108-115`). Esses nomes precisam existir como secrets das Edge Functions no projeto novo.
- **Dados de saúde em log:** `chat-ai` registra trechos das mensagens dos usuários (`User message: "…"`), o que é dado sensível (LGPD). Avaliar a remoção numa fase posterior.
- **Imports Deno:** `deno.land/std@0.168/0.190 serve`, `deno.land/x/xhr`, `esm.sh/stripe@14.21.0`, `esm.sh/@hyzyla/pdfium` e `imagescript`. Manter como estão, salvo falha comprovada de deploy em staging (sem refatoração desnecessária).
- **CORS:** `*` em todas as functions. Manter por paridade; opcionalmente restringir ao domínio depois do corte.
- **OpenAI:** não há uso no código (nenhum `api.openai.com` nem `OPENAI_API_KEY`). Restam apenas `document_chunks.embedding vector(1536)`, o índice `ivfflat` e `search_similar_chunks` (`20251010230531_*.sql`). O RAG atual usa `ILIKE` (`chat-ai searchKnowledgeBase`, 15 consultas e `limit(5)`) e não precisa de embeddings. Trata-se de dependência **legada**: nenhuma chave OpenAI é necessária.
- **Brevo (em uso):** `validate-signup` e `complete-profile` usam `/v3/contacts`; `send-cancellation-email` usa `/v3/smtp/email`. `api.brevo.com` na CSP do frontend é legado, pois o frontend não chama o Brevo.
- **Fluxos de Auth (ok para Supabase nativo):**
  - Cadastro: `admin.createUser` com `email_confirm: true` (`validate-signup:207`).
  - Conclusão de perfil: `getClaims`, `updateUserById` e `generateLink` (`complete-profile`).
  - Senha e e-mail: login com senha, troca de e-mail e de senha (`SettingsModal`).
  - Os e-mails de Auth (reset e troca de e-mail) exigem SMTP próprio.
- **Realtime:** `useAppSettings.ts:24` e `usePlanSettings.ts:49` dependem de `app_settings`/`plan_settings` na publicação `supabase_realtime` (`20260503020058_*.sql`). A publicação precisa ser recriada.
- **Build:** coexistem `bun.lock`, `bun.lockb` e `package-lock.json`. Padronizar em npm (`npm ci`) e fixar `NODE_VERSION=20`. `public/apreNura.mp4` tem 60 MB (servido como asset; atenção à banda).
- **Repositório público:** backups, dumps, listas de usuários e logs de reconciliação **nunca** podem ser versionados.

---

## 2. Arquitetura-alvo

- **Netlify:** SPA estática (`npm run build` → `dist`), rewrite `/* /index.html 200` e variáveis `VITE_*` no escopo Builds.
- **Supabase próprio:** Postgres restaurado do backup, Auth nativo (e-mail/senha e Google com OAuth client próprio), Storage com os 6 buckets, 18 Edge Functions, pg_cron e pg_net com segredo no Vault.
- **Serviços externos:** Gemini API (`GEMINI_API_KEY`), Stripe (mesma conta, novo endpoint de webhook) e Brevo (mesma conta, API e SMTP).

**Secrets das Edge Functions no projeto novo**

| Secret | Origem |
|---|---|
| `GEMINI_API_KEY` | Novo |
| `STRIPE_SECRET_KEY` | Dashboard do Stripe |
| `STRIPE_WEBHOOK_SECRET` | Novo `whsec_` |
| `BREVO_API_KEY` | Brevo |
| `INTERNAL_FUNCTIONS_SECRET` | Novo valor aleatório |
| `APP_BASE_URL`, `STRIPE_SUCCESS_URL`, `STRIPE_CANCEL_URL` | Configuração |
| `VITE_PRICE_*` (8) | Os mesmos price IDs |

`SUPABASE_URL` e as chaves Supabase são injetadas automaticamente.

---

## 3. Fases (ordenadas por dependência)

### Fase 0 — Inventário e verificações somente leitura (sem tocar produção)

**Workdir local fora do Git:** `~/nura-migration/`. O `.gitignore` recebe `migration-workdir/`, `*.backup`, `*.dump`, `*.sql.gz` e `.env.migration`.

1. **Inspecionar o backup**
   - `pg_restore -l nura.backup > toc.txt`.
   - Registrar a versão do Postgres de origem e garantir `pg_restore ≥ 16` e versão da origem ≤ versão do projeto novo.
   - Confirmar a presença de `auth.users`, `auth.identities`, `storage.buckets`, `storage.objects`, `cron.job`, `supabase_migrations.schema_migrations` e `vault.secrets`.
2. **Restaurar o backup num Postgres local descartável** (imagem `supabase/postgres` na mesma versão do projeto novo) e gerar `baseline_counts.csv` com:
   - `count(*)` e checksum (`md5(string_agg(t::text, '' ORDER BY pk))`) por tabela de `public` e `auth.users`/`auth.identities`;
   - `storage.objects` por bucket (quantidade e soma de `metadata->>'size'`).
3. **Confirmar no restore local:**
   - o conteúdo de `cron.job` (achado 1.2-2);
   - a contagem de URLs do projeto antigo em colunas `text`/`jsonb` (achado 1.2-3), via script de varredura em `information_schema.columns`;
   - `document_chunks.embedding IS NOT NULL` (confirma que o pgvector é legado);
   - a existência dos 6 buckets, incluindo `document-images`.
4. **Levantar no painel do Lovable (somente leitura)**, registrando apenas os **nomes**:
   - os secrets configurados;
   - os provedores de Auth ativos e se a confirmação de e-mail está ligada;
   - templates de e-mail e SMTP;
   - Site URL e redirect URLs.
5. **Gemini:** `GET https://generativelanguage.googleapis.com/v1beta/models` com a chave nova, para confirmar a disponibilidade de `gemini-2.5-pro` e `gemini-2.5-flash`. Se algum estiver descontinuado, escolher o sucessor e submetê-lo aos testes de regressão do §5.
6. **Stripe (somente leitura):**
   - listar os endpoints de webhook e os eventos assinados (os 5 tratados: `checkout.session.completed`, `customer.subscription.created/updated/deleted`, `invoice.payment_succeeded/failed`);
   - conferir a configuração do Customer Portal.

**Aceite:** relatório da Fase 0 com contagens, versões e as confirmações acima, sem nenhum dado pessoal versionado.

### Fase 1 — Preparar o projeto Supabase novo (vazio, não público)

1. Região e plano equivalentes; Postgres major ≥ origem.
2. Ativar as extensões `vector`, `pg_trgm`, `pg_cron` e `pg_net` (schema `extensions`) e o Vault.
3. Criar as chaves `sb_publishable_` e `sb_secret_`.
4. **Auth (manual no dashboard):**
   - Site URL: domínio de produção atual.
   - Redirect URLs: `https://<domínio>/**`, `https://**--<site>.netlify.app/**` e `http://localhost:8080/**`.
   - SMTP próprio via Brevo, com remetente verificado e templates de reset e troca de e-mail em PT-BR equivalentes aos atuais.
   - Paridade de política de senha e confirmação de e-mail com o Lovable.
5. **Google OAuth:**
   - Criar um OAuth Client próprio no Google Cloud, com redirect URI `https://<novo-ref>.supabase.co/auth/v1/callback` e origens com o domínio e as URLs da Netlify.
   - Configurar a tela de consentimento em produção (com verificação, se necessária).
   - O `sub` do Google é por conta, então os vínculos em `auth.identities` devem ser preservados. Validar com uma conta real na Fase 7.

**Aceite:** projeto acessível somente pela equipe, extensões listadas e provedores configurados.

### Fase 2 — Restauração do banco (backup → projeto novo)

Script: `scripts/migration/20_restore_db.sh`. Ele é idempotente sobre um banco vazio, lê a conexão de variável de ambiente, nunca recebe a conexão como argumento e registra o log sem dados.

1. **Gerar uma lista TOC filtrada** (`pg_restore -l` → filtro → `-L restore.list`) contendo:
   - schema `public` completo (tipos, tabelas, funções, triggers, índices, policies, grants);
   - **dados** de `auth.users`, `auth.identities` e `auth.mfa_factors`, se houver;
   - `supabase_migrations.schema_migrations`;
   - dados de `storage.buckets` e `storage.objects` (metadados);
   - **policies de `storage.objects`**;
   - o trigger `on_auth_user_created` em `auth.users`.
2. **Excluir da lista:**
   - `auth.sessions`, `auth.refresh_tokens`, `auth.flow_state`, `auth.one_time_tokens` (sem efeito após a troca de chave de assinatura) e `auth.schema_migrations`;
   - `storage.migrations`;
   - `cron.*`, `net.*`, `vault.*`, `realtime.*`, `extensions.*`;
   - DDL dos schemas gerenciados (`auth`, `storage`), exceto os itens listados no passo 1.
3. **Ordem de restauração:**
   1. pre-data de `public`;
   2. dados de `auth`, com `PGOPTIONS='-c session_replication_role=replica'` para não disparar `handle_new_user` nem duplicar perfis;
   3. dados de `public` e `storage`, também em modo replica;
   4. post-data (índices, FKs, triggers);
   5. policies de storage.
   - Usar `--no-owner --single-transaction --exit-on-error` onde possível. Erros esperados de ownership `supabase_admin` são tratados por uma lista de exclusão documentada.
4. **Pós-restauração:**
   - recriar a publicação realtime com as mesmas tabelas da origem, conferidas em `pg_publication_tables` no restore local. A migration `20260503020058_*.sql:25` adiciona apenas `app_settings`, mas o frontend também escuta `plan_settings` (`usePlanSettings.ts:49-55`); verificar se esta tabela está na publicação em produção;
   - executar `ANALYZE`;
   - conferir os grants para `anon`, `authenticated` e `service_role`.
5. **Histórico de migrations:**
   - manter `supabase_migrations.schema_migrations` restaurado, para que as 60 versões constem como aplicadas;
   - gerar `supabase db dump --schema public` do projeto novo como snapshot de referência (somente schema, sem dados), para recuperação de desastre, já que as migrations não reproduzem o banco.
6. **Reescrita de URLs** (`30_rewrite_urls.sql`, transacional, com relatório antes e depois):
   - substituir `https://dikgmythsvmdbdpjdjmc.supabase.co/storage/v1/` pelo novo ref, apenas nas colunas identificadas na Fase 0;
   - executar **somente após** o Storage estar copiado.

**Aceite:**
- contagens e checksums idênticos ao `baseline_counts.csv`, exceto nas tabelas excluídas intencionalmente;
- `SELECT count(*) FROM auth.users` igual ao da origem;
- `encrypted_password` idêntico em uma amostra por hash md5;
- triggers, policies e funções iguais ao restore local (diff de `pg_dump --schema-only` local × novo sem diferenças em `public`).

### Fase 3 — Transferência do Storage (6 buckets)

Buckets: `knowledge-documents`, `chat-attachments`, `blog-images` (público), `prescription-files`, `prescription-files-pages` e `document-images`.

1. **Função temporária no Lovable** (exige autorização explícita, pois altera o projeto atual): `export-storage-tmp`.
   - Usa `verify_jwt=false` e valida o header `x-export-secret` contra um secret aleatório de uso único.
   - Endpoints apenas de **leitura**: listar `storage.objects` paginado (bucket, name, metadata, owner, owner_id, created_at, updated_at) e gerar signed URLs de 1 h em lote.
   - Não faz escrita nem remoção.
   - Deploy pelo fluxo do Lovable.
2. **Script local** `40_copy_storage.ts` (Node, Supabase JS):
   - baixa cada objeto pela signed URL;
   - calcula o sha256;
   - envia ao projeto novo com o **mesmo path**, `contentType` e `cacheControl`, usando `upsert: false`;
   - grava um manifest (path, tamanho, sha256) **fora do Git**;
   - é retomável (pula itens já presentes com o mesmo hash).
3. **Reconciliação de metadados** (`41_reconcile_storage_meta.sql`): atualizar `owner`, `owner_id`, `user_metadata`, `created_at` e `updated_at` em `storage.objects` a partir dos valores do dump, casando por `bucket_id` + `name`. As policies usam o prefixo de pasta `auth.uid()`, preservado pelo path.
4. **Bucket config:** garantir que `public`, `file_size_limit` e `allowed_mime_types` são iguais à origem, por comparação com a tabela `storage.buckets` restaurada.
5. **Encerramento:** remover a função temporária e o secret do Lovable.

**Aceite:**
- 100% dos objetos com o mesmo path, tamanho e sha256 (manifest de origem × destino);
- download por usuário autenticado respeitando as RLS, testado por bucket;
- URL pública de `blog-images` funcionando.

### Fase 4 — Edge Functions (código mínimo + deploy no projeto novo)

Alterações de código (branch próprio, revisão antes do merge):

1. **IA (`chat-ai`, `generate-prescription`)**
   - Criar `supabase/functions/_shared/ai.ts` com a URL base `https://generativelanguage.googleapis.com/v1beta/openai/chat/completions`, `Authorization: Bearer ${GEMINI_API_KEY}` e o mapeamento de modelos `google/gemini-2.5-pro → gemini-2.5-pro` e `google/gemini-2.5-flash → gemini-2.5-flash`.
   - Trocar somente o `fetch`, a chave e os nomes de modelo nos três pontos citados em L3 e L4. **Prompts, RAG, `max_tokens`, parsing SSE e persistência não mudam.**
   - Adicionar `stream_options: { include_usage: true }` no chat.
   - Mapear 429 do Gemini para o 429 atual. O Gemini não retorna 402; erro de cota/billing vira 429 ou 403 → manter as mensagens atuais.
   - Se o teste de PDF via `image_url` falhar: implementar em `_shared/ai.ts` um adaptador para a API nativa `:streamGenerateContent?alt=sse` (`inline_data`) que produz deltas `choices[0].delta.content` e `usage`. O consumidor continua idêntico.
2. **Chaves Supabase:** helper `_shared/env.ts` com `getServiceKey()` = `JSON.parse(SUPABASE_SECRET_KEYS).default ?? SUPABASE_SERVICE_ROLE_KEY` e o equivalente para a publishable. Substituir as leituras diretas (padrão repetido nas 17 functions; exemplos: `chat-ai/index.ts:650`, `stripe-webhook/index.ts:77`).
3. **`verify_jwt`:** validar em staging o comportamento com chaves novas e JWT signing keys.
   - Todas as functions com `verify_jwt=true` já validam o usuário no código (`getUser`/`getClaims`).
   - Se o gateway rejeitar, mudar para `verify_jwt=false` **somente** nas functions que já autenticam no código.
4. **`supabase/config.toml`:** atualizar o `project_id` para o novo ref.
5. **Cron** (`50_cron.sql`, aplicado manualmente, não como migration versionada com segredo):
   - guardar `project_url` e `internal_functions_secret` no Vault;
   - `cron.schedule('finalize-cancellations-hourly','0 * * * *', …net.http_post(url := <vault>/functions/v1/finalize-cancellations, headers := jsonb_build_object('Content-Type','application/json','x-internal-secret', <vault>)))`.
   - Isso corrige o achado 1.2-2 sem mudar a regra de negócio.
   - Criar o job **desativado** até o corte, para não finalizar cancelamentos em duplicidade com o sistema antigo.
6. **Deploy e secrets:** `supabase functions deploy --project-ref <novo>` das 18 functions e `supabase secrets set --env-file` (arquivo local fora do Git, apagado em seguida).

**Aceite:**
- as 18 functions implantadas, com `OPTIONS` respondendo CORS;
- cada function respondendo 401 sem credencial onde aplicável;
- os testes do §5 aprovados.

### Fase 5 — Frontend (código mínimo) e Netlify

1. **Login com Google:** em `GoogleAuthButton.tsx`, usar `supabase.auth.signInWithOAuth({ provider: 'google', options: { redirectTo: window.location.origin + '/auth/login-callback' } })`. Remover `src/integrations/lovable/` e a dependência `@lovable.dev/cloud-auth-js`. `LoginCallback.tsx` já espera a sessão via `getSession()` (o `detectSessionInUrl` padrão do supabase-js processa o retorno), então não muda.
2. **Vite:** remover `lovable-tagger` de `vite.config.ts` e do `package.json`.
3. **`index.html`:** trocar `og:image`/`twitter:image` por um asset próprio e remover `@lovable_dev`, `*.lovable.app`, `*.lovableai.com` e `api.brevo.com` da CSP. Manter `*.supabase.co`; se for usado domínio customizado do Supabase, incluí-lo.
4. **`netlify.toml`** (novo):
   - `[build] command = "npm ci && npm run build"`, `publish = "dist"`, `environment.NODE_VERSION = "20"`;
   - redirect `/* → /index.html 200`;
   - headers de cache longo para `/assets/*`;
   - remover `bun.lock` e `bun.lockb` para não haver detecção ambígua de gerenciador de pacotes, após confirmar que `npm ci` reproduz o build.
5. **Variáveis de ambiente:**
   - `.env` deixa de ser versionado (`git rm --cached .env`) e é criado um `.env.example` sem valores;
   - as variáveis `VITE_*` (URL e publishable key do projeto novo, `pk_live`, price IDs e URLs) ficam na Netlify, escopo Builds, nos contextos Production e Deploy Previews;
   - não marcar como "secret" as variáveis que são públicas por natureza.

**Aceite:**
- `npm ci && npm run build` sem erros;
- `grep -ri lovable dist/` vazio;
- `grep -E "sk_live|whsec_|sb_secret_|service_role" dist/` vazio;
- deep links (`/app`, `/blog/<slug>`, `/admin/finance`) respondendo 200 na Netlify.

### Fase 6 — Stripe (sem alterar o webhook ativo até o corte)

1. **Ensaio no modo de teste do Stripe**, contra o projeto novo:
   - criar o endpoint `https://<novo-ref>.supabase.co/functions/v1/stripe-webhook` com os 5 eventos;
   - executar checkout, portal, cancelamento, reversão e falha de pagamento.
2. **Produção** (manual, na janela de corte e com autorização):
   - criar o **novo** endpoint live com os mesmos eventos e guardar o `whsec_` novo;
   - **não** desativar o antigo antes do momento T do corte.
3. **Reconciliação** (`60_stripe_reconcile.ts`, somente leitura no Stripe):
   - para todos os `stripe_customer_id`/`subscription_id` do banco, comparar status, `current_period_end`, `cancel_at_period_end` e price com `user_plans`/`user_subscriptions`, e relatar divergências;
   - após o corte, `events.list({ created: { gte: T_dump } })` e reenviar ao novo endpoint (deduplicação por `processed_webhooks.event_id`).

**Aceite:**
- divergências zeradas ou justificadas;
- um checkout real de valor baixo (ou cupom 100%) cria o plano no banco novo;
- o portal abre com `return_url` correto.

### Fase 7 — Staging completo e testes (Netlify Deploy Preview + Supabase novo)

Executar toda a bateria do §5 com contas de teste e com 2 ou 3 contas reais da equipe (login com senha antiga e com Google).

### Fase 8 — Corte (janela de manutenção, exige autorização)

1. **Congelamento:** comunicar aos usuários e colocar o app antigo em modo leitura (ou aviso de manutenção).
2. **Delta de dados:**
   - **Opção A:** novo export do Lovable (limite de 1 a cada 24 h) com a Fase 2 completa repetida (recomendada, porque o script é reproduzível).
   - **Opção B:** exportação delta por `created_at`/`updated_at > T_dump`.
   - Repetir a Fase 3 incrementalmente (o script pula objetos com o mesmo hash).
3. **Ativações:** ativar o webhook Stripe novo e desativar o antigo; ativar o cron novo.
4. **DNS:** apontar o domínio para a Netlify (feito pelo usuário; nada é alterado agora). Atualizar `APP_BASE_URL` se necessário.
5. **Pós-corte:**
   - reenviar eventos Stripe desde T;
   - executar `30_rewrite_urls.sql`;
   - executar a reconciliação final.
6. **Comunicação:** todos os usuários precisarão **entrar novamente**, pois as sessões não migram; as senhas continuam válidas.

### Fase 9 — Pós-corte e desativação do Lovable

- Monitorar por 7 a 14 dias os logs das functions, `chat_perf_metrics`, `ai_usage` e o Stripe.
- Manter o projeto Lovable **intacto e sem tráfego** até o aceite final.
- Depois: desconectar o Lovable do GitHub, excluir a função temporária (se ainda existir), invalidar `LOVABLE_API_KEY` e atualizar `README`/`DEPLOY`/`ARCHITECTURE`.

---

## 4. Rollback

| Momento | Procedimento |
|---|---|
| Antes do DNS (Fases 1–7) | Nada a reverter; produção intocada. Descartar o projeto novo, se necessário. |
| Até 24 h após o corte | Reapontar o DNS para o Lovable; reativar o webhook antigo e desativar o novo; desativar o cron novo; aplicar no Lovable o delta gerado no novo (`70_backport_delta.sql`: tabelas transacionais `profiles`, `conversations`, `messages`, `user_plans`, `user_subscriptions`, `payments`, `cancellation_requests`, `ai_usage`, `prescription_*`, filtradas por `> T_corte`). Copiar de volta os arquivos de Storage novos pelo manifest. |
| Após o aceite | Rollback por backup diário/PITR do projeto novo. |

**Gatilhos de rollback:**
- login com falha acima de 2%;
- erro acima de 5% em `chat-ai` ou `generate-prescription`;
- webhook Stripe com falhas;
- divergência de dados na reconciliação.

---

## 5. Critérios de aceitação e testes

**Dados**
- [ ] Contagens e checksums por tabela iguais ao baseline.
- [ ] Mesmos UUIDs.
- [ ] Amostra de 20 usuários com o mesmo `encrypted_password`.
- [ ] FKs válidas.

**Auth**
- [ ] Login com senha antiga.
- [ ] Login Google de usuário existente (mesmo `user_id`).
- [ ] Novo cadastro (`validate-signup` → `complete-profile`).
- [ ] Troca de e-mail e troca de senha.
- [ ] Logout.
- [ ] Rotas admin com `verify-admin`.
- [ ] O reset de senha aparece como **pré-existente quebrado**: documentar e decidir à parte.

**IA**
- [ ] 20 perguntas de `baseline/test-questions.json` com latência até o primeiro token ≤ baseline +20%.
- [ ] Comparação de tamanho e fontes citadas versus as respostas atuais.
- [ ] Streaming com o botão "parar".
- [ ] Mensagem do assistente persistida.
- [ ] `ai_usage` com tokens > 0.
- [ ] Limite diário do plano gratuito (5 mensagens).
- [ ] Anexos imagem, PDF, TXT e DOCX: comparar com a produção atual.
- [ ] Geração de prescrição consumindo e reembolsando a cota (`consume_receituario_quota`/`refund_receituario_quota`).
- [ ] `process-document` e `process-catalog-pdf`.

**Stripe**
- [ ] Checkout para cada plano/ciclo (modo de teste).
- [ ] Webhook com assinatura válida (`constructEventAsync`).
- [ ] Evento duplicado ignorado.
- [ ] Portal.
- [ ] `request-cancellation`, `revert-cancellation` e `finalize-cancellations` via cron (log 200 e e-mail Brevo enviado).
- [ ] `sync-stripe-subscription`.

**Storage**
- [ ] Manifests idênticos.
- [ ] RLS por bucket: um usuário não lê os arquivos de outro.
- [ ] Imagens do blog e anexos antigos abrem após a reescrita de URLs.

**Frontend e Netlify**
- [ ] Todas as rotas de `App.tsx` por deep link.
- [ ] Realtime de `app_settings`/`plan_settings`.
- [ ] Sem erros de CSP no console.
- [ ] Lighthouse/TTFB comparável ao atual.

**Segurança**
- [ ] `dist/` sem secrets.
- [ ] O Git não contém backups, manifests nem `.env.migration`.
- [ ] `supabase secrets list` com os nomes esperados.
- [ ] Nenhum `sb_secret_`/`service_role` em `VITE_*`.
- [ ] Função temporária e seu secret removidos.

---

## 6. Segurança e manuseio de dados

- **Repositório público:** scripts versionados somente sem dados e sem valores. Conexões e chaves vêm de variáveis de ambiente locais e nunca de argumentos de linha de comando (para não ficarem no histórico do shell).
- **Artefatos sensíveis** (backup, manifests, CSVs, logs de reconciliação) ficam em disco criptografado, com retenção definida, e são apagados após o aceite.
- **Logs dos scripts:** apenas contagens, sem PII.
- **Rotação:** novos `INTERNAL_FUNCTIONS_SECRET`, `whsec_` e `GEMINI_API_KEY`. Avaliar rotacionar `STRIPE_SECRET_KEY` e `BREVO_API_KEY` após o corte, porque estavam armazenados no Lovable.

---

## 7. Arquivos que serão criados ou alterados nas fases de execução (não nesta etapa)

| Tipo | Arquivos |
|---|---|
| Novos | `docs/MIGRATION_PLAN.md` (nesta aprovação), `netlify.toml`, `.env.example`, `supabase/functions/_shared/ai.ts`, `supabase/functions/_shared/env.ts`, `scripts/migration/{20_restore_db.sh, 30_rewrite_urls.sql, 40_copy_storage.ts, 41_reconcile_storage_meta.sql, 50_cron.sql, 60_stripe_reconcile.ts, 70_backport_delta.sql, validate_counts.sql}` |
| Alterados | `src/components/auth/GoogleAuthButton.tsx`, `vite.config.ts`, `package.json` e lockfile, `index.html` (somente meta OG e CSP), `supabase/config.toml`, `supabase/functions/chat-ai/index.ts`, `supabase/functions/generate-prescription/index.ts`, leituras de chave nas demais functions, `.gitignore` |
| Removidos | `src/integrations/lovable/index.ts`, `bun.lock`, `bun.lockb`, `.env` (do índice do Git) |

## 8. Verificação desta etapa

Após a aprovação: criar `docs/MIGRATION_PLAN.md` com este conteúdo, fazer o commit no branch `claude/dazzling-hopper-jjq0aq` e o push, e confirmar com `git show --stat` que só esse arquivo mudou. Nenhuma outra ação em produção, Stripe, DNS, Lovable ou banco.
