# VistoImobi Supabase Security Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Entregar o VistoImobi com Supabase Auth, PostgreSQL multi-organização, RLS real, convites administrativos, bootstrap único do primeiro administrador e persistência na nuvem sem perder as funcionalidades atuais.

**Architecture:** O app HTML/CSS/JS puro permanece; novas camadas entram como módulos em `js/`. O banco é relacional por organização, com RLS em todas as tabelas privadas e funções `SECURITY DEFINER` restritas. Sem build e sem framework novo. Todo o trabalho acontece no repositório GitHub `morochrislegal/VistolMobi`, branch `supabase-security-implementation`.

**Tech Stack:** HTML5, CSS, JavaScript ES2022, Supabase JS 2.x (bundle UMD versionado), Supabase Auth, PostgreSQL 17, RLS, Edge Functions (Deno), Node `node --test`.

**Spec:** `docs/superpowers/specs/2026-12-14-supabase-security-design.md`

## Global Constraints
- Fonte de trabalho: repositório GitHub `morochrislegal/VistolMobi`. Não usar a extração local do ZIP.
- Único projeto Supabase: `iwmccutxypxnfmjvhyoa` (`us-east-1`). Não criar outro projeto.
- Não usar `DROP`, `TRUNCATE`, reset do banco, `ALTER ... DISABLE ROW LEVEL SECURITY` nem remover tabelas existentes.
- `service_role`, senhas e tokens privados nunca entram no frontend, HTML, CSS ou repositório.
- Manter `SCHEMA_VERSION = 2`, chave `vistoimobi_data_v1`, formato de backup e todas as telas atuais.
- `localStorage` original só é removido após confirmação explícita do usuário.
- Service Worker cacheia apenas o shell; respostas privadas nunca entram no Cache Storage.
- Publicar no GitHub Pages somente após os testes essenciais e revisão.

## Review Focus
- Importar o mesmo backup duas vezes: a segunda é reconhecida, sem duplicar registros.
- Sessão expirada durante gravação: falha com aviso, sem "salvo" falso e sem sobrescrever dado alheio.
- Revisor alterando campos operacionais: registra revisão, não edita a vistoria.
- Usuário desativado: perde acesso mesmo com JWT válido.
- Duas abas editando a mesma vistoria: a segunda recebe conflito explícito.

---

### Task 1: Núcleo do schema e helpers de autorização

**Files:**
- Create: `supabase/migrations/20261214230000_vistoimobi_core.sql`

**Interfaces:**
- Produces: 17 tabelas (`organizations`, `profiles`, `memberships`, `properties`, `stages`, `tags`, `inspections`, `inspection_tags`, `inspection_rooms`, `inspection_items`, `inspection_stage_history`, `inspection_route_history`, `inspection_reviews`, `notification_configs`, `notifications`, `audit_logs`, `import_batches`); enums `app_role`, `member_status`, `inspection_axis`; helpers `public.current_org_ids()`, `public.has_role(uuid, app_role[])`, `public.is_org_admin(uuid)`; trigger `public.set_updated_at()`.

- [ ] **Step 1: Escrever a migration do schema** — 17 tabelas com `organization_id`, chaves estrangeiras compostas que impedem vínculo entre organizações, `unique` por organização, índices por `organization_id`/`inspection_id`/`updated_at`, JSONB em jurídico/manutenção/configurações, `version integer default 1` em `properties`/`inspections` e `notification_configs.organization_id` como chave primária.
- [ ] **Step 2: Criar helpers com `SECURITY DEFINER`** — `current_org_ids()` só retorna organizações do usuário autenticado; `has_role`/`is_org_admin` exigem membership ativo; `search_path = public, pg_temp`; EXECUTE revogado de `public`/`anon` e concedido a `authenticated`.
- [ ] **Step 3: Aplicar via Supabase MCP** — `apply_migration` `vistoimobi_core`; `list_migrations` mostra a entrada e `list_tables` mostra as 17 tabelas.
- [ ] **Step 4: Verificar estrutura** — `execute_sql` confirma `relrowsecurity = true` nas 17 tabelas e nenhuma função SECURITY DEFINER executável por `anon`.

### Task 2: RLS, proteção de memberships e correção da função exposta

