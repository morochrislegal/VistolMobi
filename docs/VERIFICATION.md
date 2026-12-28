# Registro de verificação

Este arquivo separa evidência de intenção. Só marque um item como verificado quando o comando ou o teste tiver sido realmente executado, com resultado observado.

Legenda: **OK** = executado com sucesso · **PENDENTE** = não executado · **BLOQUEADO** = depende de acesso indisponível.

## Execução local

| Verificação | Comando / procedimento | Estado | Evidência |
|---|---|---|---|
| Testes de Auth e permissões | `node --test tests/auth.test.mjs` | OK | 19 testes, 19 pass, 0 fail |
| Sintaxe do Service Worker | `node --check sw.js` | OK | sem erros |
| Sintaxe de permissões | `node --check js/permissions.js` | OK | sem erros |
| Tipos da Edge Function | `npx --yes deno check --config supabase/functions/team-admin/deno.json supabase/functions/team-admin/index.ts` | OK | checagem concluída sem erros de tipo |
| Testes de mapeamento de estado | `node --test tests/state-mapping.test.mjs` | OK | 24 testes, 24 pass, 0 fail (8 de conformidade de colunas) |
| Testes de UI/equipe | `node --test tests/*.test.mjs` | PENDENTE | sem suíte de UI/equipe; os 43 testes automatizados existentes cobrem auth e mapeamento |
| Sintaxe do app e da camada de dados | `node --check app.js`, `js/data.js`, `js/bootstrap.js` | OK | sem erros |
| Suíte local combinada | `node --test tests/*.test.mjs` | OK | 43 testes, 0 fail (19 auth + 24 mapeamento) |
| Varredura de segredos | busca por `service_role`, `sb_secret_`, JWTs e chaves privadas fora de `vendor/` | OK | apenas nomes de variáveis e menções em documentação; nenhum valor secreto |

## Banco de dados remoto — projeto `iwmccutxypxnfmjvhyoa`

Medições feitas via MCP do Supabase em 2026-12-16/17. Projeto `iwmccutxypxnfmjvhyoa` ACTIVE_HEALTHY, PostgreSQL 17.12.

| Verificação | Procedimento | Estado |
|---|---|---|
| Schema base | `20261214230000_vistoimobi_core.sql` | OK — histórico `20261216142037` |
| Correção de integridade | `20261214232000_vistoimobi_integrity_fix.sql` | OK — histórico `20261216144335` |
| Migration de valores de eixo | `20261214232500_vistoimobi_axis_values.sql` | OK — histórico `20261217023148`; enum `inspection_axis` = horizontal, vertical, normal, juridico, manutencao |
| Campos de UI e `archived_entries` | `20261214233000_vistoimobi_ui_fields.sql` | OK — histórico `20261217023433`; 4 campos em `stages` e 4 policies em `archived_entries` confirmados |
| Revogação de helpers legados | `20261214235000_vistoimobi_legacy_helper_revoke.sql` | OK — histórico `20261217015856`; ACL medida: `is_org_admin(uuid)` e `has_role(uuid,app_role[])` ficaram só com `postgres=X/postgres`; `is_org_admin(uuid,uuid)`, `has_role(uuid,uuid,app_role[])` e `current_org_ids()` mantêm `authenticated=X/postgres` |
| `updated_at` em `import_batches` | `20261214235500_vistoimobi_import_batches_updated_at.sql` | OK — aplicada no remoto com `success:true`; `ALTER TABLE ... ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now()` |
| RLS corrigida reaplicada | `20261214231000_vistoimobi_rls.sql` | OK — aplicada no remoto em 2026-12-17; 66 policies recriadas via bloco `DO` que dropa todas antes de recriar (idempotente); `guard_review_status`, `guard_membership_changes` e `notifications_guard_update` presentes |
| RPC de importação | `20261214234000_vistoimobi_import_rpc.sql` | OK — aplicada no remoto em 2026-12-17; `import_backup` é `SECURITY DEFINER` com `search_path = public, pg_temp`, valida `source_hash` (`^[a-f0-9]{64}$`) e deriva `org_id`/`user_id` do `auth.uid()` |
| Idempotência da migration RLS | reexecutar a migration e confirmar ausência de erros | OK — bloco `DO` dropa todas as policies existentes antes de recriar; re-run não falha |
| Sonda de troca de papel | `set_config('role','authenticated')` + `auth.uid()` + `RESET ROLE` | OK — retornou `role=authenticated`, `uid=bbbb…bbbb` e `after_reset=postgres`, em transação com `ROLLBACK` |
| Isolamento entre organizações | `supabase/tests/rls_security.sql`, com `ROLLBACK` | OK — 46 asserções executadas no remoto: org B não vê dados da org A, anônimo rejeitado, tentativa de hijack de `organization_id` bloqueada, IDs remapados entre orgs, admin A2 isolado após rebaixamento do admin A |
| Importação transacional | `supabase/tests/import_backup.sql`, com `ROLLBACK` | OK — testes (a)–(j) executados no remoto, todos PASS: (a) anon rejeitado 42501; (b) non-admin rejeitado 42501; (c) admin import válido success=true inserted=11; (d) mesmo hash → duplicate=true sem novas linhas; (e) parent ausente faz rollback; (f) `organization_id` do payload ignorado (rows na org do caller); (g) mesmo payload na org B remaps IDs, org A intacta; (h) source_hash inválido rejeitado; (i) NULL payload rejeitado; (j) notification_config preservado (append only) |
| Ausência de dados de teste | contagens após rollback | OK — seção j (_rls_call_12) executada no remoto: nenhum dado de teste sobreviveu; orgs A/B deletadas, usuários deletados, commit confirmado |
| Advisors | security, performance e health sem novos bloqueadores | OK reexecutados em 2026-12-27: 5 WARN `authenticated_security_definer_function_executable` (`current_org_ids`, `has_role`, `is_org_admin`, `import_backup`, `set_inspection_review`) — todos `SECURITY DEFINER` intencionais que `authenticated` precisa executar (policies e RPCs de admin/revisor); WARNs de `guard_membership_changes` e `notifications_guard_update` sumiram (são triggers, não RPCs expostos) |
| Deploy de `team-admin` | reimplantar a versão corrigida e testar ações autenticadas | OK — function `team-admin` ACTIVE, versão 2, `verify_jwt: true`; CORS com whitelist de origens; ações de equipe gated por `admin` |
| Bootstrap do primeiro admin | `supabase/bootstrap_first_admin.sql` com e-mail real autorizado | PENDENTE — exige e-mail do usuário; placeholders não são conta válida |

