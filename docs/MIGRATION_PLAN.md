# Plano de migração — nura-can-ai-hub: Lovable Cloud → Netlify + Supabase próprio (Revisão 3)

## Contexto

A aplicação (React 18 + Vite 5 + 18 Edge Functions + Postgres/Auth/Storage) roda hoje no Lovable Cloud, projeto Supabase gerenciado `dikgmythsvmdbdpjdjmc`. O objetivo é operar 100% fora do Lovable, preservando dados, contas (com hashes de senha), assinaturas Stripe, arquivos, regras de negócio, UX/UI e desempenho.

**Histórico**
- **Revisão 1:** aprovada.
- **Revisão 2:** aprovada, com os ajustes A1–A6. A Fase 0 foi executada e aprovada.
- **Revisão 3 (este documento):** incorpora as decisões do usuário após a Fase 0.
  - Usar **um único projeto Supabase**, o já existente **"NuraCan AI"** (`pbmaoogulctyeclskstq`, sa-east-1, Postgres 17.12, plano Pro, vazio). Ele serve primeiro como **homologação** e depois se torna a **produção definitiva**. Não será criado um segundo projeto.
  - A homologação usa os **dados reais** do backup, com isolamento rígido:
    - contas exclusivas de homologação;
    - e-mails reais bloqueados;
    - operações financeiras live bloqueadas;
    - tarefas agendadas desligadas;
    - acesso restrito.
  - Antes do corte: sincronização e reconciliação com o Lovable e eliminação dos registros de teste.
  - Testes destrutivos rodam em ambientes **locais descartáveis**: Supabase CLI + Docker; se o Docker não funcionar, PostgreSQL 17 local como na Fase 0.
- A produção atual continua no Lovable durante todo o processo.
- **Cada fase exige autorização explícita.** A carga remota do banco (schema e dados) só acontece com autorização específica.

**Restrições permanentes:**
- não alterar a produção atual, o Lovable, o Stripe live, os webhooks ativos, o domínio nem o DNS;
- não tocar nos outros projetos da organização (EduCan App, Gestor de Chat/CRM, Plataforma teste, Canfy);
- nunca versionar backup, PII, hashes, manifests, relatórios sensíveis ou segredos, porque o repositório é **público**;
- sem refatorações desnecessárias e sem mudanças de UX/UI;
- **não fazer merge em `main` antes do corte**, porque o Lovable sincroniza `main` e pode aplicar migrations na produção.

### Decisões do usuário incorporadas nesta revisão

| # | Decisão | Onde |
|---|---|---|
| D1 | Projeto único `pbmaoogulctyeclskstq` (homologação → produção) | Todo o plano; §6.1 reescrito |
| D2 | Dados reais na homologação, com isolamento e acesso restrito | Novo §3.H |
| D3 | Ambientes locais descartáveis para testes destrutivos | Fase 1 (E3) e §3.H |
| D4 | Versionar as 5 migrations recuperadas (somente DDL, verificado) | Fase 1 (E1) |
| D5 | Corrigir as 2 falhas de reprodutibilidade (e neutralizar o cron com URL antiga) | Fase 1 (E2) |
| D6 | Fase 4A inclui: mapeamento de enums em `payments`, dedupe de webhooks, Realtime de `plan_settings` e cron | Fase 4A |
| D7 | Preservar os 2 planos manuais vencidos exatamente como estão | §5 (aceite) |
| D8 | Preservar documentos, chunks e arquivos; **não** alterar o processamento da base de conhecimento | Fases 2, 3 e 4 |
| D9 | **Não** migrar o bucket `database_export_03_12_26` | Fase 3 |
| D10 | Antes do corte: eliminar os dados de teste e fazer a restauração e reconciliação finais com o Lovable | Fase 8 |

---

## 1. Resultados da Fase 0 (agregados, sem PII)

**Backup**

| Item | Valor |
|---|---|
| Tamanho | 8.881.047 bytes |
| sha256 | `d5994a0f…b478d7a` |
| Ferramentas | pg_dump 18.7, origem PG 17.6; lido com pg_restore 17.12 |
| Banco restaurado | 47 MB |

**Contagens em `public`** (as demais tabelas têm 0 linhas)

| Tabela | Linhas | Observação |
|---|---|---|
| profiles | 14 | — |
| user_plans | 8 | — |
| user_roles | 1 | admin |
| conversations | 142 | — |
| messages | 471 | — |
| ai_usage | 210 | — |
| chat_perf_metrics | 50 | — |
| knowledge_documents | 200 | — |
| document_chunks | 10.000 | 200 × 50, todos `queued`, sem embeddings |
| prescription_catalogs | 28 | — |
| prescription_jobs | 17 | — |
| prescription_records | 35 | — |
| prescription_results | 45 | — |
| saved_catalogs | 2 | — |
| financial_transactions | 2 | — |
| admin_notifications | 7 | — |
| plan_settings | 5 | — |
| app_settings | 1 | — |
| webhook_events | 3 | legado "cannapag" |
| payments, processed_webhooks, subscriptions, user_subscriptions, cancellation_requests | 0 | — |