**Files:**
- Create: `supabase/migrations/20261214231000_vistoimobi_rls.sql`
- Create: `supabase/tests/rls_security.sql`

**Interfaces:**
- Consumes: helpers da Task 1.
- Produces: policies por tabela; trigger `public.guard_membership_changes()`; RPC `public.set_inspection_review(uuid, text, text)`; `revoke execute on function public.rls_auto_enable() from public, anon, authenticated`.

- [ ] **Step 1: Escrever policies** — leitura por membro ativo; escrita operacional de `properties`/`stages`/`tags` por admin; `inspections` inserível por admin/vistoriador e atualizável por admin ou `assigned_to`; `inspection_reviews` por admin/revisor; `audit_logs` legível só por admin e gravável só por trigger; `memberships` gerenciada só por admin da mesma organização.
- [ ] **Step 2: Impedir elevação de privilégio** — `guard_membership_changes()` recusa mudança de `role`/`status` por não-admin, recusa `role = 'admin'` por não-admin e recusa remoção/rebaixamento do último admin ativo.
- [ ] **Step 3: Restringir revisão** — `set_inspection_review` valida membership revisor/admin, atualiza `inspections.review_status`, insere em `inspection_reviews` e registra auditoria; revisor não recebe UPDATE direto em `inspections`.
- [ ] **Step 4: Corrigir `rls_auto_enable()`** — revogar EXECUTE de `public`, `anon`, `authenticated`, preservando função e trigger.
- [ ] **Step 5: Aplicar e verificar** — `apply_migration` `vistoimobi_rls`; advisors de segurança sem `anon_security_definer_function_executable` nem `authenticated_security_definer_function_executable`.
- [ ] **Step 6: Escrever e rodar o teste SQL** — `supabase/tests/rls_security.sql` cria duas organizações e usuários de teste em transação com `rollback`, alterna `role authenticated` e `request.jwt.claims`, e afirma: membro da org A não lê a B; não-admin altera a própria membership recebe erro; não-admin promove a si mesmo recebe erro; revisor não atualiza `inspections`; admin da org A não altera membro da B; usuário desativado não lê dados. Sempre terminar com `rollback`.

### Task 3: Bootstrap único do primeiro administrador

**Files:**
- Create: `supabase/bootstrap_first_admin.sql`

**Interfaces:**
- Produces: script manual protegido contra segunda execução, criando organização, profile e membership admin para o e-mail informado.

- [ ] **Step 1: Escrever para o SQL Editor** — bloco `DO $bootstrap$ ... $bootstrap$` com `v_email text := 'admin@example.com'` e `v_organization_name text := 'Minha imobiliária'` editáveis no topo; sem sintaxe `:'email'` do psql.
- [ ] **Step 2: Implementar proteções** — `pg_advisory_xact_lock`; exceção se já existir admin; localizar usuário em `auth.users` por e-mail; exceção se não existir; inserir `organizations`, `profiles` e `memberships` com `status = 'ativo'`; auditoria `bootstrap.first_admin`. Segunda execução falha sem alterar dados.
- [ ] **Step 3: Validar sem executar** — sem `DROP`, `TRUNCATE` ou `DELETE`; conflitos tratados sem elevar outro usuário.
- [ ] **Step 4: Documentar a execução** — `docs/SETUP_SUPABASE.md` descreve criar o usuário em Authentication → Users, substituir os dois valores, executar uma vez e conferir o resultado.

### Task 4: Edge Function de administração da equipe

**Files:**
- Create: `supabase/functions/team-admin/index.ts`
- Create: `supabase/functions/team-admin/deno.json`

**Interfaces:**
- Produces: função `team-admin` com ações `invite`, `accept`, `set_role`, `disable`, `enable`, `list`; entrada `{ action, email?, user_id?, role? }`; saída `{ ok, data?, error? }`.

- [ ] **Step 1: Validar token e permissão** — extrair `Authorization`, resolver com `auth.getUser(token)`, recusar token ausente/inválido; ações administrativas exigem admin ativo; `accept` exige só o próprio usuário com membership pendente.
- [ ] **Step 2: Implementar ações** — `invite` usa `auth.admin.inviteUserByEmail` e grava o papel escolhido; `accept` ativa só a membership pendente do próprio usuário, sem confiar no request; `set_role`/`disable`/`enable` preservam o último admin; `list` devolve membros com nome, e-mail, papel, estado e entrada.
- [ ] **Step 3: Publicar e verificar** — `deploy_edge_function` com `verify_jwt = true`; `list_edge_functions` mostra a função; chamada sem token retorna 401.

