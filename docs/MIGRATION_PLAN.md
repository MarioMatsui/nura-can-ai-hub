# Plano de migração — nura-can-ai-hub: Lovable Cloud → Netlify + Supabase próprio (Revisão 3.1)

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
- **Revisão 3.1:** a Fase 1 foi aprovada (commit `6e73e60`). Esta revisão simplifica os procedimentos e prepara a Fase 2. Os detalhes estão no novo **§0**, que prevalece sobre os trechos anteriores em caso de conflito.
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

## 0. Revisão 3.1 — simplificação e preparação da Fase 2

### 0.1 Pedidos do usuário

| Pedido | Como fica |
|---|---|
| Sem Gmail novo e sem membros novos na organização | Contas de teste em `nura-homolog-NN@example.com`. O domínio é reservado (RFC 2606) e nunca entrega e-mail. Os fluxos de e-mail (reset e troca de e-mail) são testados no **Mailpit da stack local**. Uma conta de teste já existente da equipe só entra se o usuário quiser. |
| Testar o Session Pooler antes de exigir o Windows | **Testado; bloqueado por este ambiente** (§0.2). A carga dos dados vai para o computador Windows, como o usuário decidiu. |
| Adiar Stripe (preços de teste), Google OAuth e provedor de IA | Adiados para as Fases 6, 5 e 4. Nenhum deles é dependência da restauração (§0.3). |
| Isolamento efetivo **antes** da carga dos dados reais | Checklist I1–I8 executado e comprovado antes de pedir a autorização da carga (§0.5). |
| `rls_auto_enable` | Revogar `EXECUTE` de `PUBLIC`, `anon`, `authenticated` e `service_role`, mantendo o dono `postgres` e o gatilho `ensure_rls` funcionando. O efeito é testado antes localmente e depois no remoto (§0.4, S2). |
| Gemini × Vertex | Esclarecido em §0.6. O gate G-IA deixa de bloquear a Fase 4. |
| Projeto único `pbmaoogulctyeclskstq`; Lovable intacto | Mantidos. |

### 0.2 Teste do Session Pooler (executado, somente leitura, sem senha)

- O DNS de `aws-0-` e `aws-1-sa-east-1.pooler.supabase.com` resolve para IPv4, mas o TCP direto na porta 5432 ou 6543 é recusado. Este container só sai pela internet via proxy HTTPS (até `github.com:22` falha).
- O proxy aceita `CONNECT …pooler.supabase.com:5432` (HTTP 200). Porém, ele **re-termina TLS**:
  - com o protocolo Postgres normal (`SSLRequest`), a conexão expira;
  - com `sslnegotiation=direct` (TLS direto, PG 17), o TLS é encerrado com EOF.
- **Conclusão:** o protocolo Postgres não atravessa o proxy desta sessão. O host não está bloqueado; o protocolo não é suportado. Por isso:
  - **schema** (só código do repositório, sem dados): aplicado daqui via Supabase MCP;
  - **dados reais**: carregados no Windows do usuário pelo Session Pooler (IPv4, porta 5432), a rota oficial do Supabase para restauração.

### 0.3 Configurações indispensáveis para a Fase 2 × adiáveis

**Indispensáveis (o mínimo possível):**

| # | Quem | Ação | Por quê |
|---|---|---|---|
| U1 | Usuário | Reanexar o mesmo `.backup` nesta conversa (o sha256 é conferido) | O backup foi apagado ao fim da Fase 0. É necessário para o ensaio local completo, a lista TOC filtrada e a baseline de contagens e checksums. |
| U2 | Usuário, no dashboard, ~2 min, depois que eu criar a função | Authentication → Auth Hooks → **Customize Access Token**: tipo Postgres, schema `homolog_guard`, função `access_token_hook`, ativar. Authentication → Sign In / Providers: **desligar "Allow new users to sign up"**. Na mesma visita, só conferir que Emails → SMTP Settings continua **desativado** (padrão). | Restrição de autenticação. Nenhuma API pública permite que eu faça isso (exigiria um token pessoal de escopo amplo). Eu verifico o resultado sozinho. |
| U3 | Usuário, só após autorizar a carga | No Windows: baixar os binários do PostgreSQL 17 (zip da EDB, sem instalação), extrair o kit que vou enviar e executar **um** comando do PowerShell, digitando a senha do banco quando pedida | Carga dos dados reais pelo Session Pooler |

A senha do banco é necessária apenas em U3. É digitada localmente e nunca vai para o chat. Se o usuário não a tiver, basta redefini-la em Settings → Database.

**Adiáveis (não são dependência técnica da restauração):**

| Item | Fase |
|---|---|
| Site URL e redirects | 5 |
| Google OAuth | 5 |
| Netlify | 5 |
| Preços de teste e webhook do Stripe | 6 |
| Chave Gemini | 4 |
| Leitura do painel Lovable (paridade de Auth) | Antes da Fase 5 |
| SMTP Brevo | 8 (corte) |
| Network Restrictions | Opcional |

### 0.4 Execução autônoma após a aprovação deste plano

A aprovação deste plano autoriza **somente** os passos S1–S8:
- todos os passos sem dados reais no remoto;
- o ensaio local com o backup.

A carga remota dos dados reais (S9) exige uma **nova autorização explícita**.

- **S1. Stack local de referência** (Supabase CLI 3.5.0 + Docker, já validada).
  - Reproduzir no banco local a função `public.rls_auto_enable` e o gatilho `ensure_rls` com a definição exata lida no remoto, para que o local espelhe a plataforma.
- **S2. Restrição de `rls_auto_enable`.**
  - Primeiro no local: `REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated, service_role;`.
  - Provar que o gatilho continua ligando o RLS tanto ao criar tabela como `postgres` quanto como um papel **sem** `EXECUTE`. O Postgres não checa `EXECUTE` de função de gatilho no disparo; isso é demonstrado no teste, não presumido.
  - Depois no remoto, com a mesma revogação.
  - Verificação no remoto dentro de uma transação revertida: `BEGIN; CREATE TABLE public._rls_probe(id int); SELECT relrowsecurity …; ROLLBACK;`, sem deixar resíduo.
  - Rodar `get_advisors` de novo: os 2 avisos devem sumir.
- **S3. Schema remoto pelas 65 migrations (sem dados).**
  - Criar `supabase_migrations.schema_migrations` com a mesma estrutura que o CLI 3.5.0 criou no local (lida do banco local).
  - Aplicar cada arquivo em ordem via MCP `execute_sql`, em `BEGIN … COMMIT` junto com o registro da versão original. O CLI também aplica cada arquivo numa transação, e as 65 funcionaram assim no local.
  - Integridade da transcrição: uma **impressão digital do schema** (md5 por classe de objeto: tabelas e colunas, constraints, índices, funções, triggers, policies, RLS, enums, grants, buckets, publicação, extensões) calculada pela mesma consulta no local e no remoto deve ser **idêntica**, excluindo apenas objetos de plataforma conhecidos.
  - Total: 105 KB de SQL do repositório, sem PII.
- **S4. Guarda de homologação** (`scripts/migration/15_homolog_guard.sql`, aplicado no local e no remoto).
  - Schema `homolog_guard`, fora da Data API, com `USAGE` revogado de `anon` e `authenticated`.
  - Tabela `allowed_emails`.
  - Função `access_token_hook(event jsonb)`: devolve o evento inalterado se o e-mail do usuário casar com `nura-homolog-%@example.com` ou estiver na allowlist; caso contrário, devolve `{"error":{"http_code":403,"message":"Ambiente de homologação restrito"}}`.
  - Grants conforme a documentação: `EXECUTE` e `USAGE` para `supabase_auth_admin`; revoke de `PUBLIC`, `anon` e `authenticated`.
  - Em seguida, o usuário faz U2.
