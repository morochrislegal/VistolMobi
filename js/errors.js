// VistoImobi — Utilitários de erro (mensagens seguras para o usuário)

(function () {
  'use strict';

  /**
   * Converte um erro do Supabase/PostgREST/Auth em mensagem amigável em PT-BR.
   * Não vaza detalhes internos (stack, codes, hints).
   * @param {Error|Object|any} error
   * @returns {string}
   */
  function toUserMessage(error) {
    if (!error) return 'Ocorreu um erro inesperado.';

    // AuthApiError / PostgrestError costumam ter .status, .code, .message
    const status = error?.status ?? error?.response?.status;
    const code = error?.code;
    const message = error?.message ?? String(error);

    // 401 — Não autenticado / sessão expirada
    if (status === 401 || code === 'AUTH_SESSION_MISSING' || code === 'JWT_EXPIRED') {
      return 'Sua sessão expirou. Faça login novamente.';
    }

    // 403 — Proibido (RLS, role, organização)
    if (status === 403 || code === 'INSUFFICIENT_PRIVILEGES' || message?.includes('row-level security')) {
      return 'Você não tem permissão para esta ação.';
    }

    // Credenciais inválidas (login)
    if (
      code === 'INVALID_CREDENTIALS' ||
      code === 'INVALID_LOGIN_CREDENTIALS' ||
      message?.includes('Invalid login credentials') ||
      message?.includes('invalid_credentials')
    ) {
      return 'E-mail ou senha incorretos.';
    }

    // E-mail não confirmado
    if (code === 'EMAIL_NOT_CONFIRMED' || message?.includes('Email not confirmed')) {
      return 'Confirme seu e-mail antes de acessar.';
    }

    // E-mail inválido (signup)
    if (code === 'email_address_invalid' || message?.includes('email_address_invalid')) {
      return 'E-mail inválido. Informe um endereço de e-mail válido.';
    }

    // Rate limit de envio de e-mail (signup)
    if (code === 'over_email_send_rate_limit' || message?.includes('over_email_send_rate_limit')) {
      return 'Muitas tentativas de cadastro por e-mail. Aguarde alguns minutos e tente novamente.';
    }

    // Usuário já existe (signup)
    if (code === 'USER_ALREADY_EXISTS' || message?.includes('User already registered')) {
      return 'Este e-mail já está cadastrado.';
    }

    // Senha fraca
    if (code === 'WEAK_PASSWORD' || message?.includes('Password should be at least')) {
      return 'A senha deve ter pelo menos 6 caracteres.';
    }

    // Erro de rede / fetch falhou
    if (
      error instanceof TypeError && message.includes('fetch') ||
      code === 'NETWORK_ERROR' ||
      message?.includes('Failed to fetch') ||
      message?.includes('NetworkError')
    ) {
      return 'Sem conexão. Verifique sua internet e tente novamente.';
    }

    // Timeout
    if (code === 'TIMEOUT' || message?.includes('timeout')) {
      return 'A requisição demorou demais. Tente novamente.';
    }

    // Fallback genérico — não expõe detalhes técnicos
    return 'Não foi possível completar a operação. Tente novamente.';
  }

  // Expõe no namespace vistoimobi
  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.errors = { toUserMessage };
})();