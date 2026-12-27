# Configuração do Supabase

## Projeto e repositório

- **Projeto Supabase:** `iwmccutxypxnfmjvhyoa`
- **URL:** `https://iwmccutxypxnfmjvhyoa.supabase.co`
- **Região:** `us-east-1`
- **Repositório:** `morochrislegal/VistolMobi`

Não crie um segundo projeto para esta implantação. Antes de executar SQL, confira o identificador do projeto no painel.

## 1. Chave pública e Auth

`js/config.js` usa a URL do projeto e uma chave `sb_publishable_...`. Essa chave é pública por definição; a proteção dos dados vem de Auth e RLS. Não a substitua por `service_role` ou por uma chave `sb_secret_...`.

Em **Authentication → URL Configuration**, configure:

- Site URL de produção: `https://morochrislegal.github.io/VistolMobi/`
- Redirect URL de produção: a mesma URL, incluindo `/VistolMobi/`
- Durante desenvolvimento: `http://127.0.0.1:8080/` e, se usado, `http://localhost:8080/`

Ative o provedor de e-mail/senha. A política de confirmação de e-mail deve corresponder ao ambiente: para produção, mantenha confirmação de e-mail ativa. Não desative proteções de Auth para contornar erros de login.

## 2. Aplicar migrations

Faça um backup pelo painel antes da implantação. Aplique as migrations na ordem abaixo, em uma conexão com privilégio de administrador do projeto:

1. `supabase/migrations/20261214230000_vistoimobi_core.sql`
2. `supabase/migrations/20261214231000_vistoimobi_rls.sql`
3. `supabase/migrations/20261214232000_vistoimobi_integrity_fix.sql`
4. `supabase/migrations/20261214232500_vistoimobi_axis_values.sql`
5. `supabase/migrations/20261214233000_vistoimobi_ui_fields.sql`
6. `supabase/migrations/20261214234000_vistoimobi_import_rpc.sql`

A migration `20261214232500` precisa ser aplicada e commitada antes da `20261214233000`: o PostgreSQL não permite usar, na mesma transação, um valor de enum recém-adicionado. Não junte os dois arquivos em um único script.

Elas foram escritas para reaplicação aditiva, mas isso precisa ser comprovado no banco. Não execute `DROP`, `TRUNCATE`, reset do banco ou remoção de tabelas existentes como atalho.

Depois, confira no Table Editor as tabelas do app, inclusive `archived_entries`, e em Database → Functions as RPCs `set_inspection_review` e `import_backup`.

## 3. Criar o primeiro administrador

O bootstrap é deliberadamente manual e único:

1. Em **Authentication → Users**, crie o usuário real do primeiro administrador e confirme seu e-mail.
2. Abra `supabase/bootstrap_first_admin.sql`.
3. Em uma cópia local não commitada, substitua `admin@example.com` pelo e-mail autorizado e `Minha imobiliária` pelo nome da organização.
4. Execute o script uma vez no SQL Editor do projeto correto.
5. Confirme uma organization, uma profile, uma membership `admin`/`active` e um registro em `audit_logs`.

Uma segunda execução deve falhar por já existir administrador ativo. O lock transacional serializa tentativas concorrentes. Não remova essa proteção e não use o endereço fictício como conta real.

Depois do primeiro admin, novos membros entram por convite; não repita o bootstrap.

## 4. Implantar a função de equipe

Implante `supabase/functions/team-admin` no mesmo projeto. A função exige `Authorization: Bearer <access token do usuário>` e aceita somente as ações `invite`, `accept`, `set_role`, `disable`, `enable` e `list`.

Os segredos `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ANON_KEY` e `SUPABASE_URL` pertencem exclusivamente ao ambiente da função. Não os copie para JavaScript público, HTML, CSS, `.env.example` ou GitHub.

As origens permitidas estão na constante `ALLOWED_ORIGINS` em `supabase/functions/team-admin/index.ts`. Inclua apenas origens realmente usadas. Uma origem desconhecida não recebe `Access-Control-Allow-Origin`.

Verificação mínima depois do deploy:

- chamada sem token é recusada;
- `list` como `vistoriador` ou `revisor` é recusado;
- admin lista e convida membros somente na própria organização;
- mudança de papel e desativação geram auditoria;
- o último admin ativo não pode ser desativado;
- cancelamento de membership pendente é tratado como cancelamento de convite.

## 5. Dados locais e migração

A migração não é automática. O usuário admin precisa iniciar o fluxo no navegador que contém os dados antigos:

1. revisar a prévia dos registros detectados;
2. baixar o backup local antes de qualquer alteração;
3. importar pela RPC `import_backup`;
4. conferir contagens e conflitos;
5. recarregar e verificar os dados remotos;
6. somente então autorizar explicitamente a limpeza da chave antiga.

A repetição do mesmo arquivo usa `source_hash` para evitar duplicação. Outro computador não tem acesso ao `localStorage` deste navegador.

## 6. PWA e limitações do plano Free

O Service Worker guarda apenas arquivos estáticos da mesma origem. Para atualizar o shell, altere `CACHE_NAME` em `sw.js`, publique todos os arquivos e teste uma atualização com o app já instalado.

Sem agendador central configurado, notificações baseadas no frontend só ocorrem enquanto o site está aberto. Pausa de projeto, limites de cota e retenção de backups dependem do plano Supabase vigente; confirme esses limites no painel antes de operar em produção.

## 7. Validação obrigatória

Execute `node --test tests/*.test.mjs`, os testes SQL com `ROLLBACK`, os fluxos de Auth e os CRUDs em dois navegadores. Valide conflito de versão e offline. Rode os advisors de segurança e performance.

**Não trate este roteiro como evidência de execução.** A versão só deve ser publicada depois que os testes essenciais tiverem resultados registrados e nenhum bloqueio aberto.
