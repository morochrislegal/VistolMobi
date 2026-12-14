VISTOIMOBI — PROTÓTIPO WEB COM TRÊS EIXOS E NOTIFICAÇÕES

ARQUIVOS
- index.html: estrutura da aplicação.
- styles.css: identidade visual e componentes da interface.
- app.js: navegação, formulários, Kanban em três eixos, checklist sem anexos de imagem, busca ampliada, etiquetas categorizadas, prazos e notificações locais.
- manifest.json e sw.js: instalação/cache offline em hospedagem compatível.

FLUXO DE VISTORIAS — TRÊS EIXOS
- Eixo 1 — Fluxo normal: Aviso de desocupação → Orientação ao inquilino → Agenda da vistoria → Tratativas → Execução → Finalizado → Conferência → Relocação → Envio de chaves Z7 → Anúncio Flip.
- Eixo 2 — Jurídico/Cobrança: uma vistoria em Tratativas pode ser encaminhada ao Jurídico; após a resolução, retorna ao fluxo normal em Execução.
- Eixo 3 — Manutenção: uma vistoria em Execução pode ser encaminhada à Manutenção; após a conclusão, retorna ao fluxo normal em Finalizado.
- Motivos, datas e etapas dos encaminhamentos ficam registrados no histórico do cartão.

NOTIFICAÇÕES E PRAZOS
- Novas vistorias recebem prazo padrão de 30 dias, contados a partir da data da vistoria. Esses padrões podem ser alterados por administradores em “Notificações”.
- O sistema gera um lembrete após os primeiros 5 dias e repete o aviso a cada 5 dias enquanto o prazo estiver em aberto. No dia do vencimento, gera um aviso específico; depois do vencimento, gera um aviso por dia até a vistoria ser finalizada ou cancelada.
- Na central “Notificações”, o administrador pode pausar o sistema, alterar os prazos padrão, estender individualmente a data limite de uma vistoria e desativar/reativar avisos por vistoria.
- Os avisos ficam registrados na central do site. Com permissão do usuário, também podem aparecer como notificações do navegador.
- Limitação importante: como esta versão não tem servidor, o agendador só executa quando o site está aberto em uma aba ativa/em execução. Se o navegador estiver fechado, os avisos não são enviados naquele momento; ao reabrir o site, o sistema verifica o estado atual e gera o aviso devido.
- WhatsApp ainda não envia mensagens automaticamente. O campo de telefone é apenas preparatório. O envio automático exige backend/agendador em servidor e integração com a API oficial do WhatsApp ou provedor compatível.
- O projeto atual exibe um perfil Administrador fixo para demonstração. O bloqueio de telas/ações por papel está previsto na interface, mas autenticação, perfis reais e autorização segura precisam ser implementados no backend antes de uso multiusuário.

CADASTRO DE IMÓVEIS E FILTRO EM PLANILHA
- Cada imóvel pode armazenar código do contrato, edifício, apartamento/unidade, nome do locatário, nome do locador e prestador do serviço, além da identificação, tipo e endereço.
- Cadastros antigos são preservados; os novos campos começam vazios e podem ser preenchidos pela ação “Editar” na lista de imóveis.
- No Kanban, a opção “Planilha A–Z” apresenta as vistorias dos três módulos em formato tabular.
- Os filtros da planilha permitem selecionar módulo (Normal, Jurídico ou Manutenção), edifício, locatário, código do contrato, prestador, locador, etiqueta e situação do prazo.
- A planilha começa ordenada alfabeticamente por edifício e, em seguida, por apartamento/imóvel. Clique nos cabeçalhos para ordenar qualquer coluna em ordem crescente ou decrescente.
- A visualização em quadro Kanban continua disponível; os mesmos filtros afetam as duas visualizações.

BUSCA E ETIQUETAS
- A Visão Geral possui uma busca inteligente por código da vistoria, código do contrato, imóvel, endereço, edifício, unidade, locatário, locador, prestador, responsável, eixo, tipo, etapa, prazo, etiquetas, ambientes, itens e observações.
- A busca da Visão Geral permite combinar texto com filtros por módulo, tipo de vistoria e situação.
- A busca global e a página Todas as vistorias também pesquisam os campos cadastrais e os detalhes do checklist.
- As etiquetas têm categoria (Prioridade, Pendência, Execução, Documentação ou Geral), cor e nome. É possível editar uma etiqueta sem perder seus vínculos com as vistorias. A tela mostra quantas vistorias usam cada etiqueta.
- Etiquetas são agrupadas por categoria no formulário da vistoria e continuam disponíveis como filtro no Kanban.

