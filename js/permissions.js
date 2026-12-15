// VistoImobi — Sistema de permissões baseado em role e membership
// Regras derivadas da sessão; o banco (RLS) continua sendo a autoridade final.

(function () {
  'use strict';

  const ACTIONS = [
    'manage_team',
    'manage_settings',
    'manage_properties',
    'create_inspection',
    'edit_inspection',
    'review_inspection',
    'export_data'
  ];

  /**
   * Verifica se o usuário tem permissão para uma ação.
   * @param {string} action - Uma das ações em ACTIONS
   * @param {Object} [context] - Contexto adicional (ex.: { assignedTo: 'user-id' })
   * @returns {boolean}
   */
  function can(action, context = {}) {
    const session = window.vistoimobi?.auth?.getSession?.();
    // getSession é assíncrona; para uso síncrono em UI, esperamos que o cache já exista
    // Em código assíncrono, use: const session = await window.vistoimobi.auth.getSession()
    // Aqui fazemos uma verificação síncrona best-effort baseada no último estado conhecido
    const cached = window.vistoimobi?.auth?._cachedSession;
    const current = cached ?? session; // session pode ser Promise

    // Se não há sessão resolvida, nega
    if (!current || typeof current.then === 'function') {
      return false;
    }

    const { role, membership } = current;

    // Sem membership ativa = nenhuma permissão
    if (!membership || membership.status !== 'active') {
      return false;
    }

    const userId = current.user?.id;
    const assignedTo = context?.assignedTo;

    switch (role) {
      case 'admin':
        // Admin pode tudo dentro da sua organização
        return ACTIONS.includes(action);

      case 'vistoriador':
        switch (action) {
          case 'create_inspection':
            return true;
          case 'edit_inspection':
            // Só pode editar se for o responsável (assignedTo === userId)
            return assignedTo === userId;
          case 'review_inspection':
            return false;
          default:
            return false;
        }

      case 'revisor':
        return action === 'review_inspection';

      default:
        return false;
    }
  }

  // Expõe no namespace
  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.permissions = { can, ACTIONS };
})();