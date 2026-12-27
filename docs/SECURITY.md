# Segurança do VistoImobi

## Modelo de isolamento

Cada usuário possui uma membership em uma organização. Registros privados carregam `organization_id`; RLS restringe leitura e escrita a membros ativos autorizados. Foreign keys compostas impedem que uma vistoria, ambiente, item, tag ou histórico referencie um registro de outra organização.

O frontend oculta ações para melhorar a experiência, mas não é uma barreira de segurança. PostgreSQL, as RPCs e a Edge Function precisam rejeitar chamadas diretas indevidas.

## Matriz de papéis

| Capacidade | admin | vistoriador | revisor |
|---|---:|---:|---:|
| Ler dados da própria organização | Sim | Conforme atribuição e política | Conforme política de revisão |
| Gerenciar equipe e configurações | Sim | Não | Não |
| Gerenciar imóveis, etapas e tags | Sim | Não | Não |
| Criar vistoria | Sim | Sim | Não |
| Editar vistoria | Sim | Somente atribuída ao usuário | Não |
| Registrar revisão | Sim, pela RPC quando aplicável | Não | Sim, somente pela RPC |
| Importar backup local | Sim | Não | Não |
| Ler auditoria da organização | Sim | Não | Não |

As políticas efetivas em `supabase/migrations/20261214231000_vistoimobi_rls.sql` são a referência técnica. Qualquer divergência entre esta tabela e o banco deve ser corrigida antes da publicação.

## Superfícies protegidas

- **Tabelas operacionais:** properties, inspections, rooms, items, reviews, tags, históricos e arquivos mortos usam RLS por organização.
- **Memberships:** elevação de papel, aceite, desativação e proteção do último admin não podem depender apenas do cliente.
- **Revisões:** escrita por `set_inspection_review`; insert direto pelo revisor não é permitido.
- **Importação:** `import_backup(p_payload, p_source_hash)` exige admin ativo, deriva organização e autor da sessão e executa em uma transação.
- **Equipe:** `team-admin` valida o JWT do chamador antes de usar credenciais administrativas no servidor.
- **Auditoria e notificações:** registros pertencem à organização e seguem políticas específicas de leitura/escrita.
- **Service Worker:** intercepta somente GETs do shell na mesma origem; não guarda respostas do Supabase.

## Credenciais

Permitido no frontend:

- URL pública do projeto;
- chave `publishable` ou `anon`, somente com RLS corretamente configurada.

Proibido no frontend e no GitHub:

- `service_role` e chaves `sb_secret_`;
- senhas administrativas ou de usuários;
- tokens privados, credenciais de banco e arquivos `.env` reais;
- dumps ou backups contendo dados reais.

A string `SUPABASE_SERVICE_ROLE_KEY` pode aparecer como **nome de variável** no código da Edge Function e na documentação; seu valor nunca pode ser commitado.

### Rotação

1. Gere a nova credencial no painel do Supabase.
2. Atualize somente o local apropriado: publishable no frontend ou segredo no ambiente da função.
3. Reimplante o que depende da credencial.
4. Revogue a anterior e valide login, leitura, escrita e administração.
5. Se houve exposição, preserve evidências, avalie sessões afetadas e registre o incidente.

## Concorrência e integridade

Vistorias e demais entidades com `version` devem usar atualização condicional. Se outra sessão alterou o registro, a operação falha e o usuário recarrega antes de tentar novamente; o app não deve sobrescrever silenciosamente.

A importação usa hash de origem e chave única por organização para deduplicação. Falha de validação ou de vínculo deve abortar o lote inteiro, sem inserção parcial aparentando sucesso.

## Backup e restauração

- Antes de migrations, exporte um backup pelo painel do Supabase e guarde-o fora do repositório.
- Antes de migrar `localStorage`, baixe o backup JSON oferecido pelo app.
- Teste a restauração em ambiente controlado; um arquivo de backup não testado não é evidência de recuperação.
- Não apague dados locais até confirmar importação, persistência após reload e autorização explícita do usuário.

## Resposta a incidente

1. Contenha: revogue a credencial ou sessão afetada; não desative RLS.
2. Preserve: logs de Auth, auditoria e horários relevantes.
3. Avalie: organizações, tabelas e usuários potencialmente afetados.
4. Corrija: policy, RPC, função ou configuração com migration revisada.
5. Verifique: testes de isolamento com duas organizações e regressão dos fluxos legítimos.
6. Registre: causa, alcance, ações e validação, sem incluir segredos ou dados pessoais desnecessários.

## Verificações antes de publicar

- `supabase/tests/rls_security.sql` completo e com `ROLLBACK`.
- Reexecução da migration RLS sem erro.
- `supabase/tests/import_backup.sql` validando admin, duplicidade, referências e rollback.
- Testes autenticados da Edge Function, não apenas verificação de tipos.
- Advisors de segurança e performance sem achados novos bloqueadores.
- Busca por segredos no diff e nos arquivos publicados.
- Nenhum dado de teste ou backup real commitado.
