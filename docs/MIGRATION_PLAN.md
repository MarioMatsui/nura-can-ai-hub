# Plano de migração — nura-can-ai-hub: Lovable Cloud → Netlify + Supabase próprio

## Contexto

A aplicação (React 18 + Vite 5 + 18 Edge Functions + Postgres/Auth/Storage) roda hoje no Lovable Cloud, projeto Supabase gerenciado `dikgmythsvmdbdpjdjmc`. O objetivo é operar 100% fora do Lovable, preservando dados, contas (inclusive hashes de senha), assinaturas Stripe, arquivos, regras de negócio, UX/UI e desempenho.

**Status:**
- **Revisão 1** foi aprovada e publicada em `docs/MIGRATION_PLAN.md` (commit no branch `claude/dazzling-hopper-jjq0aq`).
- **Revisão 2** (este arquivo) incorpora os 6 ajustes pedidos pelo usuário e dois achados novos. O usuário autorizou **somente a Fase 0**. Cada fase posterior exige uma nova autorização explícita.

**Ações desta etapa, após a aprovação:**
1. Atualizar `docs/MIGRATION_PLAN.md` com a Revisão 2 (somente o plano, sem dados) e fazer commit e push.
2. Executar a Fase 0 conforme o runbook do §3 → Fase 0.
3. Parar e reportar.

### Revisão 2 — ajustes incorporados

| # | Pedido do usuário | Onde está no plano |
|---|---|---|
| A1 | Corrigir os 4 problemas pré-existentes antes da produção, preservando regras de negócio e UX/UI | Nova **Fase 4A** |
| A2 | Revisar o Storage seguindo a documentação oficial e priorizando a API | Fases 2 e 3 reescritas (`storage.*` nunca é restaurado nem editado via SQL) |
| A3 | Não presumir as 60 migrations; reconciliar com o backup e o GitHub; garantir schema reproduzível | Fase 0 (passos 7–8) e nova **Fase 2B** |
| A4 | Isolamento total do Stripe entre teste e produção | **Fase 6** reescrita e nova seção §6.1 |
| A5 | Privacidade, retenção e dados sensíveis no Gemini | Nova seção §6.2 e gate **G-IA** antes da Fase 4 |
| A6 | Rollback cobrindo inserções, atualizações e exclusões, sem depender de timestamps | §4 reescrito |

### Achados novos desta revisão (evidência)

**N1 — A deduplicação de webhooks do Stripe não funciona em produção.**
- `stripe-webhook/index.ts:82-104` consulta `.eq('event_id', …)` e insere `{ event_id, event_type, provider, processed_at }`.
- A tabela `processed_webhooks` tem a coluna `webhook_id` (NOT NULL UNIQUE) e não tem `event_id` nem `provider`. Isso consta em `20251015214949_*.sql:38-40` e em `src/integrations/supabase/types.ts` (Row: `created_at`, `event_type`, `id`, `processed_at`, `webhook_id`).
- O código não verifica o `error` nessas chamadas. Logo, a consulta falha em silêncio (nenhum evento é reconhecido como duplicado) e o insert também falha em silêncio (nada é registrado).
- A Fase 0 confirma isso pelo número de linhas de `processed_webhooks` no backup. A correção fica na Fase 4A.