PREENCHIMENTO DE VISTORIA
- Selecione um imóvel previamente cadastrado.
- O sistema trabalha somente com vistorias de saída. Vistorias de entrada antigas ficam guardadas no backup (campo archivedEntries) e não aparecem nas telas.
- Avalie itens por ambiente: Não verificado, Bom, Regular, Ruim ou Não se aplica.
- Adicione observações individuais por item.
- Registre Observações gerais da vistoria em um campo separado.
- É possível adicionar ambientes e itens personalizados.
- Os dados da vistoria ficam no localStorage do navegador. O envio e armazenamento de imagens não fazem parte desta versão.

COMO EXECUTAR
1. Extraia todos os arquivos para a mesma pasta.
2. Abra index.html em um navegador moderno para testar os recursos locais.
3. Para habilitar cache offline e notificações do navegador, publique em HTTPS ou use um servidor local (não abra por file://).

ARMAZENAMENTO E LIMITAÇÕES
- Esta é uma versão local, sem servidor e sem sincronização entre computadores ou usuários.
- Os dados textuais ficam no perfil do navegador/dispositivo. Limpar os dados do navegador pode apagá-los; use Dados e backup.
- O Service Worker faz cache da interface, mas isso não equivale a sincronização remota nem a um agendador de notificações em segundo plano.
- Login real, permissões no servidor, backup central, sincronização multiusuário, envio automático por WhatsApp e geração de laudo PDF ainda dependem da próxima etapa de backend.

DADOS, BACKUP E DEMONSTRAÇÃO (menu Configuração > Dados e backup)
- Primeiro acesso: a base começa VAZIA. Não há mais dados fictícios carregados automaticamente.
- Backup: “Exportar backup” gera um arquivo .json com todos os dados (imóveis, vistorias, etapas, etiquetas, prazos e avisos). “Importar backup” restaura esse arquivo, substituindo os dados atuais.
- O sistema avisa na Visão geral quando não há backup ou quando o último tem 7 dias ou mais. Os dados continuam apenas no navegador: limpar o histórico/dados do site apaga tudo, por isso exporte backups com frequência.
- Cópia de segurança automática: antes de importar um backup, apagar tudo ou remover a demonstração, o sistema guarda uma cópia dos dados atuais. O botão “Restaurar cópia de segurança” desfaz a última dessas operações.
- Demonstração: “Carregar demonstração” (só com a base vazia) cria registros fictícios marcados como demonstração. “Remover demonstração” apaga somente esses registros e mantém o que você cadastrou.
- “Apagar todos os dados” remove imóveis, vistorias e avisos (exige digitar APAGAR). Etapas, etiquetas e prazos são mantidos.
- Se o armazenamento local estiver corrompido, os dados originais são preservados na chave vistoimobi_data_v1_corrupt_backup e o sistema abre vazio em vez de sobrescrevê-los.

IDENTIFICADORES INTERNOS (importante para o futuro backend)
- Imóveis têm ID próprio (campo id, ex.: IMV-2026-XXXXXXXX). As vistorias se ligam ao imóvel por propertyId; o nome do imóvel pode ser alterado sem perder vínculos. Os campos property/address/propertyType na vistoria são cópias para exibição.
- Etapas têm chave interna estável (campo key, ex.: tratativas, execucao, finalizado, flip, cancelada, juridico, manutencao). O nome exibido pode ser renomeado em “Etapas e prazos”; as regras do fluxo (encaminhar ao Jurídico/Manutenção, retorno, etapas finais, prazos) usam a chave. Etapas criadas pelo usuário recebem chave “custom-...”.
- Dados de versões anteriores são migrados automaticamente ao abrir (IDs gerados, etapas legadas convertidas).
- Formato do backup: { app: 'VistoImobi', schemaVersion: 2, exportedAt, data: {...} }.

EXPORTAÇÃO CSV
- Valores iniciados por = + - @ recebem um apóstrofo no início para evitar execução de fórmulas no Excel/Planilhas.

HISTÓRICO DE ETAPAS E TEMPO NA ETAPA
- Toda mudança de etapa (criação, Kanban, formulário, encaminhamento ao Jurídico/Manutenção, retorno ao fluxo) grava um registro: etapa, eixo, data/hora, origem e responsável. Aparece no cartão em “Histórico de etapas”.
- Vistorias antigas recebem um primeiro registro “aproximado” a partir da data de criação.
- “Tempo esperado na etapa” (antes “prazo padrão”): em Etapas e prazos, 0 = sem limite. Quando um cartão passa do tempo esperado, aparece o selo ETAPA EXCEDIDA, a contagem “N dias na etapa” e ele entra em “Atenção necessária” (Visão geral). Há filtro “Tempo na etapa excedido” no Kanban e nos Relatórios, e o CSV traz as colunas Entrou na etapa em, Dias na etapa e Tempo esperado na etapa.
- Etapas finais (Anúncio Flip e Cancelada) nunca são sinalizadas como excedidas.

DIÁLOGOS E VALIDAÇÕES
- Não há mais prompt()/confirm() do navegador: todos os avisos e confirmações usam um diálogo próprio (Esc cancela, foco preso no diálogo e devolvido ao fechar). “Apagar todos os dados” exige digitar APAGAR.
- Erros de formulário aparecem junto do campo, todos de uma vez, com o foco no primeiro: prazo/previsão anterior à visita, datas fora de 2000–2100, telefone (com DDD) ou e-mail inválido, orçamento fora do formato de reais (é normalizado para R$ 1.250,50), imóvel/etiqueta/etapa duplicados, código de contrato duplicado, tempo da etapa e prazos de notificação fora do intervalo, WhatsApp inválido.
- Ao editar um registro existente, só são validados os campos que a pessoa alterou; dados antigos (ex.: vistoria atrasada) continuam podendo ser salvos.

DESEMPENHO
- Só a página visível é redesenhada a cada ação; as demais são desenhadas ao serem abertas. Os contadores da barra lateral continuam sempre atualizados.
- A busca global e os campos de texto aguardam uma pausa na digitação (debounce). Esc limpa a busca global; apagar o texto remove o filtro sem tirar a pessoa da tela.

PWA, INSTALAÇÃO E PUBLICAÇÃO
- O app é instalável (ícones 192/512/maskable, favicon, ícone iOS) e funciona offline com os dados já salvos. Atalhos do app instalado: “Nova vistoria” e “Kanban” (?action=new-inspection e ?page=kanban).
- O service worker usa REDE PRIMEIRO (sempre busca a versão mais nova quando há internet) e cai para o cache quando offline. Quando uma nova versão assume o controle, o app avisa para recarregar.
- IMPORTANTE ao publicar: rode, dentro da pasta do projeto, antes de enviar os arquivos ao servidor:
      python3 tools/bump-version.py
  Ele calcula um hash do conteúdo e atualiza index.html (styles.css?v=HASH, app.js?v=HASH) e sw.js (nome do cache). Sem isso, o navegador pode continuar usando app.js/styles.css antigos guardados na memória durante um recarregamento na mesma aba. É idempotente: sem mudanças, nada é alterado.
- Arquivos: index.html, app.js, styles.css, sw.js, manifest.json, icons/ (PNG/SVG), tools/bump-version.py e este README.

RELATÓRIOS E INDICADORES
- A área de Relatórios apresenta as vistorias em uma planilha única, consolidando os três eixos.
- A ordenação inicial é A–Z por edifício e, em seguida, apartamento/unidade. Os cabeçalhos permitem ordenar edifício, unidade, contrato, imóvel, pessoas, prestador, tipo, módulo, etapa, data e prazo.
- Os filtros podem ser combinados por texto, módulo, etapa, situação, edifício, unidade, locatário, código de contrato, locador e prestador.
- O gráfico resume a quantidade de vistorias em cada módulo e acompanha os filtros ativos.
- A exportação da página de Relatórios gera CSV somente com os registros filtrados, incluindo campos jurídicos e de manutenção. O comando de exportação geral continua disponível para exportar todos os registros.

DADOS ESPECÍFICOS DOS EIXOS JURÍDICO E MANUTENÇÃO
- Ao encaminhar uma vistoria ao Jurídico, o formulário abre a seção de informações jurídicas. O tipo de fiador/garantia é obrigatório; nome do garantidor, contato do advogado, telefone/e-mail e observações podem ser registrados.
- Ao encaminhar uma vistoria à Manutenção, o formulário abre a seção de manutenção. A ocorrência, o serviço necessário e o prestador responsável são obrigatórios; contato, previsão, orçamento e observações são campos adicionais.
- A vistoria só é efetivamente encaminhada após salvar os dados obrigatórios do módulo. Cancelar o formulário cancela o encaminhamento, sem alterar o eixo original.
- Os dados adicionais ficam vinculados à vistoria e aparecem em resumo no cartão do Kanban, na planilha de Relatórios e no CSV exportado.
- Ao retornar do Jurídico ou da Manutenção ao fluxo normal, o histórico do encaminhamento é preservado e os dados específicos do módulo permanecem guardados na vistoria.

EXCLUSÃO DE ETAPAS E PRAZOS
- Em “Etapas e prazos”, “Remover prazo” deixa a etapa sem limite; “Excluir etapa” move as vistorias dela para outra etapa do mesmo eixo.
- Todas as etapas podem ser excluídas (o fluxo normal mantém ao menos uma). Sem Anúncio Flip, a etapa anterior passa a concluir a vistoria.