### Task 5: Cliente Supabase, configuração e sessão

**Files:**
- Create: `js/config.js`, `js/supabase-client.js`, `js/auth.js`, `js/permissions.js`, `js/errors.js`
- Create: `vendor/supabase.min.js`, `vendor/LICENSE-supabase-js.txt`, `vendor/README.md`
- Modify: `index.html`

**Interfaces:**
- Produces: `window.VistoImobiConfig` (`supabaseUrl`, `supabasePublishableKey`); `window.vistoimobi.supabase`; `window.vistoimobi.auth` (`getSession`, `signIn`, `signOut`, `requestPasswordReset`, `updatePassword`, `onSessionChange`); `window.vistoimobi.permissions.can(action, context)`.

- [ ] **Step 1: Fixar a biblioteca** — bundle UMD 2.x versionado, URL e SHA-256 registrados em `vendor/README.md`, licença do pacote incluída.
- [ ] **Step 2: Configuração e cliente** — `persistSession: true`, `autoRefreshToken: true`, `detectSessionInUrl: true`.
- [ ] **Step 3: Sessão e erros** — traduções em português, distinção 401/403, sessão expirada encerra a sessão local.
- [ ] **Step 4: Permissões** — ações `manage_team`, `manage_settings`, `manage_properties`, `create_inspection`, `edit_inspection`, `review_inspection`, `export_data` derivadas de `session.role` e `assigned_to`; o banco continua autoritativo.
- [ ] **Step 5: Tela de login** — e-mail/senha com validação, carregamento, erros, recuperação de senha e formulário de nova senha; a tela substitui o painel até haver sessão.

### Task 6: Camada de dados remota e mapeamento do estado v2

**Files:**
- Create: `js/state-mapping.js`, `js/data.js`
- Create: `tests/state-mapping.test.mjs`
- Modify: `app.js`

**Interfaces:**
- Produces: `mapStateToRows(state)` e `mapRowsToState(rows)` puros; `window.vistoimobi.data` (`loadState`, `saveState`, `importBackup`, `exportBackup`, `subscribe`).

- [ ] **Step 1: Testes do mapeador** — `node --test tests/state-mapping.test.mjs`: estado v2 mínimo, `propertyId` órfão vira imóvel, `rooms`/`items` preservados, jurídico/manutenção preservados, históricos preservados, etiquetas normalizadas, `archivedEntries` mantidos.
- [ ] **Step 2: Implementar `state-mapping.js`** — funções puras; IDs locais viram `code`; uuid do banco é o identificador canônico.
- [ ] **Step 3: Implementar `data.js`** — carga por organização, gravação por diff com `version`/`updated_at` e conflito explícito, importação via RPC apenas por admin (acrescenta e relata conflitos sem sobrescrever), export no envelope `{ app, schemaVersion, exportedAt, data }`.
- [ ] **Step 4: Adaptar `app.js`** — remover `CURRENT_USER_ROLE` e o fallback `'admin'`; `currentUserName()` usa o perfil real; `saveState()` assíncrona e os 24 pontos de chamada aguardam o banco antes do sucesso.
- [ ] **Step 5: Rodar os testes** — `node --test tests/state-mapping.test.mjs` passa; `node --check` sem erro.
- [ ] **Step 6: Fixar modos de falha** — cliente simulado cobre sessão expirada (erro sem sucesso falso), conflito de versão (segunda escrita rejeitada) e revisor usando apenas `set_inspection_review`.

### Task 7: Migração segura dos dados locais

**Files:**
- Modify: `app.js` (`importBackupFile`, `exportBackup`, `restoreSafetyCopy`)
- Create: `tests/migration.test.mjs`

**Interfaces:**
- Produces: fluxo `Detectar → Exportar backup local → Importar na nuvem → Confirmar → Limpar local`.