**Auth**
- `auth.users`: 14, todos com hash `$2a$` (bcrypt) e e-mail confirmado.
- Provedores: e-mail 11, Google 3. MFA: 0.

**Storage**

| Bucket | Objetos | Tamanho |
|---|---|---|
| chat-attachments | 77 | 68 MB |
| prescription-files | 63 | 133 MB (8 objetos acima de 6 MB, máximo 10,4 MB) |
| prescription-files-pages | 646 | 74 MB |
| knowledge-documents | 3 | — |
| blog-images (público) | 2 | — |
| document-images | 0 | — |
| `database_export_03_12_26` | 0 | não migrar |

- As 125 referências do banco a arquivos existem.
- Nenhum código ou policy depende de `owner`, `id` ou `created_at` de `storage.objects`.

**Cron:** 1 job (`finalize-cancellations-hourly`), com a URL antiga e **sem** `x-internal-secret`. Hoje ele recebe 401 a cada hora (bug confirmado).

**Migrations**
- 57 dos 60 arquivos do repositório são idênticos aos aplicados.
- 3 nunca foram registradas, mas seus efeitos existem em produção.
- 5 aplicadas estão ausentes do repositório e foram recuperadas.
- Reprodução das 60 + 5: 63 OK e 2 falhas:
  - `20251015003450`: pg_cron em `WITH SCHEMA extensions`;
  - `20251030024109`: `user_roles` com UUID fixo, que viola a FK num banco vazio.
- Fora essas falhas, o schema é idêntico ao de produção.

**Outros achados**
- **N1:** a dedupe de webhooks nunca funcionou (`event_id` × `webhook_id`).
- O insert em `payments` usa os valores `medico`/`mensal`, mas os enums são `medical`/`monthly`.
- Realtime: a publicação contém só `app_settings`, embora o frontend também escute `plan_settings`.
- 62 URLs antigas aparecem só em `messages.attachments`. Elas nunca são lidas e já estão quebradas.
- Papéis `sandbox_exec*` do Lovable devem ser excluídos.

**Projeto remoto (verificado via MCP, somente leitura)**
- Vazio: sem tabelas em `public`, sem migrations e sem functions.
- Extensões instaladas: pgcrypto, supabase_vault, uuid-ossp e pg_stat_statements.
- Disponíveis: vector 0.8.2, pg_cron 1.6.4, pg_net 0.20.4 e pg_trgm 1.6.

**Restrição de rede desta sessão (verificado):** o container na nuvem **não** alcança o Postgres remoto. A porta TCP 5432 do pooler recusa a conexão e o host direto é somente IPv6. Por isso:
- o DDL (sem dados) pode ser aplicado daqui via Supabase MCP;
- a **carga de dados reais** roda **no computador do usuário**, onde o backup já está: por Remote Control, com a aprovação dele, ou por um script que ele executa;
- o Storage é copiado daqui via HTTPS. As credenciais são injetadas pelo proxy (`request_credential`) e nunca passam pelo chat.

### Achados da auditoria que continuam válidos (resumo; evidências na Rev. 2 e no histórico Git deste arquivo)

**Dependências do Lovable:**
- L1/L2: `@lovable.dev/cloud-auth-js` em `src/integrations/lovable/index.ts` e `GoogleAuthButton.tsx:17-19`.
- L3/L4: AI Gateway em `chat-ai/index.ts:301,1007` e `generate-prescription/index.ts:345,1128`.
- L5: `lovable-tagger`.
- L6: `index.html` (OG e CSP).
- L7: `supabase/config.toml` (project_id).
- L8: cron com URL e JWT fixos.
- L9: `.env` versionado.
- L10: arquivos auto-gerados.
- L11: documentação.

**Pré-existentes, corrigidos na Fase 4A:**
- rota `/auth/reset-password` inexistente;
- checkout aceita `user_id`/`email` do cliente;
- webhook grava a dedupe antes de processar;
- logs com dados de saúde.

**Riscos técnicos:**
- PDF e DOCX são enviados como `image_url` no chat; testar no Gemini e usar adaptador nativo se necessário;
- `usage` no stream exige `stream_options.include_usage`;
- as chaves legadas acabam no início de 2027;
- URLs absolutas antigas gravadas em dados.

---

## 2. Arquitetura-alvo e ambientes

| Ambiente | Onde | Dados | Uso |
|---|---|---|---|
| **Local descartável** | Container desta sessão: Supabase CLI + Docker; se falhar, PG 17 local | Backup real em pasta `700` fora do Git, apagado ao final | Replay de migrations, ensaio de carga, wipe e recarga, ensaio de rollback, testes destrutivos, templates de e-mail (Mailpit do CLI) |
| **Homologação** | `pbmaoogulctyeclskstq` + site Netlify em modo homologação | Reais (backup de 03/12) + contas de teste marcadas | Testes funcionais com isolamento (§3.H) |
| **Produção** | O **mesmo** `pbmaoogulctyeclskstq` após o corte | Reais (export novo do Lovable no corte), sem nenhum dado de teste | Operação definitiva |

**Serviços externos**
- Gemini API (gate G-IA).
- Stripe: chaves de teste na homologação, live só após o corte.
- Brevo: bloqueado na homologação, exceto para a allowlist.
- Netlify.