- **S5. Prova de isolamento antes da carga** (checklist I1–I8, §0.5).
  - Cria 2 usuários-sonda no remoto via SQL: `nura-homolog-01@example.com`, permitido, e `nura-probe-blocked@example.com`, bloqueado. Ambos com senha aleatória gerada no container.
  - Testa o login real via `POST /auth/v1/token?grant_type=password`, com a chave publishable (pública): esperado 200 para o permitido e 403 para o bloqueado.
  - Em seguida remove a sonda bloqueada. A conta permitida fica como conta de teste e é eliminada no corte.
- **S6. Ensaio local completo com dados reais** (depende de U1).
  1. Conferir o sha256 do backup.
  2. Comparar as colunas de `auth.users`, `auth.identities` e `auth.mfa_factors` do COPY do backup com as do **remoto** (já lidas: 35, 9 e 13 colunas) e com as do local. Qualquer coluna do backup ausente no destino bloqueia o processo e é tratada antes.
  3. Gerar `restore.list` (TOC filtrado):
     - **entram:** `TABLE DATA` de `public.*`, `auth.users`, `auth.identities` e `auth.mfa_factors`, e `SEQUENCE SET` de `public`;
     - **ficam fora:** todo o `storage.*`, `cron.*`, `vault.*`, `net.*`, `realtime.*`, `supabase_migrations.*`, as demais tabelas de `auth` e os papéis `sandbox_exec*`.
  4. Executar a carga no local com **os mesmos arquivos SQL** do kit Windows:
     - `21_wipe.sql`: confere a impressão digital do schema e as 65 versões, aborta se divergir, executa `TRUNCATE` das 30 tabelas de `public` e `DELETE FROM auth.users` (cascata);
     - `SET LOCAL session_replication_role = replica`;
     - dados;
     - `22_post_load.sql`: `ANALYZE`;
     - tudo em `psql --single-transaction -v ON_ERROR_STOP=1`.
  5. Validar com `validate_counts.sql`:
     - contagem e checksum por tabela sobre a lista de colunas do COPY, iguais às da baseline extraída do próprio arquivo;
     - nenhum órfão em nenhuma FK (consulta genérica por constraint, necessária porque o modo replica não checa FK);
     - `encrypted_password` igual na amostra.
  6. Recarregar uma segunda vez (wipe + carga): resultado idêntico, o que prova a idempotência usada no corte.
  7. **Prova de RLS com dados reais:**
     - requisições REST locais com a chave publishable em todas as 30 tabelas: só as tabelas públicas por design (paridade com produção) retornam linhas;
     - listagem dos buckets privados retorna vazio.
     - O resultado é registrado só em contagens.
  8. Testar o script PowerShell no container com PowerShell 7 contra a stack local, se a instalação do `pwsh` for possível. A sintaxe fica compatível com o Windows PowerShell 5.1.
- **S7. Kit Windows** (enviado como arquivo, sem PII):
  - `20_load_data.ps1`, `21_wipe.sql`, `22_post_load.sql`, `restore.list` e `SHA256SUMS`.
  - O script:
    - confere o sha256 do backup;
    - confere `pg_restore`/`psql` ≥ 17.6, necessário para os comandos `\restrict` que o pg_dump 18 gera;
    - faz uma pré-checagem de suporte a **zstd**. Se não houver suporte, para sem tocar no banco; o fallback é combinado com o usuário;
    - lê a senha com `Read-Host -AsSecureString`, só no processo;
    - exige o usuário `postgres.pbmaoogulctyeclskstq`, `sslmode=require` e o host do Session Pooler copiado do botão "Connect" do dashboard;
    - grava `data.sql` numa pasta temporária com ACL restrita ao usuário (`icacls`);
    - executa a mesma transação única do ensaio;
    - apaga `data.sql` e a variável da senha ao final;
    - imprime só contagens.
  - Os scripts SQL e o `.ps1` também são versionados em `scripts/migration/`; o `restore.list` não é versionado, porque é específico deste backup.
- **S8. Documentação e commit:** `docs/MIGRATION_PLAN.md` (Rev. 3.1) e os scripts no branch. Depois, relatório e **parada**.
- **S9 (somente com autorização explícita):**
  - o usuário executa o kit;
  - eu valido no remoto, via MCP e REST: contagens e checksums iguais aos do ensaio, FKs, prova de RLS anônima e login de usuário real bloqueado com 403;
  - registro de tudo apenas em agregados.

### 0.4.1 Estado da execução no momento da interrupção (o worker reiniciou e o modo de planejamento voltou)

**Concluído:**
- **S1:** stack local ativa com as 65 migrations. A cópia exata de `rls_auto_enable` e `ensure_rls` foi criada no banco local. A impressão digital local foi gerada com `scripts/migration/schema_fingerprint.sql` (ainda não commitado).
- **S2:** concluído no local e no remoto.
  - No local, provado que o gatilho continua ligando o RLS mesmo para um papel **sem** `EXECUTE`.
  - No remoto: ACL = `{postgres=X/postgres}`; sonda em transação revertida com `relrowsecurity = true`; zero resíduo; `get_advisors` (security) **sem nenhum aviso**.

**S3 em andamento:**
- Criada `supabase_migrations.schema_migrations` (mesma estrutura do CLI 3.5.0).
- As migrations `20251010223212` e `20251010224124` foram aplicadas e registradas, cada uma em `BEGIN … COMMIT`.

**Ajuste de método do S3 (para aprovação):** transcrever manualmente os 100 KB restantes em chamadas MCP seria fonte de erro. Adotei uma rota exata:
1. `pg_net` foi criado já agora, em `extensions`, que é o estado final que a migration `20251015003450` produz.
2. O próprio banco remoto baixou os 63 arquivos restantes de `raw.githubusercontent.com` no **commit fixado `6e73e60`** (repositório público). Eles ficam na tabela temporária `migration_tmp.fetch`, num schema sem acesso para `anon`, `authenticated` e `service_role`.
3. **Resultado verificado:** 63/63 com HTTP 200 e **md5 idêntico** ao dos arquivos locais.

**Próximos passos ao retomar:**
1. Copiar o conteúdo baixado para `migration_tmp.fetch`. As respostas do `pg_net` expiram em cerca de 6 h; se tiverem expirado, refazer o download e conferir o md5 de novo.
2. Para cada arquivo, em ordem, numa transação própria: `EXECUTE` do conteúdo e `INSERT` da versão. Foi testado localmente que `EXECUTE` aceita arquivos com várias instruções e funções `$$`; nenhum arquivo contém `CONCURRENTLY`, `VACUUM` ou `COMMIT`.
3. Comparar a impressão digital remota com a local (excluindo apenas o schema temporário).
4. Executar `DROP SCHEMA migration_tmp CASCADE`.
5. Seguir com S4–S8 como planejado.

**Nada de dados reais foi enviado ao remoto. O Lovable não foi tocado.**

### 0.4.2 Estado da execução após o segundo reinício do worker (2026-12-04)

**Concluído desde o §0.4.1**
- **S3 concluído.**
  - 65 versões registradas.
  - `migration_tmp` removido.
  - Impressão digital remota **idêntica** à local nas 14 classes. Exemplos: columns 304, constraints 72, indexes 102, policies 116, rls 30, table_grants 630, triggers 14, functions 17, buckets 6.
- **S4 concluído no local e no remoto.**
  - `15_homolog_guard.sql` aplicado no remoto.
  - md5 da função (`5faaf3df…`) e ACLs da função, do schema e da tabela **idênticos** aos do local.
  - Teste de ponta a ponta no GoTrue local: `nura-homolog-01@example.com` recebe 200 com token; `nura-probe-blocked@example.com` recebe 403 "Ambiente de homologação restrito".
- **S5, parte que não depende de U2.** Verificado no remoto, somente leitura:

