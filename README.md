# VistoImobi

Aplicação web para gestão de imóveis e vistorias, com eixos normal, jurídico e manutenção. O frontend continua em HTML, CSS e JavaScript puro; Supabase fornece autenticação, PostgreSQL, Row Level Security e a Edge Function de administração da equipe.

## Arquitetura

- **Frontend:** `index.html`, `styles.css`, `app.js` e módulos em `js/`, sem framework ou etapa de build.
- **Autenticação:** Supabase Auth, sessão persistente, renovação automática, recuperação de senha e logout.
- **Dados:** PostgreSQL com isolamento por `organization_id`, RLS e vínculos compostos entre registros da mesma organização.
- **Papéis:** `admin`, `vistoriador` e `revisor`; o banco é a autoridade final, não os controles visuais.
- **Equipe:** `supabase/functions/team-admin` executa operações administrativas após validar o usuário e sua membership.
- **Importação:** backup local convertido para o schema e enviado à RPC transacional `import_backup`.
- **PWA:** o Service Worker em `sw.js` guarda somente o shell. Dados privados do Supabase não são colocados no cache público.

## Executar localmente

Na raiz do repositório:

```powershell
npx --yes http-server . -p 8080 -a 127.0.0.1 -c-1
```

Abra `http://127.0.0.1:8080/`. Não abra `index.html` por `file://`: Auth, Service Worker e requisições precisam de HTTP.

A configuração pública fica em `js/config.js`. Ela contém somente a URL do projeto e a chave **publishable**, que pode ser usada no navegador quando RLS está ativa. Nunca adicione `service_role`, `sb_secret_`, senhas ou tokens privados a arquivos do repositório.

## Publicação

O site usa caminhos relativos e pode ser publicado pelo GitHub Pages em:

`https://morochrislegal.github.io/VistolMobi/`

Antes de publicar, configure as URLs de Auth e as origens permitidas da Edge Function conforme [docs/SETUP_SUPABASE.md](docs/SETUP_SUPABASE.md), execute os testes essenciais e valide o fluxo em produção.

## Estrutura

```text
app.js                         interface e regras de apresentação
js/auth.js                     sessão e fluxos de autenticação
js/data.js                     acesso remoto e persistência
js/state-mapping.js            conversão entre estado da UI e linhas SQL
js/permissions.js              permissões para apresentação
vendor/supabase.min.js         Supabase JS vendorado
supabase/migrations/           schema, integridade, RLS e RPCs
supabase/functions/team-admin/ administração de membros e convites
supabase/bootstrap_first_admin.sql  bootstrap único do primeiro admin
supabase/tests/                testes SQL transacionais
tests/                         testes JavaScript
```

## Testes

```powershell
node --test tests/*.test.mjs
node --check app.js
node --check js/auth.js
node --check js/data.js
node --check js/state-mapping.js
node --check sw.js
```

Os testes SQL em `supabase/tests/` usam transação e `ROLLBACK`; execute-os no projeto correto e confirme que não restaram registros de teste. Eles não são substituídos pelos testes JavaScript.

## Limites deliberados

- Sem conexão, o app não deve afirmar que uma alteração foi salva na nuvem. O comportamento permitido é **somente leitura** dos dados já disponíveis na sessão.
- O Service Worker não é uma fila de sincronização e não armazena respostas privadas do Supabase.
- Avisos gerados pelo frontend dependem do site estar aberto. Não há agendador central nem integração de WhatsApp.
- O `localStorage` antigo é lido apenas no fluxo explícito de migração. A limpeza exige confirmação após backup e importação bem-sucedida.

Consulte [docs/SECURITY.md](docs/SECURITY.md) para a matriz de segurança e [README.txt](README.txt) para a descrição funcional histórica do protótipo.

## Estado da entrega

A implementação ocorre na branch `supabase-security-implementation` do repositório `morochrislegal/VistolMobi`. A presença de uma migration ou função no repositório não comprova sua aplicação remota; a publicação final depende das evidências descritas em `docs/superpowers/plans/2026-12-14-supabase-security-implementation.md`.

O estado atual de cada verificação — o que passou, o que está pendente e o que está bloqueado — está registrado em [docs/VERIFICATION.md](docs/VERIFICATION.md).