**Secrets das Edge Functions**

| Secret | Homologação | Produção (troca no corte) |
|---|---|---|
| `APP_ENV` | `homolog` | `production` |
| `STRIPE_SECRET_KEY` | `sk_test_…` | `sk_live_…` |
| `STRIPE_WEBHOOK_SECRET` | `whsec_` do endpoint de teste | `whsec_` do endpoint live novo |
| `VITE_PRICE_*` (8) | price IDs de teste | price IDs live |
| `HOMOLOG_EMAIL_ALLOWLIST` | e-mails das contas de teste | removido |
| `BREVO_API_KEY` | opcional (só com a guarda ativa) | real |
| `GEMINI_API_KEY` | igual nos dois ambientes | igual nos dois ambientes |
| `INTERNAL_FUNCTIONS_SECRET` | um valor | **novo** valor |
| `APP_BASE_URL`, `STRIPE_SUCCESS_URL`, `STRIPE_CANCEL_URL` | URL da homologação | domínio de produção |

Os secrets são cadastrados **pelo usuário no dashboard**, nunca pelo chat.

---

## 3. Fases

### Fase 1 — Preparativos (autorizada nesta etapa; sem carga remota de schema ou dados)

**Executado por mim após a aprovação deste plano:**

- **E1. Preservar as 5 migrations recuperadas.**
  - Antes de versionar, reverificar o conteúdo: somente DDL; o único `INSERT` é o do bucket `document-images` (`on conflict do nothing`); nenhum e-mail, UUID de usuário, token ou segredo.
  - Copiar para `supabase/migrations/` com as versões originais: `20251013074456`, `20251013084700`, `20251013085109`, `20251015223329` e `20251016024328`, cada uma como `<versão>_recovered_from_backup.sql`.
  - Cada arquivo recebe um cabeçalho de comentário com a origem ("statements de `supabase_migrations.schema_migrations` do backup de 03/12/2026, sem dados").
- **E2. Corrigir a reprodutibilidade, com alterações mínimas e comentadas.**
  - `20251015003450` e `20251015154104`:
    - `CREATE EXTENSION IF NOT EXISTS pg_cron;` sem `WITH SCHEMA` (o pg_cron exige `pg_catalog`);
    - o `cron.schedule(...)` com a URL do projeto antigo e o JWT anon passa a ser um comentário explicando que o job é criado por `scripts/migration/50_cron.sql` (Vault, `x-internal-secret`, desativado até o corte);
    - sem isso, o projeto novo chamaria a **produção Lovable** a cada hora.
  - `20251030024109`: `INSERT … SELECT … WHERE EXISTS (SELECT 1 FROM auth.users WHERE id = …)`. Num banco vazio é um no-op; o papel admin chega com os dados restaurados.
  - Registrar em `supabase/MIGRATIONS_RECONCILIATION.md` (fora da pasta de migrations, para o CLI não tentar interpretá-lo):
    - que esses 3 arquivos divergem do texto aplicado no Lovable, e por quê;
    - que as 3 migrations nunca registradas (`20260505000001`, `20260510000001`, `20260516000001`) serão registradas normalmente no projeto novo.
- **E3. Validar localmente a cadeia de 65 migrations.**
  - Preferido: `supabase start` + `supabase db reset` (Docker). Tentar iniciar o `dockerd` neste container.
  - Se o Docker ou o espaço em disco não permitirem: PG 17 local como na Fase 0, o que exige o backup reanexado (mesmo sha256) para reaproveitar a DDL de `auth`/`storage`.
  - Aceite: 65/65 sem erro e `pg_dump --schema-only -n public` normalizado igual ao do backup restaurado.
- **E4. Inventário remoto somente leitura (MCP), sem nenhuma alteração.**
  - Existência de `supabase_migrations.schema_migrations`.
  - Colunas de `auth.users`, `auth.identities` e `auth.mfa_factors` (via `information_schema`), para comparar com as listas de colunas do COPY do backup. A versão do GoTrue pode diferir.
  - `get_publishable_keys` e `get_advisors`.
- **E5.** Adicionar `*.backup`, `*.dump`, `*.sql.gz`, `.env.migration` e `migration-workdir/` ao `.gitignore`.
- **E6.** Atualizar `docs/MIGRATION_PLAN.md` com esta Revisão 3; commit e push no branch `claude/dazzling-hopper-jjq0aq`, com `git show --stat` mostrando apenas os arquivos previstos.
- **E7.** Parar e entregar o relatório e a lista de ações manuais.

**Ações manuais do usuário** (instruções sequenciais detalhadas entregues no relatório da Fase 1)