| Item | Resultado |
|---|---|
| Tabelas em `public` | 30, nenhuma sem RLS |
| `cron.job` | 0 |
| `vault.secrets` | 0 |
| `net.http_request_queue` | 0 |
| Funções com `net.http_*` | 0 |
| `storage.objects` | 0 |
| `auth.users` | 0 |
| Buckets | `blog-images` público; os outros 5 privados |
| `pg_graphql` | ausente |
| Referências a `dikgmythsvmdbdpjdjmc` (funções e cron) | 0 |
| `homolog_guard` sem `USAGE` para `anon`, `authenticated` e `service_role` | sim |
| `list_edge_functions` | vazio |

**Achado do `get_advisors` (security).** São avisos WARN, **todos herdados das migrations**, com paridade com a produção Lovable:
- `search_similar_chunks` com `search_path` mutável;
- `vector` e `pg_trgm` no schema `public`;
- funções `SECURITY DEFINER` executáveis por `anon`/`authenticated`.

Análise das funções `SECURITY DEFINER`:
- **Funções de trigger** (`audit_profile_access`, `block_saved_catalog_for_free`, `handle_new_user`, `update_updated_at_column`): o Postgres recusa chamá-las fora de um trigger ("trigger functions can only be called as triggers"). Não há risco real.
- **`has_role`**: as policies a usam e são avaliadas no papel de quem chama. Revogá-la de `anon` ou `authenticated` quebraria as policies. Mantida.
- **`get_receituario_quota`**: tem guarda `auth.uid() <> _user_id`. Mantida.
- **`cleanup_old_webhooks()`**: **vulnerabilidade pré-existente na produção**. Qualquer anônimo pode chamar `/rest/v1/rpc/cleanup_old_webhooks` e apagar registros de dedupe com mais de 30 dias.
  - Impacto na homologação: nulo, porque `processed_webhooks` tem 0 linhas no backup e nenhuma function está implantada.
  - Nenhum código chama essa função via RPC: o grep encontrou só `consume/get/refund_receituario_quota` e `upsert_user_plan`.
  - **Proposta:** incluir na migration aditiva da Fase 4A `REVOKE EXECUTE ON FUNCTION public.cleanup_old_webhooks() FROM PUBLIC, anon, authenticated;`. Não altero agora, para manter a paridade de schema com o export usado na carga.

**Próximos passos ao retomar (sem novas autorizações)**
1. **U2 (usuário, dashboard, cerca de 2 min):**
   - Authentication → Auth Hooks → Customize Access Token → Postgres → `homolog_guard.access_token_hook` → ativar;
   - Sign In / Providers → desligar "Allow new users to sign up";
   - conferir que SMTP Settings continua desativado.
2. **S5, restante (após U2):**
   - criar as 2 sondas via SQL;
   - `POST /auth/v1/token`: esperado 200 e 403;
   - remover a sonda bloqueada e trocar a senha da conta permitida por um valor aleatório descartado;
   - `GET /auth/v1/settings` deve mostrar `disable_signup=true`;
   - `GET /storage/v1/object/list/<bucket privado>` anônimo deve voltar vazio.
3. **S6 (após U1, o backup reanexado):** ensaio local completo.
4. **S7:** kit Windows (exige o backup para gerar o `restore.list`).
5. **S8:** documentação, commit e relatório.

**Procedimento de carga pronto e testado** (S6/S7, parte que não depende do backup):
- **Permissão:** o papel `postgres` não é superusuário, mas o Supabase o autoriza a usar `session_replication_role` (`supautils.privileged_role_allowed_configs`). Confirmado no remoto com `SET LOCAL` numa transação, sem efeito persistente. É a mesma técnica do guia oficial de restauração do Supabase.
- **`21_wipe.sql`:**
  - exige transação explícita;
  - aborta antes de alterar qualquer coisa se: o schema `homolog_guard` estiver ausente, houver ≠ 65 migrations ou a última ≠ `20260516000001`, ou a impressão digital agregada do schema ≠ `743c2c56…`. O bloco da impressão digital é cópia literal, verificada por `diff`, de `schema_fingerprint.sql`;
  - `TRUNCATE` das 30 tabelas de `public`;
  - `DELETE FROM auth.users`, ainda com as cascatas de FK ativas;
  - `SET LOCAL session_replication_role = replica`.
- **`22_post_load.sql`:**
  - volta para `origin`;
  - verifica as **47** FKs de `public` e `auth`, com semântica MATCH SIMPLE. Um único órfão aborta a transação inteira;
  - `ANALYZE` de `public`;
  - imprime só contagens.
- **`20_load_data.ps1`** (ASCII puro, compatível com Windows PowerShell 5.1 e PowerShell 7):
  - confere `SHA256SUMS` e o sha256 do backup;
  - exige `pg_restore`/`psql` ≥ 17.6, da mesma versão principal;
  - valida o host do pooler;
  - gera `data.sql` numa pasta temporária com `icacls` e verifica que, fora dos blocos COPY, só há `SET`, `set_config`, `setval` ou `\restrict`, e que o número de COPY é igual ao do `restore.list`;
  - faz uma leitura prévia do destino;
  - pede confirmação digitando o ref do projeto;
  - executa em transação única (`-1`, `-P pager=off`);
  - limpa a senha, as variáveis `PG*` e a pasta temporária.
- **Testes locais**, com um dump sintético zstd da stack local contendo só um usuário fictício `@example.com`, e uma cópia do script em que somente 5 constantes de destino mudam (verificado por `diff`):

| Caso | Resultado |
|---|---|
| Sem `-1` | Aborta sem alterar nada |
| Carga positiva | `handle_new_user` não dispara; `updated_at` original preservado |
| Órfão de FK | Aborta e o estado fica inalterado |
| Recarga | Resultado idêntico |
| PowerShell: stdin redirecionado | Erro explícito (sem a verificação, o `Read-Host -AsSecureString` encerrava o script em silêncio, com código 0) |
| PowerShell: confirmação errada | Nada é alterado |
| PowerShell: processo morto no meio da carga | Rollback |
| PowerShell: execução completa | Exit 0, contagens impressas, pasta temporária removida |

  Correção encontrada no teste: o pager do `psql` travava a saída; resolvido com `-P pager=off`.