- [ ] **Step 1: Testes de migração** — formato, `schemaVersion <= 2`, tamanho máximo de 8 MB, contagens, `propertyId` sem imóvel e hash de lote repetido.
- [ ] **Step 2: Prévia** — contagens e vínculos inválidos antes de gravar; vínculo quebrado bloqueia a importação.
- [ ] **Step 3: Importação transacional** — `import_batches.source_hash` único; reenvio devolve o resultado anterior; falha reverte tudo; `(organization_id, code)` evita duplicata entre usuários.
- [ ] **Step 4: Preservar o original** — manter `vistoimobi_data_v1` e `vistoimobi_data_v1_safety`; remover o local só após confirmação explícita e export do backup.

### Task 8: Equipe, notificações, offline e indicadores

**Files:**
- Modify: `index.html`, `styles.css`, `app.js`, `sw.js`

**Interfaces:**
- Produces: `renderTeam()`, `inviteMember()`, `setMemberRole()`, `toggleMemberAccess()`, agendador deduplicado e `updateConnectionStatus()` com `Sincronizado`, `Sincronizando`, `Offline · sem gravar`.

- [ ] **Step 1: Provar a função exposta** — `team-admin` exige admin; UI de equipe só para admin; nenhuma ação administrativa via `anon`.
- [ ] **Step 2: Página de equipe** — listar membros, convidar com papel, alterar papel, desativar/reativar, exibindo o motivo real do erro.
- [ ] **Step 3: Deduplicar notificações** — `dedupe_key` única; inserção `ON CONFLICT DO NOTHING`.
- [ ] **Step 4: Ser honesto sobre agendamento** — sem agendador central, avisar que os avisos dependem do site aberto; WhatsApp segue sem integração e rotulado.
- [ ] **Step 5: Blindar o Service Worker** — cache só do shell; sem `cache.put` em URLs de API ou respostas privadas; offline somente leitura com dados já em memória e reconexão após reload.

### Task 9: Documentação e entrega

**Files:**
- Modify: `README.md`
- Create: `docs/SETUP_SUPABASE.md`, `docs/SECURITY.md`, `.env.example`, `.gitignore`

**Interfaces:**
- Produces: documentação do projeto `iwmccutxypxnfmjvhyoa`, repositório `morochrislegal/VistolMobi` e bootstrap do primeiro administrador.

- [ ] **Step 1: `README.md`** — arquitetura, execução, publicação em `/VistolMobi/`, estrutura e estado real das funcionalidades.
- [ ] **Step 2: `docs/SETUP_SUPABASE.md`** — Auth, publishable key, migrations, primeiro admin, convites, PWA e limitações do plano Free.
- [ ] **Step 3: `docs/SECURITY.md`** — RLS por tabela, matriz de papéis, credenciais, rotação, auditoria, backup e incidente.
- [ ] **Step 4: `.env.example` e `.gitignore`** — só nomes de variáveis e valores fictícios; excluir `.env`, backups e artefatos locais.
- [ ] **Step 5: Verificar segredos** — nenhuma ocorrência de `service_role`, `sb_secret_`, senhas ou tokens em HTML, JS, docs ou `.env.example`.

### Task 10: Testes finais e publicação

**Files:**
- Modify: arquivos anteriores conforme falhas encontradas.

**Interfaces:**
- Produces: evidência de schema, RLS, Auth, dados, migração e interface funcionando.

- [ ] **Step 1: Testes locais** — `node --test tests/*.test.mjs` e `node --check` em todos os JS.
- [ ] **Step 2: Testes de RLS** — `supabase/tests/rls_security.sql` completo, sempre com `rollback`.
- [ ] **Step 3: Navegador** — servidor local, login, senha errada, e-mail inválido, recuperação, sessão persistente, logout, acesso sem sessão, CRUD de imóvel e vistoria, jurídico e manutenção, importação, dois navegadores, conflito e offline; conferir console e rede.
- [ ] **Step 4: Advisors e schema** — advisors (security/performance/health), tabelas, migrations e edge functions sem avisos novos.
- [ ] **Step 5: Publicar** — enviar arquivos alterados para `morochrislegal/VistolMobi` em `supabase-security-implementation`, sem `.backups/`, `.env` ou segredos.
- [ ] **Step 6: Validar** — `https://morochrislegal.github.io/VistolMobi/` carrega sem 404, Service Worker ativo e login funcional.