**N2 — Termos da Gemini API restringem o uso médico.**
- Os [termos adicionais da Gemini API](https://ai.google.dev/gemini-api/terms) (vigentes desde 23/03/2026) dizem: *"You may not use the Services in clinical practice, to provide medical advice, or in any manner that is overseen by or requires clearance or approval from a medical device regulatory agency."*
- O NuraCan gera receituários e orientação para médicos e veterinários.
- Isso cria um **gate jurídico (G-IA)** antes da Fase 4: análise jurídica dos termos e, se necessário, adoção do Vertex AI, que tem DPA e zero data retention garantido segundo a [página de ZDR](https://ai.google.dev/gemini-api/docs/zdr). Ver §6.2.
- Não afeta a Fase 0.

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

### 1.3 Outros achados (pré-existentes; os 4 primeiros são corrigidos na Fase 4A, por decisão do usuário)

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

### Fase 0 — Inventário e verificações somente leitura (sem tocar produção) — RUNBOOK DE EXECUÇÃO

**Insumo:** o usuário anexa o `.backup` (≤ 100 MB) nesta conversa.

**Ambiente:** container isolado desta sessão na nuvem (efêmero). A configuração:

| Item | Configuração |
|---|---|
| Workdir | `/root/nura-phase0/`, permissão `chmod 700`, **fora do repositório Git** |
| Subpastas | `input/` (backup), `pg/` (cluster), `out/` (relatório agregado), `private/` (dados sensíveis, nunca exibidos) |
| Ferramentas | PostgreSQL 17 (servidor e cliente) e `postgresql-17-pgvector` do repositório oficial PGDG (`apt.postgresql.org`, acessível neste ambiente). Se o arquivo exigir outra versão, instalar a correspondente |
| Banco | Cluster local com `listen_addresses=''` (somente socket Unix em diretório `700`) e sem porta TCP |

**Garantias:**
- Nenhuma chamada a Lovable, Stripe, Netlify, Gemini ou Supabase remoto.
- Nada desta fase é versionado: o backup, o cluster, `private/` e os relatórios ficam fora do Git.
- No chat, apenas agregados: contagens, nomes de tabelas, objetos de schema e hosts de URL. Sem e-mails, UUIDs de usuários, hashes de senha, conteúdo de mensagens nem valores de headers.

**Passos:**

1. **Integridade e versões**
   - Calcular o `sha256sum` do arquivo (guardado em `out/`).
   - Ler o cabeçalho com `pg_restore -l`: versão do arquivo, versão do `pg_dump`, versão do servidor de origem, compressão e número de entradas do TOC.
   - Confirmar que `pg_restore 17` lê o arquivo.
2. **Inventário do TOC, sem banco:** contagem de objetos por schema e por tipo (TABLE, TABLE DATA, FUNCTION, TRIGGER, POLICY, INDEX, SEQUENCE, EXTENSION, PUBLICATION TABLE, ACL), com a lista de tabelas, funções, triggers e policies de `public` e das policies de `storage.objects`.
3. **Extração dirigida, sem banco** (`pg_restore -a -n <schema> -t <tabela> -f -`, analisada localmente):
   - `cron.job`: nome, agenda, host da URL e **nomes** dos headers, nunca os valores;
   - `supabase_migrations.schema_migrations`: versões e nomes;
   - `storage.buckets`: id, public, limite e mime types;
   - membros da publicação `supabase_realtime`;
   - extensões e versões.
4. **Restauração local completa** num banco descartável:
   - criar antes os papéis do Supabase (`anon`, `authenticated`, `service_role`, `supabase_admin`, `authenticator`, `supabase_auth_admin`, `supabase_storage_admin` e outros que o TOC referenciar, sem LOGIN);
   - restaurar com `--no-owner --no-acl` e uma lista `-L` que exclui apenas objetos de extensões indisponíveis localmente (`pg_cron`, `pg_net`, `pgsodium`, `vault`, `pg_graphql`, `supabase_vault` etc.);
   - registrar cada erro, classificado como esperado ou inesperado.
5. **Baseline:** gravar `private/baseline_counts.csv`; no relatório, apenas contagens.
   - Para cada tabela de `public`, `auth.users`, `auth.identities`, `storage.buckets` e `storage.objects`: `count(*)` e um checksum determinístico `md5(string_agg(md5(t::text), '' ORDER BY <pk>))`.
   - Para `storage.objects`: quantidade e soma de `metadata->>'size'` por bucket.
6. **Verificações dirigidas (somente agregados)**

   | Tema | O que verificar |
   |---|---|
   | Webhooks (N1) | colunas de `processed_webhooks` e número de linhas; colunas de `webhook_events` e de `payments` |
   | Cron (1.2-2) | se o job `finalize-cancellations` envia `x-internal-secret` (nome do header apenas) |
   | URLs antigas (1.2-3) | quantas linhas contêm `dikgmythsvmdbdpjdjmc.supabase.co`, em quais colunas, varrendo todas as colunas `text`/`varchar`/`jsonb` |
   | pgvector | `document_chunks`: total de linhas e quantas têm `embedding IS NOT NULL` |
   | Auth | total de usuários; distribuição de `auth.identities.provider`; usuários sem `encrypted_password` (somente OAuth); usuários sem e-mail confirmado; fatores MFA; algoritmo dos hashes por prefixo (ex.: `$2a$`), em contagem |
   | Storage (A2) | objetos com `owner` não nulo; objetos com `user_metadata` não nulo; dependência de `storage.objects.owner`, `created_at` ou `id` em funções e policies (por busca no DDL restaurado) |
   | Stripe | quantidade de registros com `stripe_customer_id` / `stripe_subscription_id`; distribuição de `status` e `plan_type` em `user_plans` / `user_subscriptions` |
   | Buckets | os 6 buckets existem e têm configuração (public, limite, mime types) |
   | Realtime | se `plan_settings` está na publicação `supabase_realtime` |
   | Banco | tamanho total e por tabela, para dimensionar a Fase 1 |

7. **Reconciliação do histórico de migrations (A3)**
   - Comparar três fontes:
     - as versões em `schema_migrations` do backup;
     - os 60 arquivos de `supabase/migrations/`;
     - a data de entrada de cada arquivo no GitHub (`git log --diff-filter=A --format=%h,%ad`).
   - Classificar cada migration como: aplicada e presente no repositório; presente no repositório mas não aplicada; aplicada mas ausente do repositório; ou com nome divergente.
   - Se a coluna `statements` existir no backup, comparar o hash do SQL aplicado com o hash do arquivo do repositório e listar as divergências.
8. **Teste de reprodutibilidade (A3)**
   - Num segundo banco descartável, criar as dependências de plataforma (schemas `auth` e `storage` restaurados do backup **somente como DDL**, mais os papéis).
   - Aplicar os 60 arquivos em ordem, cada um na própria transação, registrando sucesso ou falha e continuando.
   - Comparar `pg_dump --schema-only -n public` do banco restaurado com o do banco reconstruído pelas migrations, com o diff normalizado e resumido por tipo de objeto.
   - **Resultado esperado:** a lista objetiva de lacunas que a Fase 2B deve fechar.
9. **Itens manuais do usuário** (somente leitura, nos painéis; ver checklist no relatório):
   - **Lovable:** nomes dos secrets; provedores de Auth ativos; confirmação de e-mail; templates; SMTP; Site URL e redirect URLs.
   - **Stripe:** em modo live e em modo de teste, a lista de webhook endpoints e eventos; produtos e preços; configuração do Customer Portal.
   - **Google Cloud:** se o projeto da chave Gemini terá faturamento ativo (pré-requisito do §6.2).
10. **Encerramento**
    - Parar o cluster e apagar o backup, o cluster e `private/` com `rm -rf`, confirmando que o diretório deixou de existir.
    - Manter somente `out/PHASE0_REPORT.md` (agregado, sem PII), fora do Git, para referência nesta sessão.
    - Entregar o resumo no chat.

**Critério de aceite da Fase 0:**
- relatório com versões, contagens, inventário, reconciliação das migrations e diff de reprodutibilidade;
- inconsistências e impedimentos listados;
- requisitos para a Fase 1;
- confirmação de que nada sensível foi versionado (`git status` limpo exceto `docs/MIGRATION_PLAN.md`) e de que os dados locais foram apagados.

**Itens da versão anterior deste passo (mantidos como referência)** — workdir fora do Git; o `.gitignore` recebe `migration-workdir/`, `*.backup`, `*.dump`, `*.sql.gz` e `.env.migration` na fase de código.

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

0. **Dois projetos (§6.1):** o projeto novo já criado pelo usuário será a **produção**. O usuário cria um segundo projeto, de **staging**, para ensaios e para o modo de teste do Stripe. Os passos abaixo valem para os dois, com as chaves de cada ambiente.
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
   - **policies de `storage.objects`** (DDL de policy apenas; ver A2);
   - o trigger `on_auth_user_created` em `auth.users`.
2. **Excluir da lista:**
   - `auth.sessions`, `auth.refresh_tokens`, `auth.flow_state`, `auth.one_time_tokens` (sem efeito após a troca de chave de assinatura) e `auth.schema_migrations`;
   - **todos os dados de `storage.*`** (`buckets`, `objects`, `migrations`, `s3_multipart_uploads*`). A [documentação de schema do Storage](https://supabase.com/docs/guides/storage/schema/design.md) manda tratar esse schema como somente leitura e operar "through the Storage API", e linhas de `storage.objects` sem o arquivo físico correspondente geram objetos inacessíveis. Buckets e objetos são criados exclusivamente pela API na Fase 3;
   - `supabase_migrations.schema_migrations` (o histórico é reconstruído na Fase 2B, não copiado);
   - `cron.*`, `net.*`, `vault.*`, `realtime.*`, `extensions.*`;
   - DDL dos schemas gerenciados (`auth`, `storage`), exceto os itens listados no passo 1.
3. **Ordem de restauração:**
   1. pre-data de `public`;
   2. dados de `auth`, com `PGOPTIONS='-c session_replication_role=replica'` para não disparar `handle_new_user` nem duplicar perfis;
   3. dados de `public`, também em modo replica;
   4. post-data (índices, FKs, triggers);
   5. policies de storage.
   - Usar `--no-owner --single-transaction --exit-on-error` onde possível. Erros esperados de ownership `supabase_admin` são tratados por uma lista de exclusão documentada.
4. **Pós-restauração:**
   - recriar a publicação realtime com as mesmas tabelas da origem, conferidas em `pg_publication_tables` no restore local. A migration `20260503020058_*.sql:25` adiciona apenas `app_settings`, mas o frontend também escuta `plan_settings` (`usePlanSettings.ts:49-55`); verificar se esta tabela está na publicação em produção;
   - executar `ANALYZE`;
   - conferir os grants para `anon`, `authenticated` e `service_role`.
5. **Histórico de migrations:** ver a Fase 2B.
6. **Snapshot T0 para rollback (A6):** imediatamente após a restauração e antes de qualquer tráfego, gerar `pg_dump -Fc` do projeto novo (`public` + `auth.users`/`auth.identities`), guardado fora do Git e criptografado. É a referência das comparações por chave primária do §4.
7. **Reescrita de URLs** (`30_rewrite_urls.sql`, transacional, com relatório antes e depois):
   - substituir `https://dikgmythsvmdbdpjdjmc.supabase.co/storage/v1/` pelo novo ref, apenas nas colunas identificadas na Fase 0;
   - executar **somente após** o Storage estar copiado.

**Aceite:**
- contagens e checksums idênticos ao `baseline_counts.csv`, exceto nas tabelas excluídas intencionalmente;
- `SELECT count(*) FROM auth.users` igual ao da origem;
- `encrypted_password` idêntico em uma amostra por hash md5;
- triggers, policies e funções iguais ao restore local (diff de `pg_dump --schema-only` local × novo sem diferenças em `public`).

### Fase 2B — Histórico de migrations e schema reproduzível (A3)

1. **Insumo:** a reconciliação e o teste de reprodutibilidade da Fase 0 (passos 7–8).
2. **Baseline:** gerar uma migration única `supabase/migrations/<ts>_baseline_production.sql` a partir do schema **efetivo** restaurado. Ela inclui:
   - `public` completo;
   - policies de `storage.objects` e a criação idempotente dos 6 buckets (`insert … on conflict do nothing`, o padrão da documentação de cópia de Storage);
   - o trigger em `auth.users`;
   - extensões;
   - a publicação realtime.
   - Ficam fora: dados de usuários, o cron com segredo (que continua em `50_cron.sql` com Vault) e o DML histórico (por exemplo, os `DELETE` e `UPDATE` por id fixo).
3. **Seeds:** dados de configuração necessários a uma instância nova (`plan_settings` e `app_settings`, conforme a Fase 0) vão para `supabase/seed.sql`, sem PII. O papel admin **não** vai em seed; é atribuído por um procedimento manual documentado.
4. **Arquivamento:** mover as 60 migrations antigas para `supabase/migrations_legacy/`, preservadas como histórico com um README explicando a reconciliação. No projeto novo, registrar somente o baseline como aplicado (`supabase migration repair --status applied <ts>`).
5. **Prova de reprodutibilidade:** em uma instância vazia (Supabase local via CLI ou branch descartável), executar `supabase db reset` com baseline e seed. O `pg_dump --schema-only` dos schemas `public`, `storage` (somente policies) e dos triggers de `auth` deve ser **idêntico**, após normalização, ao do projeto restaurado. A partir daí, toda mudança de schema entra como migration incremental.

**Aceite:** diff vazio entre a instância reconstruída pelo repositório e a produção restaurada; CI ou script `validate_schema.sh` documentado.

### Fase 3 — Transferência do Storage pela API oficial (6 buckets) (A2)

Buckets: `knowledge-documents`, `chat-attachments`, `blog-images` (público), `prescription-files`, `prescription-files-pages` e `document-images`. A configuração de cada bucket vem do inventário da Fase 0.

**Princípio:** nenhuma linha de `storage.buckets` ou `storage.objects` é inserida, atualizada ou removida via SQL no projeto novo. Bucket e objeto são criados pela API do Storage, que grava os metadados de forma consistente com o arquivo físico, conforme [schema/design](https://supabase.com/docs/guides/storage/schema/design.md) e [copy-from-platform-s3](https://supabase.com/docs/guides/self-hosting/copy-from-platform-s3.md).

1. **Buckets:** criar com `storage.createBucket(id, { public, fileSizeLimit, allowedMimeTypes })` com os valores da origem. Se a Fase 2B criar os buckets via baseline, conferir que os valores são iguais.
2. **Origem — função temporária no Lovable** (exige autorização explícita, pois altera o projeto atual): `export-storage-tmp`.
   - Usa `verify_jwt=false`, o header `x-export-secret` validado contra um secret aleatório de uso único e um limite de taxa.
   - É somente leitura e usa apenas a API do Storage: `list()` recursivo por bucket (nome, `metadata.size`, `mimetype`, `cacheControl`, `eTag`) e `createSignedUrls()` de curta duração (≤ 15 min) em lotes.
   - Não grava, não remove e não registra paths nem URLs em log.
3. **Cópia — script local** `40_copy_storage.ts`:
   - baixa pela signed URL e calcula o sha256;
   - envia ao destino pela API com o **mesmo path**, `contentType` e `cacheControl` de origem, e `upsert: false`;
   - arquivos de até 6 MB usam upload padrão; os maiores usam upload resumível (TUS), conforme [standard-uploads](https://supabase.com/docs/guides/storage/uploads/standard-uploads.md), ou o endpoint S3 do projeto novo;
   - preserva `user_metadata`, se a Fase 0 mostrar uso, pela opção `metadata` do upload (suporte a validar no SDK na execução);
   - é retomável, com manifest (path, tamanho, sha256) **fora do Git**.
4. **Verificação pós-cópia** (somente leitura): `list()` no destino e download de amostra e conferência de sha256 de 100% dos objetos. Também uma consulta somente leitura que compara a contagem de `storage.objects` por bucket com o manifest, para provar que não há linhas órfãs nem arquivos sem linha.
5. **Metadados que mudam (desvio aceito e documentado):** o `id` interno, `owner`/`owner_id` (passa a ser nulo porque o upload usa a chave secreta) e `created_at`/`updated_at` (data da cópia).
   - A Fase 0 confirma que nenhuma policy, função ou código depende desses campos. Hoje as policies usam apenas o prefixo de pasta `auth.uid()`, preservado pelo path.
   - Se a Fase 0 encontrar alguma dependência, o tratamento é decidido antes da Fase 3, sem SQL direto em `storage.objects`.
6. **Encerramento:** remover a função temporária e o secret do Lovable e apagar as signed URLs e os manifests locais após o aceite.

**Aceite:**
- 100% dos objetos com o mesmo path, tamanho, sha256, `contentType` e `cacheControl`;
- contagem de objetos por bucket igual ao inventário de origem;
- RLS por bucket testada com usuários distintos;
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

### Fase 4A — Correções pré-existentes obrigatórias antes da produção (A1)

Branch próprio, testes e revisão antes do merge. Ficam preservadas as regras de negócio, os textos e o visual existentes (os componentes, o layout e os estilos das telas de auth atuais são reutilizados).

1. **Recuperação de senha**
   - Criar a rota `/auth/reset-password` em `src/App.tsx` e a página `src/pages/auth/ResetPassword.tsx`, reutilizando o layout, o formulário (`react-hook-form` + `zod`) e os componentes de `ForgotPassword.tsx` e `Login.tsx`.
   - A página aguarda o evento `PASSWORD_RECOVERY` / a sessão via `onAuthStateChange`, chama `supabase.auth.updateUser({ password })` e redireciona para `/auth/login` (ou `/app`).
   - Aplicar a mesma regra de senha usada hoje em `SettingsModal.tsx` e `complete-profile`.
   - Atualizar o template de e-mail de reset (Fase 1).
2. **Segurança do checkout Stripe** (`create-checkout-session`)
   - Exigir JWT (`verify_jwt=true` e `getUser`/`getClaims` no código).
   - Derivar `user_id` e `email` **do token**, ignorando `metadata.user_id` e `customer_email` vindos do cliente.
   - Validar `price_id` contra a allowlist dos 8 preços do ambiente (§6.1).
   - Buscar ou criar o customer pelo `user_id` (metadata) antes do e-mail.
   - `Pricing.tsx` continua enviando o mesmo payload (compatível); a UX não muda.
   - Em `sync-stripe-subscription` e `activate-specialist`, confirmar a mesma regra.
3. **Idempotência dos webhooks** (`stripe-webhook`, achado N1)
   - Migration incremental alinhando `processed_webhooks` ao uso real: a coluna existente `webhook_id` continua sendo a chave única com o `event.id`; adicionar as colunas `status` (`processing` | `processed` | `failed`), `attempts`, `last_error` e `provider` (default `'stripe'`).
   - Fluxo:
     1. `insert … on conflict (webhook_id) do nothing returning`;
     2. se já existe com `processed`, responder 200;
     3. se existe com `processing` recente, responder 409 (o Stripe tenta de novo);
     4. processar;
     5. marcar `processed`;
     6. em caso de erro, marcar `failed` e responder **500**, para o Stripe reenviar.
   - Toda chamada ao Supabase passa a checar `error`.
   - Os handlers de negócio (`upsert_user_plan`, `payments`) ficam inalterados, mas tornam-se idempotentes por chave natural: `payments` único por `stripe_invoice_id`/`payment_intent`, a confirmar na Fase 0.
4. **Dados sensíveis em logs**
   - Nas 18 functions: remover logs de conteúdo de mensagens, prompts, respostas, e-mails, telefones, CPF/CRM, nomes de arquivos e tokens.
   - Manter apenas `requestId`, ids técnicos não pessoais (ou o hash do `user_id`), status e latências.
   - Revisar também os `console.log` do frontend que exponham dados.
   - Aceite por busca automatizada: nenhum `console.*` interpolando `message`, `email`, `phone`, `cpf` ou `content`.

**Aceite:**
- testes manuais e automatizados de cada fluxo;
- regressão visual das telas de auth, com capturas antes e depois;
- `stripe trigger` e reenvio de eventos duplicados no modo de teste, com o mesmo efeito no banco.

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

### Fase 6 — Stripe, com isolamento total entre teste e produção (A4)

Regras detalhadas no §6.1. O webhook ativo não é alterado até o corte.

1. **Staging (somente modo de teste):**
   - projeto Supabase de staging com secrets `sk_test_`, `whsec_` de teste e price IDs de teste;
   - Netlify Deploy Previews com `pk_test_` e price IDs de teste;
   - endpoint de teste `https://<ref-staging>.supabase.co/functions/v1/stripe-webhook` com os 5 eventos;
   - executar checkout, portal, cancelamento, reversão, falha de pagamento e reenvio duplicado.
2. **Produção** (manual, na janela de corte e com autorização):
   - no projeto de produção, somente `sk_live_` / `whsec_` live / price IDs live;
   - criar o **novo** endpoint live com os mesmos eventos;
   - **não** desativar o antigo antes do momento T.
3. **Reconciliação** (`60_stripe_reconcile.ts`)
   - Usa uma chave **restrita somente leitura** (`rk_live_…`, com permissões de leitura em Customers, Subscriptions, Invoices e Events), nunca a `sk_live_`.
   - Para cada `stripe_customer_id`/`subscription_id` do banco, compara status, `current_period_end`, `cancel_at_period_end` e price com `user_plans`/`user_subscriptions` e relata as divergências.
   - Após o corte, reenvia os eventos posteriores a T_dump ao novo endpoint, deduplicados pelo `processed_webhooks.webhook_id` corrigido na Fase 4A.

**Aceite:**
- divergências zeradas ou justificadas;
- teste de fumaça live (valor baixo ou cupom 100%, com aprovação) criando o plano no banco novo;
- portal com `return_url` correto;
- auditoria provando que nenhum ambiente mistura chaves.

### Fase 7 — Staging completo e testes (Netlify Deploy Preview + Supabase novo)

Executar toda a bateria do §5 com contas de teste e com 2 ou 3 contas reais da equipe (login com senha antiga e com Google).

### Fase 8 — Corte (janela de manutenção, exige autorização)

1. **Congelamento:** comunicar aos usuários e colocar o app antigo em modo leitura (ou aviso de manutenção).
2. **Delta de dados:**
   - **Opção A:** novo export do Lovable (limite de 1 a cada 24 h) com a Fase 2 completa repetida (recomendada, porque o script é reproduzível).
   - **Opção B:** descartada por depender de timestamps (ver §4).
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

**Princípio (A6):** capturar **todas** as alterações de dados (INSERT, UPDATE, DELETE) feitas no projeto novo após o corte, sem depender de colunas `created_at`/`updated_at`, que nem todas as tabelas têm e que o código não atualiza de forma garantida. Usar dois mecanismos independentes que se validam entre si.

1. **Captura de mudanças (CDC por trigger)**
   - Antes de abrir o tráfego, criar o schema `migration_audit` com a tabela `change_log`: `id bigserial`, `txid bigint default txid_current()`, `at timestamptz default clock_timestamp()`, `schema`, `table`, `op`, `pk jsonb`, `old_row jsonb`, `new_row jsonb`.
   - Criar o trigger genérico `AFTER INSERT OR UPDATE OR DELETE FOR EACH ROW` em todas as tabelas de `public` e em `auth.users` e `auth.identities`.
   - A ordem é dada por `id`/`txid`, não por relógio da aplicação.
   - O acesso é restrito ao `postgres`, com RLS e revoke para `anon`, `authenticated` e `service_role`.
   - O schema é removido após o aceite final.
2. **Diff por chave primária contra o snapshot T0** (Fase 2 passo 6)
   - O script `71_pk_diff.sql` compara cada tabela atual com T0, restaurado num banco auxiliar, por PK com hash da linha:
     - PK só no atual → INSERT;
     - PK só em T0 → DELETE;
     - hash diferente → UPDATE.
   - Os conjuntos resultantes precisam bater com o `change_log`; divergências bloqueiam o backport.
3. **Backport** (`70_backport_delta.sql`, gerado)
   - Reaplicar no banco de origem, na ordem do `change_log`, respeitando as dependências de FK: upserts para I/U e deletes para D.
   - Detecção de conflito: se a linha da origem mudou desde T_dump (comparada ao hash de T0), registrar para decisão manual em vez de sobrescrever.
   - Depende de acesso de escrita ao banco do Lovable via a mesma estratégia de função temporária: só com autorização específica, executado em transação.
4. **Storage:** diff de listagem por path + tamanho + sha256 (manifest destino × manifest T0), detectando objetos novos, alterados e removidos. A cópia de volta é feita pela API do Storage.
5. **Stripe:** reenviar ao endpoint antigo os eventos posteriores ao corte (deduplicados) e executar a reconciliação do §6.1.

| Momento | Procedimento |
|---|---|
| Antes do DNS (Fases 1–7) | Nada a reverter; produção intocada. Descartar o projeto novo, se necessário. |
| Até 24 h após o corte | Reapontar o DNS para o Lovable; reativar o webhook antigo e desativar o novo; desativar o cron novo; aplicar o backport (itens 1–5) e validar com contagens e checksums. |
| Após o aceite | Rollback por backup diário/PITR do projeto novo. Remover `migration_audit`. |

**Ensaio obrigatório:** o rollback é ensaiado na Fase 7, em staging, com um banco simulando a origem, fazendo inserções, atualizações e exclusões sintéticas.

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
- [ ] Reset de senha de ponta a ponta: e-mail → `/auth/reset-password` → nova senha → login (Fase 4A).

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

### 6.1 Isolamento Stripe teste × produção (A4)

- **Dois projetos Supabase:**
  - **staging:** somente `sk_test_`, `whsec_` de teste e price IDs de teste. Usa dados de teste ou uma cópia **anonimizada**: e-mails, nomes, CPF/CRM e telefones substituídos, e os `stripe_customer_id`/`subscription_id` live removidos ou anulados, para que nenhum id live chegue ao modo de teste.
  - **produção:** somente chaves live.
  - Nunca há troca de chave dentro do mesmo projeto.
- **Netlify:** o contexto Production recebe `pk_live_` e price IDs live; Deploy Previews e Branch deploys recebem `pk_test_` e price IDs de teste. Cada conjunto vem de variáveis com escopo por contexto.
- **Fail-closed no código** (Fase 4A/4): o secret `APP_ENV` (`production` | `staging`) obriga, ao iniciar cada function Stripe, `STRIPE_SECRET_KEY` com prefixo `sk_live_` em produção e `sk_test_` fora dela; caso contrário, responde 500 sem chamar o Stripe. O frontend faz a mesma checagem para `pk_`.
- **Preços:** em produção, a allowlist contém os 8 price IDs live; em staging, os 8 equivalentes criados no modo de teste (produtos e preços espelhados, com os mesmos valores e intervalos). Se ainda não existirem, o usuário cria manualmente.
- **Webhooks:** um endpoint por ambiente, cada um com seu `whsec_`. A assinatura do evento é validada com o secret do próprio ambiente, e o campo `livemode` do evento é conferido contra `APP_ENV`, com rejeição em caso de divergência.
- **Credenciais:** a reconciliação usa uma chave restrita (`rk_`) somente leitura. Nenhuma chave Stripe vai para `VITE_*` além da `pk_`.

### 6.2 Gemini: privacidade, retenção e dados sensíveis (A5)

**Fatos dos [termos](https://ai.google.dev/gemini-api/terms) e da [página de ZDR](https://ai.google.dev/gemini-api/docs/zdr):**
- Nos serviços não pagos, os prompts são usados para melhorar produtos e podem passar por **revisão humana**, e os termos proíbem enviar dados sensíveis. Nos serviços pagos, os dados não são usados para treino e são tratados sob o Data Processing Addendum, mas os prompts e respostas ficam registrados "por período limitado" para detecção de abuso e "podem ser armazenados transitoriamente ou em cache em qualquer país".
- Para retenção zero garantida e DPA corporativo, o Google indica o **Vertex AI**.
- Os termos proíbem o uso "em prática clínica" e "para prestar aconselhamento médico" (achado N2).

**Requisitos antes da Fase 4 (gate G-IA, decisão do usuário e do jurídico):**
1. Análise jurídica (LGPD, art. 11 sobre dados de saúde, e art. 33 sobre transferência internacional) do uso do Gemini API **ou** do Vertex AI para o caso de uso do NuraCan, incluindo a cláusula de uso médico. Se o Gemini API for vetado, trocar para o Vertex AI. A troca impacta apenas `_shared/ai.ts`, com autenticação por service account; os prompts são preservados.
2. Usar **somente o nível pago**: chave de um projeto Google Cloud com faturamento ativo, verificada antes do uso, e proibição de chaves do nível gratuito.
3. **Não usar** recursos que retêm dados: File API (os anexos continuam inline em base64, como hoje), cache explícito, grounding com Google Search/Maps e Interactions API com `store`.
4. **Minimização:**
   - enviar apenas o necessário, como já ocorre;
   - não incluir nome, CPF/CRM ou e-mail nos prompts (verificar os prompts de `generate-prescription` que montam o contexto do usuário);
   - logs sem conteúdo (Fase 4A).
5. **Transparência:** atualizar `Privacidade.tsx` para citar o subprocessador e a transferência internacional (texto jurídico, fora do escopo de UX).
6. **Retenção interna:** documentar o prazo de retenção de `messages`, anexos em `chat-attachments` e `prescription_*` e um job de expurgo, se a política exigir; a decisão é do usuário.

### 6.3 Regras desta Fase 0

- O backup e os derivados ficam somente em `/root/nura-phase0/` (`700`).
- Nada é commitado além de `docs/MIGRATION_PLAN.md`.
- Ao final, `rm -rf` e verificação de remoção.
- O relatório no chat traz apenas agregados.

---

## 7. Arquivos que serão criados ou alterados nas fases de execução (não nesta etapa)

| Tipo | Arquivos |
|---|---|
| Novos | `docs/MIGRATION_PLAN.md` (nesta aprovação), `netlify.toml`, `.env.example`, `supabase/functions/_shared/ai.ts`, `supabase/functions/_shared/env.ts`, `src/pages/auth/ResetPassword.tsx`, `supabase/migrations/<ts>_baseline_production.sql`, `supabase/seed.sql`, `supabase/migrations_legacy/` (60 arquivos movidos), `scripts/migration/{20_restore_db.sh, 30_rewrite_urls.sql, 40_copy_storage.ts, 50_cron.sql, 60_stripe_reconcile.ts, 70_backport_delta.sql, 71_pk_diff.sql, audit_cdc.sql, validate_counts.sql, validate_schema.sh}` (o antigo `41_reconcile_storage_meta.sql` foi eliminado: nada de SQL em `storage.objects`) |
| Alterados | `src/components/auth/GoogleAuthButton.tsx`, `vite.config.ts`, `package.json` e lockfile, `index.html` (somente meta OG e CSP), `supabase/config.toml`, `supabase/functions/chat-ai/index.ts`, `supabase/functions/generate-prescription/index.ts`, leituras de chave nas demais functions, `.gitignore` |
| Removidos | `src/integrations/lovable/index.ts`, `bun.lock`, `bun.lockb`, `.env` (do índice do Git) |

## 8. Verificação desta etapa

Após a aprovação:
1. Atualizar `docs/MIGRATION_PLAN.md` com esta Revisão 2, fazer commit e push e confirmar com `git show --stat` que só esse arquivo mudou.
2. Instalar as ferramentas locais da Fase 0 (Postgres 17 + pgvector, a partir do PGDG) no container.
3. Pedir ao usuário que anexe o `.backup` nesta conversa.
4. Executar o runbook da Fase 0 e entregar o relatório.
5. **Parar**: não avançar para a Fase 1.

Nenhuma ação em Lovable, Stripe, Netlify, Supabase remoto, DNS ou produção.