- **Binários Windows:** a página oficial da EDB (https://www.enterprisedb.com/download-postgresql-binaries) oferece o zip "Windows x86-64" do PostgreSQL **17.12**, sem instalador. O postgresql.org remete a ela ("Advanced users can also download a zip archive of the binaries, without the installer"). O suporte a zstd desses binários **não** está documentado ali. Por isso o script gera o `data.sql` antes de conectar: se a compressão não for suportada, ele para sem tocar no banco.

Ainda dependem do backup (U1): o `restore.list` real, a comparação das colunas de `auth` do COPY com o remoto, a baseline de contagens e checksums (`validate_counts.sql`) e o ensaio local com os dados reais.

**Nenhum dado real foi enviado ao remoto. O Lovable não foi tocado.**

### 0.7 Fase 2: validação, ensaio com o backup real e kit definitivo (após U1 e U2)

**Situação (verificada somente com leitura, 2026-12-04 04:41 UTC)**
- **U1:** o backup foi reanexado. sha256 `d5994a0f…478d7a` confere.
  - Formato custom, **compressão zstd**, gerado pelo pg_dump 18.7, TOC com 1.257 entradas.
  - `TABLE DATA`: 30 tabelas em `public`, 27 em `auth`, 10 em `storage`, 9 em `realtime`, 2 em `cron`, 1 em `vault`, 1 em `supabase_migrations`.
  - Nenhum `SEQUENCE SET` em `public` (os 4 existentes são de auth, cron e realtime e ficam fora).
  - **Colunas de `auth` compatíveis com o remoto:**
    - `users`: 34 de 35; falta `confirmed_at`, que no destino é coluna **gerada** (`LEAST(email_confirmed_at, phone_confirmed_at)`);
    - `identities`: 8 de 9; falta `email`, também **gerada** (`lower(identity_data->>'email')`);
    - `mfa_factors`: 13 de 13, idênticas;
    - nenhuma coluna do backup falta no destino.
- **U2:** a tela enviada mostra o hook configurado com Postgres, `homolog_guard` e `access_token_hook`.
  - `GET /auth/v1/settings` ainda mostra **`disable_signup=false`**. O cadastro público continua aberto: ou "Allow new users to sign up" não foi desligado, ou a alteração não foi salva.
  - **Bloqueia a carga.** Se continuar `false` ao retomar, peço ao usuário só esse ajuste, em Authentication → Sign In / Providers → User Signups → "Allow new users to sign up" desligado → Save.
  - A ativação do hook só pode ser comprovada pelo teste de login (V1).
- **Autorizações novas do usuário:**
  - corrigir `cleanup_old_webhooks()` na Fase 4A, preservando o uso legítimo;
  - manter o Gemini API pago, verificando se as funcionalidades efetivas são compatíveis com a finalidade científica e com os requisitos de privacidade.

**V. Validação integral da proteção da homologação**

Escopo de escrita no remoto: somente as contas-sonda `@example.com`.

- **V1. Autenticação.**
  1. Criar as sondas via SQL, no mesmo padrão de `16_homolog_probe_user.sql`, com senha aleatória gerada no container: `nura-homolog-01@example.com`, permitida, e `nura-probe-blocked@example.com`, bloqueada.
  2. `POST /auth/v1/token?grant_type=password` com a chave publishable: esperado 200 com token para a permitida e 403 "Ambiente de homologação restrito" para a bloqueada. Isso prova que o hook está ativo.
  3. Testar o refresh token da conta permitida (200) e o `GET /auth/v1/user` com o token.
  4. Somente depois de `disable_signup=true`: `POST /auth/v1/signup` com `nura-probe-signup@example.com`, esperado 422 (cadastro desativado). O teste não roda enquanto o cadastro estiver aberto, para não criar um usuário.
- **V2. Acesso anônimo às APIs.**
  - `GET /rest/v1/<tabela>?select=*&limit=1` nas 30 tabelas, com a chave publishable;
  - `POST` anônimo em cada tabela que tenha policy de INSERT para `anon`/`public`, listada antes por consulta a `pg_policies`;
  - `/graphql/v1` (esperado indisponível, porque `pg_graphql` não está instalado);
  - `rpc` anônimo em `get_receituario_quota` e `consume_receituario_quota` (esperado: negado).
  - `cleanup_old_webhooks` **não** é chamado no remoto, por ser escrita. A evidência é a ACL.
- **V3. RLS.**
  - Consulta: 30/30 tabelas com RLS e as policies de `anon`, `authenticated` e `public`, com o comando e a expressão;
  - as mesmas requisições REST da V2 feitas com o token da conta permitida.
- **V4. Permissões de funções.** Tabela com todas as funções de `public` e `homolog_guard`: `SECURITY DEFINER`, ACL e chamadores no código (grep em `src/` e `supabase/functions/`). As funções de trigger com `EXECUTE` para `anon` não podem ser chamadas fora de trigger; isso é demonstrado com uma chamada REST anônima, que deve dar erro.
- **V5. Storage.**
  - listagem anônima dos 6 buckets e lista de buckets (já vazias);
  - upload anônimo para um bucket privado e para `blog-images`: esperado negado. Se algum for aceito, o objeto é removido na hora e isso é relatado como falha;
  - as policies de `storage.objects` são listadas.
- **V6. Outros.** `list_edge_functions` vazio; `cron.job`, `vault.secrets` e `net.http_request_queue` = 0; `get_advisors` (security), com os avisos herdados explicados.
- **V7. Limpeza.**
  - remover a sonda bloqueada;
  - trocar a senha da permitida por um hash aleatório descartado;
  - observação: o wipe da carga apaga todos os usuários. As contas de teste são recriadas após a S9.

**E. Ensaio local completo com o backup real**

Pasta de trabalho `/tmp/claude-0/s6r` com permissão `700`, fora do Git. Nada com dados pessoais sai do container.

1. **`restore.list`:** `pg_restore -l` filtrado para as 33 entradas (30 `TABLE DATA public` + `auth users/identities/mfa_factors`). Conferir que são exatamente 33 linhas.
2. **Baseline independente, no cliente:**
   - `pg_restore -L restore.list -f data.sql`;
   - um script Python calcula, por tabela, a contagem e o md5 das linhas COPY ordenadas.
3. **Carga local com o kit real.** Cópia do `20_load_data.ps1` com só as 5 constantes de destino trocadas (verificado por `diff`), executada no `pwsh` dentro de um pty contra a stack local. Isso testa o `data.sql` real do pg_dump 18, inclusive as linhas `\restrict`.
4. **Igualdade byte a byte.** Para cada tabela, `COPY (SELECT <colunas do backup> FROM t) TO STDOUT` no banco local, passado pelo mesmo cálculo Python, deve ser **idêntico** à baseline do passo 2.
5. **`scripts/migration/validate_counts.sql` (novo, versionado):**
   - por tabela: contagem e `md5(string_agg(md5(ROW(<colunas do backup>)::text), '' ORDER BY 1))`;
   - fixa `TimeZone=UTC`, `DateStyle=ISO`, `extra_float_digits=1` e `bytea_output=hex`;
   - mais: usuários com hash `$2a$` (esperado 14) e `homolog_guard.access_token_hook` aplicado a cada usuário real (esperado 403 para **todos**).
   - O resultado local é o **valor esperado para o remoto na S9** (mesmo PG 17 e mesmo schema). Só agregados são guardados.
6. **Segunda carga** (wipe + carga) com checksums idênticos.
7. **Prova REST com dados reais na stack local:**
   - anônimo nas 30 tabelas: só as tabelas públicas por design (policy `SELECT` para `anon`/`public` com `true`) retornam linhas;
   - conta de teste local autenticada: zero linhas de outros usuários;
   - Storage local: listagens vazias.
8. **Encerramento:**
   - wipe local dos dados reais (`TRUNCATE` + `DELETE` via `21_wipe.sql`, com commit);
   - remover `data.sql` e a pasta de trabalho;
   - manter só os agregados (contagens e md5) em scratch;
   - o upload do backup é mantido até a S9 e apagado ao fim da Fase 2.

**K. Kit definitivo para Windows**

1. **Binários.** Baixar no container o zip "Windows x86-64" do PostgreSQL **17.12** da página oficial da EDB e conferir com o `.sha256` publicado (`postgresql-17.12-2-windows-x64-binaries.zip`). Depois inspecionar, sem executar:
   - presença de `pgsql\bin\pg_restore.exe` e `psql.exe`;
   - **suporte a zstd**: DLL `zstd`/`libzstd` presente e importada pelo `pg_restore.exe` (tabela de imports do PE);
   - dependências de runtime (VC++), se o zip não as incluir.

   Se o 17.12 não tiver zstd, verificar o zip 18.x da mesma página. Se nenhum tiver, **parar e relatar alternativas** antes de enviar o kit.
2. **Pacote `nura-kit-fase2.zip`**, enviado via SendUserFile, **sem dados pessoais**:
   - `20_load_data.ps1`, `21_wipe.sql`, `22_post_load.sql`, `restore.list` (só IDs e nomes de tabelas), `validate_counts.sql`, `SHA256SUMS` e `LEIA-ME.txt` (ASCII).
   - O `restore.list` não é versionado.
   - Os demais arquivos vão para `scripts/migration/`: commit e push no branch.
3. **Instruções detalhadas ao usuário:**
   - baixar e conferir o zip EDB (`Get-FileHash` contra o `.sha256` publicado);
   - extrair em `C:\pgsql`;
   - testar `C:\pgsql\bin\pg_restore.exe --version`;
   - pasta `C:\nura-migracao` com o backup e o kit extraído;
   - copiar o host do Session Pooler (dashboard → Connect → Session pooler);
   - obter ou redefinir a senha do banco (Settings → Database);
   - comando `powershell -ExecutionPolicy Bypass -File .\20_load_data.ps1 …`;
   - o que esperar em cada uma das 8 etapas e o que fazer em cada mensagem de erro.
   - Executar **somente após a autorização explícita da carga**.

**G. Gemini: verificação de compatibilidade** (somente leitura, sem alterar código)
- Relatório com evidências (arquivo:linha) das funcionalidades de IA efetivas: `chat-ai`, `generate-prescription`, `process-document`, `process-catalog-pdf` e outras que chamem o gateway. Elas são comparadas com:
  - a finalidade declarada pelo titular (pesquisa, literatura e evidências; sem diagnóstico, aconselhamento ou decisão clínica);
  - os termos do Gemini API pago;
  - os requisitos de privacidade (nível pago; sem File API, cache, grounding ou `store`; prompts sem identificadores; logs sem conteúdo).
- Pontos que pareçam divergir da finalidade (ex.: geração de "sugestão de receituário" com `patient_name`) são **relatados de forma factual**. A decisão é do titular. Nenhuma mudança de comportamento ou UX sem autorização.

**Fase 4A (registro da autorização):** a migration aditiva inclui `REVOKE EXECUTE ON FUNCTION public.cleanup_old_webhooks() FROM PUBLIC, anon, authenticated;`.
- Mantém `postgres` e `service_role`, os únicos contextos legítimos: nenhum código chama a função via RPC, só `types.ts` a declara.
- Ao aplicar a Fase 4A, o valor esperado da impressão digital em `21_wipe.sql` é recalculado.

**Estado da execução no momento em que o worker reiniciou de novo (2026-12-04, ~04:55 UTC)**
- A stack local está de pé, depois de reiniciar o `dockerd` e o `supabase start`.
- **V1 em andamento:** as 2 sondas já foram criadas no remoto: `nura-homolog-01@example.com` e `nura-probe-blocked@example.com`, com 2 users e 2 identities.
  - Senhas aleatórias em `/tmp/claude-0/s5`, com pasta `700`.
  - Só o hash bcrypt, calculado localmente, foi enviado ao remoto.
  - Próximo passo: os testes de login 200/403 e o restante de V1–V7.
- `disable_signup` continua `false` às 04:50 UTC. O ajuste será pedido ao usuário no relatório e o V1.4 só roda depois dele.

**Resultados de V1–V5 (remoto, 2026-12-04 ~05:00 UTC)**

*V1 Auth*
- **Hook ATIVO:**
  - conta permitida: 200 com token, refresh 200 e `/user` 200;
  - bloqueada: **403** "Ambiente de homologação restrito";
  - senha errada: 400.
- `disable_signup` ainda está `false`, o que fica pendente com o usuário.

*V2/V3 REST*
- Anônimo e autenticado nas tabelas: só `app_settings` e `plan_settings` (1 linha cada, semeadas pelas migrations, `SELECT true` por design) retornam linhas.
- O usuário de teste vê apenas o próprio `profile`.
- `audit_logs` vazio para anônimo.

*Achado novo, herdado da produção*
- `public.webhook_events` tem as policies "Service can insert/update/delete webhook events" com `TO public` e expressão `true`. Somadas aos grants padrão (anon com INSERT/UPDATE/DELETE), permitem **escrita anônima** pela API.
- A leitura é só de admin. A tabela é legado ("cannapag"), **não é usada por nenhum código** (só migrations) e tem 3 linhas no backup, com coluna `payer_email`.
- O impacto real com dados será provado no ensaio local (E7), em transação revertida com `SET ROLE anon`.
- **Correção proposta:** remover essas 3 policies, porque o `service_role` ignora o RLS. **Requer autorização** e muda a impressão digital do schema.

*V4 Funções*
- `get`/`consume`/`refund_receituario_quota` e `rls_auto_enable` para anônimo: 401 (permission denied).
- `get_receituario_quota` de outro usuário, autenticado: 403 `access_denied`.
- Funções de trigger e `upsert_user_plan` sem parâmetros: 404 (não expostas).
- `has_role`: 200 com `false` (necessária às policies).
- Hook em `homolog_guard`: 406 (schema não exposto).
- GraphQL: "pg_graphql extension is not enabled".
- `cleanup_old_webhooks`: só pela ACL (não chamado, porque é escrita).

*V5 Storage*
- Upload anônimo nos 6 buckets: negado por RLS.
- Autenticado na pasta de outro usuário em `chat-attachments`, em `blog-images` e em `knowledge-documents`: negado.
- Criação de bucket anônima: negada.
- Upload autenticado na **própria** pasta de `prescription-files`: 200, como previsto pelas policies.
- **Pendente de limpeza:** objeto `prescription-files/1369d827-39f2-402f-9f15-560faf20c7ec/homolog-probe.txt`. Removê-lo pela API (DELETE com o token do próprio usuário, permitido pela policy) e confirmar `storage.objects` = 0.

**Atualização (~05:10 UTC)**
- Objeto de teste do Storage **removido** pela API, pelo próprio dono (resposta 200 com o objeto apagado).
- A chamada de limpeza V7 via MCP **expirou**: o servidor Supabase pediu confirmação ao usuário para o comando destrutivo e não houve resposta.
  - A chamada continha: `DELETE` da sonda bloqueada, troca da senha da sonda permitida por um hash aleatório e `DELETE` das sessões dela.
  - O estado é desconhecido; o mais provável é que não tenha sido executada.
  - Ao retomar: **primeiro** uma consulta só de leitura (usuários, sessões, `storage.objects`); só depois reenviar a limpeza, e somente com o usuário presente para confirmar o pedido do conector.

**Correção de achado (verificado no ensaio E7):** as 4 policies de `webhook_events` são **RESTRICTIVE** (migration `20260116034828`). Sem nenhuma policy PERMISSIVE, o RLS nega tudo a `anon` e `authenticated`.
- Na API local com dados reais:
  - INSERT anônimo → 401 por RLS;
  - UPDATE/DELETE sem filtro → 400, "requires a WHERE clause" (`safeupdate`);
  - com filtro → 204 sem afetar linhas;
  - checksum inalterado.
- **Não há vulnerabilidade em `webhook_events`.** O achado anterior estava errado: a consulta não olhou a coluna `permissive`.
- Verificação geral: as únicas policies PERMISSIVE de escrita com expressão `true` são de `service_role`.

**Resultados finais (2026-12-04 ~06:00 UTC)**
- **V6:** `list_edge_functions` vazio. `cron.job`, `vault.secrets` e `net.http_request_queue` = 0 (verificado antes nesta fase).
- **E, ensaio com o backup real, todos os critérios atendidos:**
  - `restore.list` com 33 entradas.
  - `data.sql` (28 MB) com só COPY, SET, `set_config` e `\restrict`.
  - Carga pelo `20_load_data.ps1` real no `pwsh` (cópia com 4 constantes de destino trocadas) em **52 s**.
  - Contagens iguais às da Fase 0.
  - **47 FKs, zero órfãos.**
  - **33/33 tabelas idênticas byte a byte** ao backup (`COPY TO` × arquivo).
  - Colunas = COPY do backup em 33/33.
  - `validate_counts.sql`: os 14 usuários têm hash `$2a$` e os **14 usuários reais seriam barrados pelo hook (403)**.
  - 2ª, 3ª e 4ª cargas com **checksums idênticos**, inclusive em sessão com outro TimeZone/DateStyle.
  - REST anônimo com dados reais: só `app_settings` (1) e `plan_settings` (5) visíveis. A conta de teste vê só o próprio perfil.
  - Dados reais apagados da stack local; arquivos com dados pessoais removidos.
- **Correções vindas do ensaio:**
  1. O `data.sql` do `pg_restore` faz `SET client_min_messages = warning`, o que escondia o aviso das FKs. Agora `22_post_load.sql` restaura `notice`.
  2. Avisos ivfflat do `TRUNCATE` foram silenciados.
  3. **Falha real no Windows:** com `client_encoding` WIN1252 (padrão de consoles pt-BR), o UTF-8 dos arquivos SQL causava erro 0x8d **antes de qualquer alteração**. Correção: `PGCLIENTENCODING=UTF8` no script, e `21_wipe.sql`, `22_post_load.sql` e `schema_fingerprint.sql` em ASCII puro (impressão digital inalterada). Retestado com WIN1252, WIN866, SQL_ASCII e UTF8.
  4. Dica de VC++ runtime no erro de versão.
- **K, kit:**
  - Zip EDB 17.12 conferido pelo `.sha256` oficial (`520c8c6f…df91`).
  - O `pg_restore.exe` **importa `libzstd.dll`** (presente no `bin`), portanto lê o backup zstd.
  - Também depende de `VCRUNTIME140.dll`, **que não vem no `bin`**. Caso falte: instalador oficial `https://aka.ms/vs/17/release/vc_redist.x64.exe`, que redireciona para `download.visualstudio.microsoft.com`.
  - Kit `nura-kit-fase2.zip` (sha256 `753f3a37…5543`) **testado ponta a ponta** com os arquivos finais.
- **G, Gemini:** os termos atuais (aistudio.google.com/docs/terms, vigentes desde 23/03/2026, seção "Use Restrictions") dizem: *"You may not use the Services in clinical practice, to provide medical advice, or in any manner that is overseen by or requires clearance or approval from a medical device regulatory agency."*
  - **`chat-ai`:** informação científica e educacional; "Nunca ofereça aconselhamento direto a pacientes" (`:386`, `:421`). Compatível com a finalidade declarada.
  - **`generate-prescription`:**
    - extrai de **prontuários** nome do paciente, idade, diagnósticos, medicações e alergias (`:405-423`);
    - gera uma "SUGESTÃO DE RECEITUÁRIO" como "apoio à decisão clínica" (`:694`), com "Análise clínica completa do prontuário" (`:698`) e produtos com posologia (`:717`).
    - É a funcionalidade com **maior risco de enquadramento como "clinical practice"**. A decisão é do titular; não altero o código.
  - **Privacidade:** não usa File API, cache, grounding, `store` nem tools. Envia arquivos inline (base64/URL assinada) e PDFs inline. `chat-ai:791` registra no log os primeiros 100 caracteres da mensagem do usuário (a corrigir na Fase 4A, item "logs").
  - Termos pagos: sem uso para melhorar produtos, mas com logging "for a limited period of time" para abuso. Termos não pagos: revisão humana, e "Do not submit sensitive, confidential, or personal information". Idade mínima de 18 anos.
- **Pendente com o usuário:**
  1. Desligar "Allow new users to sign up" (`disable_signup` ainda `false`).
  2. Confirmar no conector a limpeza V7 (sonda bloqueada e senha da sonda permitida). Se a carga ocorrer antes, o wipe já remove todas as contas.

### 0.8 Verificação final antes da carga (pedido do usuário, 2026-12-04 ~06:00 UTC)

**Autorizações:** remoção **exclusivamente** das contas temporárias de teste. Nada no Lovable nem em outros projetos.

**Estado lido (somente leitura, 05:56 UTC)**
- `disable_signup=true`; só o provedor e-mail está habilitado.
- Remoto:
  - users: as 2 sondas (`nura-homolog-01`, `nura-probe-blocked`, ambas `@example.com`); 2 identities; 2 sessions; 2 refresh tokens ativos; 2 profiles;
  - `storage.objects`, `cron.job`, `vault.secrets` e `net` = 0;
  - RLS desligado em 0 tabelas; 65 migrations;
  - hook: md5 `5faaf3df…` e ACL `{postgres, supabase_auth_admin}`;
  - `rls_auto_enable`: ACL `{postgres}`; `ensure_rls` ativo.
- A limpeza V7 **não** havia sido executada (o pedido de confirmação do conector expirou).
- Os arquivos do kit são iguais ao commit `45d7390`.

**Passos (a conta permitida é usada nos testes antes de ser removida)**
1. **Cadastro público:** `POST /auth/v1/signup` com `nura-probe-signup@example.com` → esperado 422 (signups desativados). Se, contra o esperado, criar conta, ela entra na remoção do passo 5.
2. **Auth Hook:** repetir o login → permitida 200 e bloqueada 403.
3. **SMTP:** o SMTP não pode ser lido por API pública (a configuração do Auth exige token de gestão). Prova pelo comportamento:
   - `POST /auth/v1/recover` para `nura-homolog-01@example.com`. Domínio reservado: nunca entrega e-mail;
   - com o SMTP padrão do Supabase, a documentação diz que o envio a quem não é da equipe é recusado;
   - registrar a resposta **literal**, sem presumir o formato;
   - se for 200 (o que indicaria SMTP próprio, ou uma resposta que não revela), declarar o resultado como **inconclusivo** e pedir ao usuário que confira Authentication → Emails → SMTP Settings;
   - complementar com os logs do Auth via MCP `get_logs` (serviço auth), procurando o motivo do envio ou da recusa.
4. **Isolamento, releitura geral:**
   - `list_edge_functions` vazio;
   - `cron`, `vault` e `net` = 0;
   - REST anônimo: só `app_settings` e `plan_settings` com linhas;
   - Storage anônimo vazio;
   - `get_advisors` (security) com os mesmos avisos herdados;
   - nenhuma referência a `dikgmythsvmdbdpjdjmc`.
5. **Remoção das contas temporárias (autorizada):**
   - `DELETE FROM auth.users WHERE email IN ('nura-homolog-01@example.com','nura-probe-blocked@example.com','nura-probe-signup@example.com')`. A cascata apaga identities, sessions, refresh tokens (via sessions) e profiles;
   - conferir que tudo ficou em 0, inclusive `public.profiles`;
   - o conector pode pedir confirmação: o usuário aprova na tela;
   - apagar localmente `/tmp/claude-0/s5` (senhas e tokens das sondas).
6. **Relatório:** tudo pronto para a execução do kit no Windows. Após a carga, o usuário me avisa e eu faço a S9:
   - `validate_counts.sql` no remoto comparado com `vc_local1.txt`;
   - FKs;
   - 403 dos usuários reais pelo hook;
   - REST anônimo.

   Recriar contas de teste depois da carga só com nova autorização.

**Resultados do §0.8 (06:00–06:15 UTC; somente leitura, exceto os logins e as tentativas de teste)**
1. **Cadastro público.** `/auth/v1/settings` retorna `disable_signup=true` e `mailer_autoconfirm=false`; o único provedor ativo é e-mail. `POST /signup` retorna **422 `signup_disabled`**, e nenhuma conta foi criada.
2. **Auth Hook.** A conta permitida obteve **200** com token; a bloqueada recebeu **403** "Ambiente de homologação restrito". Os logs do Auth mostram `run_hook` nas duas tentativas. md5 e ACL da função continuam iguais, e a allowlist está com 0 linhas.
3. **SMTP.** `POST /recover` para `@example.com` retorna 400 `email_address_invalid`: o endereço é rejeitado na validação, antes do envio, por isso o teste **não diz nada sobre o SMTP**. Nos logs do Auth não há nenhum envio de e-mail. A configuração do SMTP não pode ser lida por API pública, e testar com um endereço real enviaria um e-mail de verdade. **O usuário precisa conferir no painel** (Authentication → Emails → SMTP Settings desativado).
4. **Isolamento.**
   - Edge functions: nenhuma.
   - `cron`, `vault`, `net`, `storage.objects`: tudo 0.
   - RLS ligado nas 30 tabelas; 65 migrations; `pg_graphql` ausente; nenhuma referência ao projeto antigo.
   - REST anônimo nas 30 tabelas: só `app_settings` (1 linha) e `plan_settings` (5 linhas) retornam algo.
   - Storage anônimo: os 6 buckets aparecem vazios.
   - Advisors: os mesmos avisos herdados, mais "Leaked password protection disabled", uma configuração opcional do Auth que não afeta o isolamento.
5. **Contas temporárias.** Ainda existem 2 users, 2 identities, **3** sessions e 3 refresh tokens (o login acima gerou mais uma sessão) e 2 profiles. **Próximo passo:** o DELETE autorizado, conferir que tudo voltou a 0 e apagar `/tmp/claude-0/s5`.

**Remoção concluída (~06:20 UTC):**
- `DELETE` retornou exatamente as 2 sondas.
- `users`, `identities`, `sessions`, `refresh_tokens`, `mfa`, `one_time_tokens`, `profiles`, `user_plans`, `user_roles`, `audit_logs` e `storage.objects` estão todos em 0.
- Seguem 65 migrations e o md5 do hook não mudou.
- O login da conta apagada agora dá 400 `invalid_credentials`.
- `/tmp/claude-0/s5` foi apagado.

**Próximos passos ao retomar:** aguardar o usuário rodar o kit no Windows e então fazer a S9 (validação).

**Dúvida do usuário: "quais binários baixar; é o .backup?"** Respondida só com orientação, sem nenhuma ação no sistema.
- O `.backup` **não** é o binário. É o arquivo de dados que o usuário já tem.
- Os binários são as ferramentas `pg_restore.exe` e `psql.exe`, que vêm no zip da EDB (PostgreSQL 17.12, Windows x86-64).
- **A EDB republicou o pacote como build -3**: `postgresql-17.12-3-windows-x64-binaries.zip`, sha256 oficial `6ae24657…c7b04ef4`.
  - O hash calculado pelo usuário é igual ao oficial.
  - Reverificado aqui: `pg_restore.exe` importa `libzstd.dll` (presente no zip) e `libintl-9.dll` (presente); `VCRUNTIME140.dll` continua não incluso.
  - A pasta de topo do zip continua sendo `pgsql`.
  - O hash da build -2 informado antes está obsoleto.

### 0.9 S9: carga remota executada pelo usuário e validada (2026-12-04 ~20:00 UTC)

**Carga:** o usuário executou o kit no Windows (EDB 17.12-3, Session Pooler `aws-0-sa-east-1`).
- O destino antes da carga tinha 0 usuários, 65 migrations e `homolog_guard` presente.
- O guard do `21_wipe.sql` passou: impressão digital `743c2c56`.
- `22_post_load.sql` verificou **47 FKs, zero órfãos**.

**Validação feita por mim (MCP e REST)**
- **`validate_counts.sql` no remoto é idêntico, nas 35 linhas, ao ensaio local** (`vc_local1.txt`): as 33 tabelas, com contagem e checksum de todas as colunas não geradas.
  - Como o ensaio local já havia sido comparado byte a byte com o arquivo do backup, o remoto é igual ao backup.
  - Os 14 usuários têm hash `$2a$` (senhas preservadas), e **os 14 são barrados (403) pelo hook**.
- **Schema:** impressão digital ainda `743c2c56` (a carga não alterou o schema); 65 migrations; md5 do hook inalterado; allowlist vazia; nenhuma conta de teste.
- **Auth:** `auth.sessions`, `refresh_tokens` e `one_time_tokens` = 0 (não migrados; todos precisarão entrar de novo). `disable_signup=true`; só o provedor e-mail está ativo, e os 3 usuários Google não conseguem entrar até a Fase 5.
- **REST anônimo nas 30 tabelas:** só `app_settings` (1 linha) e `plan_settings` (5) aparecem; nenhum dado pessoal visível.
- **Storage:** 0 objetos (é a Fase 3); listagem anônima vazia nos 6 buckets.
- **RPC anônimo:** `get_receituario_quota` → 401.
- **Isolamento:** `cron`, `vault`, `net` e Edge Functions continuam vazios.

**Limpeza do container (fim da Fase 2)**
- Apagados: a cópia do backup enviada, o `synth.backup` e as senhas dos testes locais (`s4`, `s5`).
- Volumes da stack local destruídos com `supabase stop --no-backup`.
- Ficam apenas agregados (contagens e md5) e scripts sem dados.

**Pendências registradas**
- SMTP: o usuário confere visualmente (não é verificável por API).
- Fase 3 (Storage), Fase 4/4A e seguintes só com nova autorização.
2. V6 (outros) e V7 (limpeza das sondas).
3. E (ensaio local com o backup real, incluindo a prova de escrita anônima em `webhook_events`).
4. K (kit).
5. G (relatório Gemini).
6. Relatório final.

**Parada:** depois de V, E, K e G, entregar o relatório e as instruções. A **S9 (carga remota) só com autorização explícita**.

### 0.5 Checklist de isolamento — tudo verificado antes da carga (S5)

| # | Controle | Como é garantido | Como é verificado (por mim) |
|---|---|---|---|
| I1 | Autenticação restrita | Hook de access token com allowlist; cadastro público desligado | Login 200/403 das sondas; `GET /auth/v1/settings` com `disable_signup=true`, `anonymous_users=false` e Google desligado (hoje: `false`, `false`, `false`) |
| I2 | RLS | As 30 tabelas com RLS e policies (paridade); `ensure_rls` ativo | Consulta em `pg_class.relrowsecurity` e nas policies; `get_advisors` (security) sem erro |
| I3 | Acesso anônimo às APIs | Só `public` e `graphql_public` são expostos; `pg_graphql` **não** está instalado; `homolog_guard` fora da API | Lista de policies com `anon`/`public` e de funções `SECURITY DEFINER` executáveis por `anon`; prova REST com dados reais no ensaio local (S6.7) e no remoto após a carga |
| I4 | Storage | 6 buckets das migrations; só `blog-images` público (paridade); nenhum objeto até a Fase 3 | Configuração dos buckets e das policies; listagem anônima de bucket privado vazia |
| I5 | E-mails reais | SMTP padrão do Supabase, que só entrega à equipe (documentado); nenhuma Edge Function e nenhuma chave Brevo | O usuário confere o SMTP desativado em U2; `list_edge_functions` vazio |
| I6 | Operações financeiras | Nenhuma function implantada e nenhum secret Stripe; webhook live do Lovable intocado | `list_edge_functions` vazio; nenhum secret criado por mim |
| I7 | Tarefas agendadas | Migrations sem `cron.schedule` (Fase 1); nenhuma trigger com `pg_net` (verificado por grep) | `cron.job` = 0; `vault.secrets` = 0 |
| I8 | Produção Lovable intacta | Nenhuma chamada ao projeto antigo | Nenhum host `dikgmythsvmdbdpjdjmc` em `cron`, funções ou configurações (consulta) |

**Simplificação:** a auditoria CDC durante a homologação (antigo H6) foi **removida**. A eliminação dos dados de teste é provada pelo wipe e recarga do export novo no corte, com checksums iguais. O CDC continua previsto apenas para o rollback pós-corte (§4).

### 0.6 Gemini × Vertex AI (esclarecimento e correção)

**O Gemini API atende tecnicamente.** São os mesmos modelos, com streaming e entrada de imagem. A Fase 4 usa o Gemini API direto, no nível pago.

**Por que o Vertex havia sido citado:** a [página de ZDR do Gemini](https://aistudio.google.com/docs/zdr) diz: *"If your workload requires guaranteed zero data retention or enterprise data processing agreements, use Vertex AI."* O Vertex só se justificaria se fossem exigidos retenção zero garantida, DPA corporativo do Google Cloud ou residência de dados por região. Não é necessário agora.

**Correção da Rev. 2:** eu havia sugerido o Vertex como saída caso a cláusula médica do Gemini API vetasse o uso. Isso estava **impreciso**. Os [Service Specific Terms do Google Cloud](https://cloud.google.com/terms/service-terms), §20(e) "Healthcare Restrictions", têm restrição equivalente: *"Customer will not … use the Generative AI Services for clinical purposes"*, e acrescentam *"non-clinical research, scheduling, or other administrative tasks is not restricted"*. O Vertex não resolveria a cláusula médica.

**Decisão do titular:** o usuário declara que o NuraCan é um app científico, sem finalidade clínica. O gate G-IA deixa de bloquear a Fase 4 e fica registrado como decisão do titular.

**Para registro, com honestidade:** o prompt de `generate-prescription` fala em "raciocínio clínico (prontuário → evidência → catálogo → receita)" e "sugestão de receituário" (`supabase/functions/generate-prescription/index.ts:720,864`), e grava `patient_name`. Ao mesmo tempo, declara servir à "educação e suporte à decisão profissional" e nunca aconselhar pacientes diretamente (`:688`), e afirma que "a prescrição final cabe ao médico responsável" (`:720`). A interpretação jurídica é do titular; não altero o código nem os prompts (sem mudança de comportamento).

**Requisitos que permanecem** (privacidade, não a cláusula médica):
- **somente nível pago**: nos serviços não pagos, os termos preveem uso para melhoria do produto e revisão humana;
- sem File API, cache explícito, grounding ou `store`;
- logs sem conteúdo.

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

**Restrição de rede desta sessão (verificado; detalhes do teste do Session Pooler em §0.2):** o container na nuvem **não** alcança o Postgres remoto. Não há TCP direto, e o proxy re-termina TLS, o que impede o protocolo Postgres. Por isso:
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
- Gemini API, nível pago (§0.6).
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
  - Registrar em `supabase/migrations/README.md`:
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

**Ações manuais do usuário** — *substituídas pelo §0.3 (Rev. 3.1). Esta tabela fica só como histórico: M2 foi cancelado; M3, M5, M8, M9 e M10 foram adiados; M7 passou a ser U3.*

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
- Contas novas e marcadas, sem colidir com usuários reais: `nura-homolog-NN@example.com` (domínio reservado, que nunca entrega e-mail). Elas são criadas pelo próprio fluxo `validate-signup` → `complete-profile` depois da Fase 4A, ou via SQL nas sondas do §0.4. Os fluxos que dependem de receber e-mail são testados no Mailpit da stack local.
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
- Auth: sem SMTP próprio, as mensagens chegam só a membros da equipe. As contas de teste usam `@example.com` e não recebem e-mail; os fluxos de e-mail são testados no Mailpit local.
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

**H6. (Removido na Rev. 3.1.)** A auditoria CDC durante a homologação foi retirada para simplificar. A prova de eliminação dos dados de teste é o wipe e a recarga do export novo, com checksums iguais (Fase 8). O CDC permanece apenas para o rollback pós-corte (§4).

**H7. Privacidade:** os testes de IA usam apenas contas de teste e conteúdo sintético; nenhuma conversa ou receita real é enviada ao Gemini.

### Fase 2 — Carga do schema e dos dados reais no projeto remoto (exige autorização explícita)

> **Rev. 3.1:** o procedimento detalhado e vigente está em §0.4 (S1–S9). Os itens abaixo continuam válidos onde não conflitam: o schema vai via MCP, a carga de dados via Windows pelo Session Pooler, e a auditoria CDC da homologação e o snapshot T0 ficam para o corte.

1. **Ensaio local completo**, obrigatório antes do remoto: schema pelas 65 migrations, guard, CDC, wipe, carga de dados, validação, wipe de novo, recarga. Os resultados precisam ser idênticos.
2. **Schema remoto (daqui, via MCP, sem PII)**
   - Aplicar as 65 migrations em ordem, cada uma numa transação com `execute_sql`, e registrar `version`/`name`/`statements` em `supabase_migrations.schema_migrations` com as **versões originais**.
   - Não usar `apply_migration`, que gera uma versão nova.
   - As migrations criam vector/pg_trgm em `public` (como em produção) e pg_cron/pg_net.
3. **Guarda:** aplicar `15_homolog_guard.sql`. O usuário ativa o hook (H2); eu testo que um login fora da allowlist recebe 403.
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

### Fase 4 — Edge Functions (exige autorização)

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

Todos os itens do §5, mais o checklist de isolamento I1–I8 (§0.5). O rollback (§4) é ensaiado no **ambiente local**.

### Fase 8 — Corte (janela de manutenção; exige autorização)

1. **Antes da janela:**
   - comparar `schema_migrations` e o schema do **export novo** com o repositório. Se o Lovable tiver mudado o schema, recuperar a mudança como migration e aplicá-la antes da carga;
   - integrar `main` ao branch de migração e revisar.
2. **Congelamento** do app antigo (aviso de manutenção) e **export novo** do Lovable, entregue ao container (baseline) e ao computador do usuário (carga).
3. **Eliminação dos dados de teste e sincronização com o Lovable:**
   1. repetir o checklist de isolamento I1–I8 (§0.5) e registrar o resultado;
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
| Isolamento (homologação) | Zero e-mails a não-membros; zero chamadas live; cron inativo; login fora da allowlist recebe 403; checklist I1–I8 aprovado |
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

### 6.2 Gemini (ver §0.6, que prevalece)

- Somente o nível pago, sem File API, cache, grounding ou `store`.
- Minimização: prompts sem nome, CPF/CRM ou e-mail; logs sem conteúdo.
- Atualizar a página de Privacidade.
- **G-IA:** resolvido por decisão do titular (uso científico, não clínico; §0.6). O Vertex AI **não** é alternativa para a cláusula médica, pois tem restrição equivalente (§20(e) dos Service Specific Terms). Ele só seria considerado por exigência de ZDR, DPA ou residência de dados.

## 7. Arquivos

| Tipo | Arquivos |
|---|---|
| **Fase 1** | `supabase/migrations/2025101307445…_recovered_from_backup.sql` (×5), edição de `20251015003450_*`, `20251015154104_*` e `20251030024109_*`, `supabase/migrations/README.md`, `.gitignore`, `docs/MIGRATION_PLAN.md` |
| **Fases seguintes** | `scripts/migration/{15_homolog_guard.sql, 20_load_data.ps1, 20_load_data.sh, 21_wipe.sql, 22_post_load.sql, schema_fingerprint.sql, isolation_checks.sql, validate_counts.sql, audit_cdc.sql (só para o rollback pós-corte), 30_rewrite_urls.sql, 40_copy_storage.ts, 50_cron.sql, 60_stripe_reconcile.ts, 70_backport_delta.sql, 71_pk_diff.sql}`, `supabase/functions/_shared/{ai.ts, env.ts}`, `src/pages/auth/ResetPassword.tsx`, `netlify.toml`, `.env.example`, migrations aditivas da Fase 4A; alterações pontuais em `GoogleAuthButton.tsx`, `App.tsx` (rota), `vite.config.ts`, `package.json`, `index.html`, `config.toml` e nas functions citadas |
| **Removidos** | `src/integrations/lovable/`, `bun.lock*`, `.env` do índice |

A abordagem de baseline/`migrations_legacy` da Rev. 2 foi **descartada**: com as 5 migrations recuperadas e as 2 correções, a cadeia original é reproduzível, o que evita refatoração.

## 8. Verificação desta etapa (preparação da Fase 2, Rev. 3.1)

1. **S2:** `rls_auto_enable` sem `EXECUTE` para `PUBLIC`, `anon`, `authenticated` e `service_role`; sonda em transação revertida com `relrowsecurity = true`; os 2 avisos de segurança sumiram.
2. **S3:** 65 versões registradas no remoto; impressão digital do schema remoto igual à da stack local.
3. **S4/S5:** checklist I1–I8 (§0.5) aprovado, com login 200/403 das sondas e `disable_signup = true`.
4. **S6:**
   - ensaio local com contagens e checksums iguais à baseline do arquivo;
   - zero órfãos de FK;
   - segunda recarga idêntica;
   - prova REST anônima com dados reais em agregados.
5. **S7/S8:**
   - kit enviado com `SHA256SUMS`;
   - commit só de scripts (sem dados) e da documentação;
   - `git status` limpo;
   - nenhum dado real no remoto.
6. **Parar** antes de S9, que exige autorização explícita.
