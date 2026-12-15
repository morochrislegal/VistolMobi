# VistoImobi — autenticação, nuvem e segurança

## Intenção
Transformar o VistoImobi em aplicação multiusuário com dados por organização, preservando comportamento, visual e dados existentes. Repositório: `morochrislegal/VistolMobi`. Único Supabase: `iwmccutxypxnfmjvhyoa` (`us-east-1`). A fonte de trabalho é exclusivamente o GitHub.

## Metas e limites
- Exigir Supabase Auth antes de expor dados operacionais.
- Compartilhar dados somente entre membros da mesma organização.
- Aplicar `admin`, `vistoriador` e `revisor` no banco.
- Preservar backup JSON v2 e permitir migração com prévia e idempotência.
- Não apagar o `localStorage` original durante a migração.
- Não migrar de framework, reconstruir telas, adicionar WhatsApp sem provedor ou prometer agendamento indisponível.
- Manter offline sem fingir salvamento e sem cache de respostas privadas.

## Abordagens consideradas
1. **JavaScript puro com módulos e Supabase JS — escolhida.** Menor mudança, compatível com GitHub Pages, sem build ou segredos no frontend.
2. **Vite apenas para empacotar.** Adiciona toolchain sem ganho funcional necessário.
3. **Migração para framework.** Rejeitada pelo risco de regressão.

## Arquitetura
### Frontend
Módulos para configuração pública, cliente Supabase, Auth, permissões, dados e erros. `app.js` mantém a lógica e interface. A inicialização aguarda sessão, perfil, membership e dados; escritas aguardam confirmação remota antes de mostrar sucesso.

### Banco
17 tabelas relacionais: organizações, perfis, memberships, imóveis, vistorias, etapas, etiquetas/vínculos, ambientes/itens, históricos, revisões, notificações/configuração, lotes e auditoria. JSONB somente para jurídico, manutenção e configurações flexíveis. Todas as linhas operacionais carregam `organization_id` diretamente ou por relação protegida. `updated_at` e versões impedem sobrescrita silenciosa. Importações usam hash e transação.

### Segurança
RLS e policies SELECT/INSERT/UPDATE/DELETE por papel. Memberships e papéis nunca são confiáveis quando vindos do frontend. Helpers `SECURITY DEFINER` usam `search_path` fixo e EXECUTE revogado de `public`/`anon`. `public.rls_auto_enable()` será preservada, com execução direta revogada de `public`, `anon` e `authenticated`. Não remover tabelas nem desativar RLS.

### Bootstrap e equipe
O primeiro usuário é criado no Dashboard. Script SQL manual e protegido contra segunda execução cria perfil, organização e membership admin em transação. Não há RPC pública de promoção nem admin fixo no JavaScript. Convites usam Edge Function que valida JWT e admin antes de usar `service_role`, presente apenas no servidor.

### Dados, backup, offline e notificações
A camada remota traduz o estado v2 para operações relacionais. Importação usa RPC transacional. O arquivo e dados locais permanecem até confirmação explícita. Service Worker cacheia apenas shell. Notificações são deduplicadas por chave única; sem agendador central, o navegador informa que depende do site aberto.

## Decisões do arquiteto após revisão
Estas são escolhas técnicas, não decisões atribuídas ao usuário:

1. **Papéis.** Admin gerencia toda a própria organização, equipe, configurações, importação/exportação e auditoria. Vistoriador lê dados operacionais, cria vistorias atribuídas a si e edita apenas suas vistorias, ambientes, itens, etapas e encaminhamentos; não gerencia imóveis, equipe, configurações ou exclusões. Revisor lê e registra revisões pela RPC autorizada, sem UPDATE direto. Importação/exportação completa é administrativa.
2. **Organizações.** Uma membership por usuário, sem seletor. Novas organizações só por SQL do proprietário. Testes usam duas organizações.
3. **Importação.** Somente admin; acrescenta, nunca substitui/exclui. `source_hash` evita repetição e códigos únicos evitam duplicatas entre usuários. Código existente com conteúdo diferente é conflito relatado e ignorado.
4. **Equipe.** Admin escolhe papel no convite. A função cria membership pendente. `accept` ativa apenas a membership do próprio usuário autenticado, sem papel/organização do request. UI lista, convida, altera papel, desativa/reativa. Desativação vale mesmo com JWT válido.
5. **Testes.** Dados sintéticos no único projeto remoto, em transação com rollback. Convite real exige e-mail autorizado/configurado.
6. **Offline.** Dados remotos só em memória e somente leitura ao perder conexão. Reload offline exige reconexão. `localStorage` antigo só participa da migração explícita; logout limpa memória privada.
7. **Notificações.** Chave única deduplica abas/dispositivos; sem eleição de líder nesta versão.

## Testes e entrega
Testes SQL com duas organizações/três papéis; testes JS de normalização, Auth e dados; schema/advisors/policies/funções; servidor estático, `/VistolMobi/`, console, responsividade e offline. Documentação em README, SETUP_SUPABASE, SECURITY e `.env.example`. Não publicar sem evidências nem commitar segredos/dados privados.

## Liberdade do builder
Mapeamento de campos, índices e módulos pode ser ajustado ao código real, mantendo modelo v2 e todas as telas. Recursos indisponíveis serão documentados, não simulados.