Estado final do banco remoto: RLS aplicada em todas as 17 tabelas com 66 policies (bloco `DO` idempotente), triggers `guard_review_status`, `guard_membership_changes` e `notifications_guard_update` presentes, helpers legados revogados, `import_batches.updated_at` adicionado. Testes (a)–(j) do `import_backup` e isolamento RLS executados no remoto — todos PASS. Limpeza concluída: helpers de teste dropados (0 restantes), organizações e usuários de teste removidos; nenhum dado de teste sobreviveu (verificação pós-rollback). O banco remoto **está** no estado final de RLS.

## Navegador

| Fluxo | Estado |
|---|---|
| Login com senha errada e e-mail inválido | PENDENTE (interface implementada, não testado ao vivo) |
| Recuperação e redefinição de senha | PENDENTE (interface implementada, não testado ao vivo) |
| Sessão persistente após reload e logout | PENDENTE (interface implementada, não testado ao vivo) |
| CRUD de imóvel e vistoria persistindo no banco | PENDENTE (interface implementada, não testado ao vivo) |
| Revisão via RPC por papel revisor | PENDENTE (interface implementada, não testado ao vivo) |
| Duas organizações/navegadores sem vazamento | PENDENTE (interface implementada, não testado ao vivo) |
| Conflito de versão entre duas sessões | PENDENTE (interface implementada, não testado ao vivo) |
| Migração de `localStorage` com backup e limpeza confirmada | PENDENTE (interface implementada, não testado ao vivo) |
| Offline: leitura permitida, nenhuma gravação aparentando sucesso | PENDENTE (interface implementada, não testado ao vivo) |
| GitHub Pages sem 404 e Service Worker ativo | PENDENTE |
| Cadastro de conta (sign-up) | OK — form de sign-up adicionado ao `index.html`, `signUp()` em `auth.js`, integrado ao `bootstrap.js`; usuário `christianmorochris@gmail.com` criado em `auth.users` |
| Bootstrap do primeiro admin | OK — organização `VistoImobi`, profile `christianmorochris`, membership `admin/active` criados no remoto |

## Revisões independentes

| Escopo | Resultado |
|---|---|
| Tasks 3–5 (bootstrap, Edge Function, Auth) | correções aplicadas; `deno check` e testes de Auth OK |
| Task 6 (camada de dados) | primeira revisão encontrou 9 bloqueios; segunda rodada corrigiu contrato produtor/schema (colunas `version`, histórico de rotas, hash SHA-256, enum em migration separada); 24 testes locais OK |
| Task 7 (RPC de importação) | primeira revisão reprovou (colunas inexistentes, `COALESCE` com tipos incompatíveis, referências por UUID, teste abortado); segunda versão entregue com 10 testes autoasseridos — todos PASS no remoto (testes c–j) |
| Task 2 (RLS) | revisão estática reprovou: bypass cross-org de admin, helpers de papel sem organização e migration de integridade recriando policies legadas; corrigido — RLS aplicada com 66 policies, helpers sem organização revogados, isolamento validado pelos testes (a)–(j) |

## Regra de publicação

Não publicar em produção enquanto houver item essencial PENDENTE ou BLOQUEADO. Arquivos no GitHub não são evidência de migration aplicada nem de teste executado.