| # | Ação | Detalhes |
|---|---|---|
| M1 | **Supabase → Authentication → Emails/SMTP** | **Não** configurar SMTP próprio. Pela [documentação](https://supabase.com/docs/guides/auth/auth-smtp), sem SMTP próprio o Supabase Auth "will refuse to deliver messages to addresses that are not part of the project's team". É o bloqueio nativo de e-mails reais. |
| M2 | **Caixa de teste** | Criar 1 caixa de e-mail exclusiva para homologação (ex.: um Gmail novo) e convidá-la para o time da organização Supabase com o papel de menor privilégio disponível. É a única que receberá e-mails de Auth (reset, troca de e-mail). |
| M3 | **Auth → URL Configuration** | Site URL `http://localhost:8080` (temporário); redirect `http://localhost:8080/**`. A URL da Netlify entra na Fase 5. |
| M4 | **Auth → Providers** | E-mail ativo; "Confirm email", política de senha e "Allow new users to sign up" iguais aos do Lovable (ver M8). |
| M5 | **Google Cloud** | Criar um OAuth Client (Web) próprio. Redirect URI `https://pbmaoogulctyeclskstq.supabase.co/auth/v1/callback`; origem `http://localhost:8080`. Colar o Client ID e o Secret em Auth → Providers → Google (só no dashboard). |
| M6 | **Senha do banco** | Confirmar que o usuário a tem, ou redefini-la em Settings → Database. Guardar num gerenciador de senhas e **nunca** enviar no chat. Opcional: Network Restrictions permitindo só o IP do usuário durante a homologação. |
| M7 | **Computador do usuário (para a Fase 2)** | Instalar o cliente PostgreSQL ≥ 17 (`pg_restore`/`psql`). Escolher: **(a)** Remote Control no app Claude desktop (Settings → Claude Code → Remote Control) com uma pasta de trabalho que contenha uma cópia do backup (não a pasta home), ou **(b)** executar o script manualmente. Informar o sistema operacional. |
| M8 | **Painel do Lovable (somente leitura, pendente desde a Fase 0)** | Informar apenas **nomes e configurações**: secrets, provedores de Auth, confirmação de e-mail, política de senha, SMTP/templates, Site URL e redirects, Auth Hooks. |
| M9 | **Stripe, modo de teste** | Pode ser adiantado. Criar os 8 preços espelhados (mesmos valores e intervalos) e informar os 8 `price_…` de teste (são IDs públicos). No modo live, apenas listar (leitura) os endpoints, eventos e a configuração do Customer Portal. |
| M10 | **Gemini** | Chave de um projeto Google Cloud **com faturamento** e análise jurídica do gate G-IA (§6.2). Obrigatório antes da Fase 4. |
| M11 | **Congelamento** | Recomenda-se congelar alterações no Lovable (código e schema) até o corte. Toda mudança feita lá precisa ser comunicada. |

**Aceite:**
- migrations preservadas no branch;
- replay local 65/65 com schema idêntico;
- inventário remoto entregue;
- M1–M7 confirmados pelo usuário;
- nada aplicado no banco remoto.

### §3.H — Estratégia de homologação com dados reais no projeto único

**H1. Contas de homologação**
- Contas novas e marcadas, sem colidir com usuários reais: e-mails da caixa M2 com sufixo `+nurahomologNN`, mais contas criadas pelo próprio fluxo `validate-signup` → `complete-profile`.
- Os perfis cobrem: gratuito, médico, veterinário, jurídico, especialista e admin (o papel admin é atribuído manualmente a uma conta de teste).
- Ficam registradas na tabela `homolog_guard.allowed_emails`.
- 2 ou 3 contas reais da equipe podem ser adicionadas temporariamente à allowlist, só para provar o login com senha antiga e o login Google com o mesmo `user_id`, com o consentimento dos titulares.

**H2. Acesso restrito**
- **Custom Access Token Hook** (`scripts/migration/15_homolog_guard.sql`). Disponível no plano Pro e executado "each time a new JWT is created", inclusive em login por senha, OAuth e refresh.
  - A função `homolog_guard.access_token_hook(event)` retorna `{"error":{"http_code":403,"message":"Ambiente de homologação restrito"}}` para qualquer usuário fora da allowlist.
  - Grants conforme a [documentação](https://supabase.com/docs/guides/auth/auth-hooks): execute para `supabase_auth_admin` e revoke de `anon`, `authenticated` e `public`.
  - O usuário ativa o hook no dashboard (Auth → Hooks). Ele é **removido no corte**.
- RLS existente: as 30 tabelas com RLS e policies.
- Site Netlify de homologação sem divulgação, com `X-Robots-Tag: noindex` e proteção por senha se o plano Netlify permitir.
- Network Restrictions opcional no banco (M6).

**H3. E-mails reais bloqueados**
- Auth: sem SMTP próprio, as mensagens chegam só ao time (M1/M2).
- Edge Functions (guarda na Fase 4A, `_shared/env.ts`): com `APP_ENV=homolog`:
  - `send-cancellation-email` envia apenas para `HOMOLOG_EMAIL_ALLOWLIST`; os demais destinatários são suprimidos com log técnico e resposta 200;
  - a sincronização de contatos Brevo (`validate-signup:249`, `complete-profile:254`) é desativada.
- Com `APP_ENV` ausente ou inválido, as functions que enviam e-mail ou chamam o Stripe respondem 500 (**fail-closed**).

**H4. Operações financeiras live bloqueadas**
- Na homologação, somente `sk_test_`, `whsec_` de teste e price IDs de teste.
- Guarda fail-closed: com `APP_ENV=homolog`, a function exige o prefixo `sk_test_`; `stripe-webhook` rejeita eventos com `livemode=true`; o frontend exige `pk_test_` quando `VITE_APP_ENV=homolog`.
- Os `cus_`/`sub_` live presentes nos dados reais não existem no modo de teste: qualquer chamada com eles falha sem efeito no live. O endpoint live do Lovable permanece intocado.

**H5. Tarefas agendadas desligadas**
- As migrations não criam job (E2).
- `50_cron.sql` cria o job com `active := false`.
- Um teste manual do cron só roda depois de uma consulta prévia confirmar que todas as `cancellation_requests` vencidas pertencem a contas de teste.

**H6. Auditoria de isolamento (CDC)**
- Antes da carga de dados, instalar `migration_audit.change_log` (trigger `AFTER INSERT/UPDATE/DELETE` em `public`, `auth.users` e `auth.identities`), acessível só ao `postgres`.
- Antes do corte, um relatório agregado prova que as linhas tocadas pertencem a contas de teste, ou são efeitos documentados (ex.: `last_sign_in_at` das contas reais da equipe).
- O mesmo mecanismo é reaproveitado no rollback (§4).

**H7. Privacidade:** os testes de IA usam apenas contas de teste e conteúdo sintético; nenhuma conversa ou receita real é enviada ao Gemini.

### Fase 2 — Carga do schema e dos dados reais no projeto remoto (exige autorização explícita)

1. **Ensaio local completo**, obrigatório antes do remoto: schema pelas 65 migrations, guard, CDC, wipe, carga de dados, validação, wipe de novo, recarga. Os resultados precisam ser idênticos.
2. **Schema remoto (daqui, via MCP, sem PII)**
   - Aplicar as 65 migrations em ordem, cada uma numa transação com `execute_sql`, e registrar `version`/`name`/`statements` em `supabase_migrations.schema_migrations` com as **versões originais**.
   - Não usar `apply_migration`, que gera uma versão nova.
   - As migrations criam vector/pg_trgm em `public` (como em produção) e pg_cron/pg_net.
3. **Guarda e auditoria:** aplicar `15_homolog_guard.sql` e `audit_cdc.sql`. O usuário ativa o hook (H2); eu testo que um login fora da allowlist recebe 403.
4. **Carga dos dados (computador do usuário)** com `scripts/migration/20_load_data.sh`.
   - Ele lê a conexão de variável de ambiente ou de `~/.pgpass`, nunca de argumentos, e aborta se o host não contiver `pbmaoogulctyeclskstq`.
   - Passos:
     1. gerar uma lista TOC filtrada a partir do export:
        - **dados** de todas as tabelas de `public`, `auth.users`, `auth.identities` e `auth.mfa_factors`;
        - **excluídos:** sessões, refresh tokens, flow_state, one_time_tokens, audit_log, todo o `storage.*`, `cron.*`, `net.*`, `vault.*`, `realtime.*`, `supabase_migrations.*` e os papéis `sandbox_exec*`;
     2. `pg_restore --data-only -L lista -f data.sql`;
     3. numa **única transação** `psql -1 -v ON_ERROR_STOP=1`:
        - desativar os triggers CDC;
        - wipe: `TRUNCATE` das tabelas de `public` e `DELETE FROM auth.users` (cascata para identities e sessões);
        - `SET LOCAL session_replication_role = replica` (não dispara `handle_new_user`);
        - carga;
        - reativar o CDC.
   - O mesmo script serve para a carga inicial e para a final (Fase 8): procedimento único, ensaiado.
5. **Pós-carga:**
   - `ANALYZE`;
   - conferência dos grants;
   - a publicação realtime recebe `app_settings` (paridade) e `plan_settings` (correção D6, via migration da Fase 4A).
6. **Validação (`validate_counts.sql`):**
   - contagem e checksum por tabela calculados **sobre a lista de colunas do export**, imune a colunas novas;
   - a baseline é calculada neste container a partir do mesmo export e comparada aos agregados remotos obtidos via MCP;
   - `encrypted_password` comparado por md5 numa amostra.
7. **Snapshot T0** (`pg_dump -Fc`, no computador do usuário, criptografado e fora do Git).

**Aceite:** contagens e checksums idênticos; `auth.users` = 14; schema remoto = replay local; login fora da allowlist bloqueado.

### Fase 3 — Storage pela API oficial (exige autorização; altera o Lovable temporariamente)

- **Princípio:** nenhuma linha de `storage.*` é criada ou alterada via SQL; tudo passa pela API do Storage.
- **Buckets:** 6, com as mesmas configurações da origem. O bucket `database_export_03_12_26` **não** é criado (D9).
- **Origem:** função temporária `export-storage-tmp` no Lovable.
  - Somente leitura: `list()` recursivo e `createSignedUrls` com validade de até 15 min.
  - Protegida por `x-export-secret` de uso único.
  - Sem logs de paths.
  - A forma de publicá-la no Lovable (prompt no editor do Lovable ou commit mínimo em `main` contendo **apenas** a pasta da função) é decidida com o usuário na autorização.
- **Cópia:** `40_copy_storage.ts`, executado neste container.
  - Credenciais pelo proxy (`request_credential`): `apikey` com a chave secreta do projeto novo e `x-export-secret` para a função.
  - Mesmo path, `contentType` e `cacheControl`; sha256 calculado.
  - Arquivos acima de 6 MB por upload resumível (TUS).
  - Manifest fora do Git.
- **Modo espelho (usado de novo no corte):**
  - envia objetos novos ou alterados;
  - **remove pela API** objetos do destino ausentes na origem, ou seja, uploads de teste e arquivos apagados no Lovable.
- Documentos, chunks e arquivos da base de conhecimento são preservados sem reprocessamento (D8).

**Aceite:** manifests idênticos (path, tamanho, sha256) por bucket; RLS por bucket testada com contas de teste; URL pública de `blog-images` funcionando.

### Fase 4 — Edge Functions (exige o gate G-IA e autorização)

- **`_shared/ai.ts`:** URL do Gemini (compatível com OpenAI) e mapeamento de modelos `google/gemini-2.5-pro` → `gemini-2.5-pro` e `google/gemini-2.5-flash` → `gemini-2.5-flash`.
  - Prompts, RAG (`ILIKE`), `max_tokens`, SSE e persistência não mudam.
  - Adicionar `stream_options.include_usage`.
  - Usar o adaptador nativo `streamGenerateContent` somente se o teste de PDF via `image_url` falhar.
- **`_shared/env.ts`:** secret key nova com fallback para a legada.
- **`config.toml`** com o novo ref; `verify_jwt` validado.
- **`50_cron.sql`:**
  - Vault: `project_url` e `internal_functions_secret`;
  - job com `x-internal-secret`, criado **desativado**.
- **Deploy das 18 functions** (MCP `deploy_edge_function` ou CLI), **somente depois** da Fase 4A, para que as guardas de ambiente já estejam presentes.

### Fase 4A — Correções obrigatórias e guardas de ambiente (A1 + D6 + §3.H)

1. **Reset de senha:** rota `/auth/reset-password` e `src/pages/auth/ResetPassword.tsx`, reutilizando o layout e os componentes de `ForgotPassword.tsx`/`Login.tsx` e `updateUser({ password })`.
2. **Checkout** (`create-checkout-session`):
   - JWT obrigatório;
   - `user_id` e e-mail extraídos do token;
   - allowlist dos 8 price IDs do ambiente;
   - payload de `Pricing.tsx` inalterado.
3. **Webhook** (`stripe-webhook`):
   - migration aditiva em `processed_webhooks`: `status`, `attempts`, `last_error` e `provider` (default `'stripe'`);
   - fluxo `insert … on conflict (webhook_id)` → processar → marcar `processed`; em caso de falha, marcar `failed` e responder 500;
   - verificar `error` em todas as chamadas.
4. **`payments`:** mapear os valores da aplicação para os enums da tabela (`medico`→`medical`, `mensal`→`monthly`, etc., conforme os enums `subscription_plan`/`billing_period` levantados na Fase 0) e garantir idempotência pela chave única existente `payments_charge_id_unique`.
5. **Realtime:** migration aditiva `ALTER PUBLICATION supabase_realtime ADD TABLE public.plan_settings`.
6. **Cron:** coberto pela Fase 4 (`50_cron.sql`); a regra de negócio não muda.
7. **Logs:** remover das 18 functions os logs com conteúdo, e-mails, telefones, CPF/CRM e nomes de arquivos.
8. **Guardas de ambiente (H3/H4):** `APP_ENV` fail-closed, prefixos de chave Stripe, `livemode`, allowlist de e-mail e Brevo desativado em homologação. Em produção (`APP_ENV=production`), o comportamento fica idêntico ao atual.

**Regras:**
- todas as migrations novas são **aditivas**, para que o COPY do export final do Lovable (schema antigo) continue carregando sem erro;
- o processamento da base de conhecimento não é alterado (D8).

### Fase 5 — Frontend e Netlify (homologação)

- `GoogleAuthButton.tsx` usa `supabase.auth.signInWithOAuth`. Remover `src/integrations/lovable/`, `@lovable.dev/cloud-auth-js` e `lovable-tagger`.
- `index.html`: OG e CSP, sem mudança visual.
- `netlify.toml`: `npm ci && npm run build`, `dist`, `NODE_VERSION=20`, rewrite SPA, cache de `/assets/*` e `noindex` enquanto durar a homologação.
- Remover `bun.lock*`; `.env` sai do índice do Git e entra um `.env.example`.
- **Site Netlify único**, criado pelo usuário:
  - durante a homologação, a branch de produção do site é a branch de migração, com variáveis de homologação (URL e publishable key do projeto novo, `pk_test_`, preços de teste, `VITE_APP_ENV=homolog`);
  - no corte, a branch passa a ser `main`, com as variáveis live.
- Adicionar a URL Netlify ao Site URL/redirects do Auth e às origens do OAuth Google.

### Fase 6 — Stripe (modo de teste na homologação; live só no corte)

- Endpoint de **teste** `https://pbmaoogulctyeclskstq.supabase.co/functions/v1/stripe-webhook` com os 5 eventos.
- Testar com contas de teste: checkout de cada plano/ciclo, portal, cancelamento, reversão, falha de pagamento e reenvio duplicado (mesmo efeito no banco).
- Reconciliação (`60_stripe_reconcile.ts`) com chave restrita **somente leitura** `rk_live_` injetada pelo proxy: compara os `cus_`/`sub_` reais do banco com o Stripe live, sem escrita.

### Fase 7 — Bateria completa na homologação

Todos os itens do §5, mais o relatório de isolamento (H6). O rollback (§4) é ensaiado no **ambiente local**.

### Fase 8 — Corte (janela de manutenção; exige autorização)

1. **Antes da janela:**
   - comparar `schema_migrations` e o schema do **export novo** com o repositório. Se o Lovable tiver mudado o schema, recuperar a mudança como migration e aplicá-la antes da carga;
   - integrar `main` ao branch de migração e revisar.
2. **Congelamento** do app antigo (aviso de manutenção) e **export novo** do Lovable, entregue ao container (baseline) e ao computador do usuário (carga).
3. **Eliminação dos dados de teste e sincronização com o Lovable:**
   1. gerar o relatório final de isolamento H6 e depois desativar o CDC de homologação;
   2. executar `20_load_data.sh` no modo final: o wipe remove **todos** os registros de `public` e todos os usuários, inclusive as contas e os dados de teste, e recarrega exatamente o export novo;
   3. limpar `auth.audit_log_entries`, `cron.job_run_details` e `net._http_response` gerados na homologação;
   4. executar o Storage em modo espelho contra o Lovable (remove os uploads de teste e envia o delta);
   5. no dashboard, desativar o hook e depois executar `DROP SCHEMA homolog_guard`;
   6. remover `HOMOLOG_EMAIL_ALLOWLIST`;
   7. os dados no modo de teste do Stripe permanecem isolados no modo de teste da conta; a limpeza é opcional.
4. **Prova de limpeza e reconciliação:**
   - contagens e checksums iguais à baseline do export novo;
   - zero e-mails `+nurahomolog` em `auth.users`/`profiles`;
   - manifest do Storage igual ao da origem;
   - schema `homolog_guard` inexistente;
   - nenhum `cus_`/`sub_` de teste no banco;
   - os 2 planos manuais vencidos com hash idêntico ao do export (D7).
5. **Troca para produção** (checklist assinado):
   - secrets live (`APP_ENV=production`, `sk_live_`, `whsec_` do **novo** endpoint live com os mesmos eventos, preços live, Brevo, novo `INTERNAL_FUNCTIONS_SECRET` no Vault e nas functions);
   - SMTP Brevo no Auth, com templates validados antes no Mailpit local;
   - Site URL e redirects do domínio; consentimento do Google em produção;
   - Netlify com as variáveis live;
   - recriar o CDC de rollback (§4) e o snapshot T0.
6. **Ativações:**
   - desconectar o Lovable do GitHub **antes** do merge em `main` (com autorização);
   - merge;
   - ativar o webhook live novo e desativar o antigo;
   - ativar o cron;
   - o usuário aponta o DNS para a Netlify.
7. **Pós-corte:**
   - reenviar os eventos Stripe desde T (dedupe corrigida);
   - executar `30_rewrite_urls.sql` (`messages.attachments`);
   - reconciliação `rk_live_`;
   - comunicar que é preciso entrar novamente, pois as senhas continuam válidas.

### Fase 9 — Pós-corte

- Monitorar por 7 a 14 dias.
- Manter o Lovable intacto e sem tráfego até o aceite.
- Depois: remover a função temporária, invalidar `LOVABLE_API_KEY`, remover `migration_audit` e atualizar a documentação.
- Rotacionar `STRIPE_SECRET_KEY` e `BREVO_API_KEY`.

---

## 4. Rollback

| Momento | Procedimento |
|---|---|
| Antes do corte (Fases 1–7) | A produção nunca é tocada. O projeto remoto pode ser zerado e recarregado pelo mesmo script. |
| Até 24 h após o corte | Reapontar o DNS para o Lovable; reativar o webhook antigo e desativar o novo; desativar o cron novo. Fazer backport do delta: CDC `migration_audit.change_log` (INSERT/UPDATE/DELETE ordenados por `id`/`txid`, sem depender de timestamps), validado por **diff de PK contra T0** (`71_pk_diff.sql`). Os conflitos vão para decisão manual. Storage: diff de manifest pela API. Stripe: reenviar ao endpoint antigo. A escrita no Lovable só ocorre com autorização específica. |
| Após o aceite | Backup diário/PITR do projeto. |

**Ensaio obrigatório** no ambiente local antes do corte, com inserções, atualizações e exclusões sintéticas.

**Gatilhos:**
- login com falha acima de 2%;
- erro acima de 5% em `chat-ai`/`generate-prescription`;
- falhas de webhook;
- divergência na reconciliação.

---

## 5. Critérios de aceitação

| Área | Critérios |
|---|---|
| Dados | Contagens e checksums iguais ao export; mesmos UUIDs; `encrypted_password` igual na amostra; FKs válidas; **2 planos manuais vencidos inalterados (D7)**; 200 documentos e 10.000 chunks preservados (D8) |
| Auth | Senha antiga; login Google com o mesmo `user_id`; cadastro; troca de e-mail e de senha; logout; admin; reset de senha de ponta a ponta |
| IA | 20 perguntas de `baseline/test-questions.json` (latência ≤ +20%); streaming e botão "parar"; `ai_usage` > 0; limite gratuito; anexos imagem, PDF, TXT e DOCX; cota de prescrição (consumo e reembolso); `process-document` e `process-catalog-pdf` |
| Stripe | Checkout por plano (teste); assinatura do webhook; duplicado ignorado; `payments` gravado com os enums corretos; portal; cancelar, reverter e finalizar; sync |
| Storage | Manifests idênticos; RLS entre usuários; blog e anexos |
| Frontend | Deep links; Realtime de `app_settings` **e** `plan_settings`; CSP sem erros; desempenho comparável |
| Isolamento (homologação) | Zero e-mails a não-membros; zero chamadas live; cron inativo; login fora da allowlist recebe 403; relatório H6 limpo |
| Segurança | `dist/` sem segredos; Git sem backups, manifests ou PII; secrets esperados; função temporária removida; `homolog_guard` removido no corte |

## 6. Segurança

- **Repositório público:**
  - scripts sem dados nem valores;
  - conexões por variável de ambiente ou `.pgpass`;
  - credenciais HTTP somente via `request_credential`, injetadas pelo proxy;
  - **nunca** segredos no chat.
- **Artefatos sensíveis** (exports, manifests, T0) ficam fora do Git, em pastas `700` ou criptografados, e são apagados após o aceite.

### 6.1 Isolamento Stripe com projeto único (substitui o §6.1 da Rev. 2)

- **Homologação:** somente chaves de teste.
- **Produção:** somente live.
- A troca acontece **uma única vez**, no corte, depois da eliminação dos dados de teste.
- Proteções em camadas:
  - fail-closed `APP_ENV` × prefixo da chave;
  - `livemode` do evento × `APP_ENV`;
  - `pk_` × `VITE_APP_ENV` no frontend;
  - allowlist de preços por ambiente;
  - um endpoint de webhook por modo, cada um com seu `whsec_`;
  - reconciliação com `rk_` somente leitura;
  - verificação pós-troca de que nenhum ID de teste restou no banco.

### 6.2 Gemini (inalterado da Rev. 2)

- Somente o nível pago, sem File API, cache, grounding ou `store`.
- Minimização: prompts sem nome, CPF/CRM ou e-mail; logs sem conteúdo.
- Atualizar a página de Privacidade.
- **Gate G-IA:** os termos da Gemini API proíbem "clinical practice / medical advice". É necessária análise jurídica (LGPD, art. 11 e art. 33) e, se o uso for vetado, adotar o Vertex AI (DPA e ZDR), com impacto restrito a `_shared/ai.ts`.

## 7. Arquivos

| Tipo | Arquivos |
|---|---|
| **Fase 1** | `supabase/migrations/2025101307445…_recovered_from_backup.sql` (×5), edição de `20251015003450_*`, `20251015154104_*` e `20251030024109_*`, `supabase/MIGRATIONS_RECONCILIATION.md`, `.gitignore`, `docs/MIGRATION_PLAN.md` |
| **Fases seguintes** | `scripts/migration/{15_homolog_guard.sql, audit_cdc.sql, 20_load_data.sh, validate_counts.sql, 30_rewrite_urls.sql, 40_copy_storage.ts, 50_cron.sql, 60_stripe_reconcile.ts, 70_backport_delta.sql, 71_pk_diff.sql}`, `supabase/functions/_shared/{ai.ts, env.ts}`, `src/pages/auth/ResetPassword.tsx`, `netlify.toml`, `.env.example`, migrations aditivas da Fase 4A; alterações pontuais em `GoogleAuthButton.tsx`, `App.tsx` (rota), `vite.config.ts`, `package.json`, `index.html`, `config.toml` e nas functions citadas |
| **Removidos** | `src/integrations/lovable/`, `bun.lock*`, `.env` do índice |

A abordagem de baseline/`migrations_legacy` da Rev. 2 foi **descartada**: com as 5 migrations recuperadas e as 2 correções, a cadeia original é reproduzível, o que evita refatoração.

## 8. Verificação desta etapa (Fase 1)

1. Os 5 arquivos recuperados batem com o sha256 da cópia em `/root/nura-phase0/out` (exceto o cabeçalho); `grep` sem `@`, sem `eyJ` e sem UUIDs de usuário.
2. Replay local 65/65 e diff de schema vazio.
3. Inventário remoto obtido só com chamadas MCP de leitura (`list_*`, `get_*` e `execute_sql` com `SELECT` em `information_schema`); nenhuma escrita remota.
4. `git show --stat` contém apenas os arquivos da linha "Fase 1" do §7; `git status` limpo; push no branch `claude/dazzling-hopper-jjq0aq`.
5. Relatório final com as instruções M1–M11, passo a passo. **Parar**: a Fase 2 depende de autorização explícita.
