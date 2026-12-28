// VistoImobi — Camada de autenticação (Supabase Auth)
// Fornece: getSession, signIn, signOut, requestPasswordReset, updatePassword, onSessionChange

(function () {
  'use strict';

  let supabase = null;
  let sessionCache = null;
  const sessionChangeCallbacks = new Set();

  // Aguarda o cliente Supabase estar pronto
  function waitForClient() {
    return new Promise((resolve) => {
      if (window.vistoimobi?.supabase) {
        resolve(window.vistoimobi.supabase);
      } else {
        window.addEventListener('vistoimobi:supabase-ready', (e) => resolve(e.detail.client), { once: true });
      }
    });
  }

  /**
   * Busca a sessão atual e enriquece com profile, membership, role, organizationId.
   * @returns {Promise<{user, profile, membership, role, organizationId}|null>}
   */
  async function getSession() {
    if (!supabase) supabase = await waitForClient();

    const { data: { session } } = await supabase.auth.getSession();
    if (!session?.user) {
      sessionCache = null;
      return null;
    }

    const user = session.user;

    // Busca profile + membership + role + organizationId
    // Assume tabelas: profiles, memberships
    const { data: profile } = await supabase
      .from('profiles')
      .select('id, full_name, avatar_url, created_at')
      .eq('id', user.id)
      .single();

    const { data: membership } = await supabase
      .from('memberships')
      .select('id, role, status, organization_id, user_id')
      .eq('user_id', user.id)
      .eq('status', 'active')
      .maybeSingle();

    // Também verifica se existe uma membership pendente (não aprovada ainda)
    const { data: pendingMembership } = await supabase
      .from('memberships')
      .select('id, role, status, organization_id, user_id, created_at')
      .eq('user_id', user.id)
      .eq('status', 'pending')
      .maybeSingle();

    const enriched = {
      user,
      profile: profile ?? null,
      membership: membership ?? null,
      pendingMembership: pendingMembership ?? null,
      role: membership?.role ?? null,
      organizationId: membership?.organization_id ?? null
    };

    sessionCache = enriched;
    return enriched;
  }

  /**
   * Login com e-mail e senha.
   * @param {string} email
   * @param {string} password
   * @returns {Promise<{user, profile, membership, role, organizationId}>}
   */
  async function signIn(email, password) {
    if (!supabase) supabase = await waitForClient();

    const { data, error } = await supabase.auth.signInWithPassword({ email, password });
    if (error) {
      console.error('[VistoImobi] signInWithPassword falhou:', error);
      throw error;
    }

    // getSession fará o enriquecimento
    let session;
    try {
      session = await getSession();
    } catch (err) {
      console.error('[VistoImobi] getSession falhou após login:', err);
      throw err;
    }
    if (!session) throw new Error('Sessão não criada após login');
    return session;
  }

  // Organização VistoImobi (única organização do sistema)
  const VISTOIMORG_ID = '02a03bd1-8045-40a1-af06-b69065c26c15';

  /**
   * Cadastro de nova conta (sign-up).
   * Cria o usuário no Supabase Auth, um profile e uma membership com status
   * 'pending' na organização VistoImobi. O acesso só é liberado após um
   * administrador aprovar o cadastro na tela "Equipe e acessos".
   * @param {string} email
   * @param {string} password
   * @returns {Promise<{user, profile, membership, role, organizationId}|null>}
   */
  async function signUp(email, password) {
    if (!supabase) supabase = await waitForClient();
    const { data, error } = await supabase.auth.signUp({ email, password });
    if (error) throw error;
    const user = data.user;
    if (!user) throw new Error('Usuário não criado');

    // Cria o profile vinculado ao usuário (nome inicial = parte antes do @ do e-mail)
    const displayName = email.split('@')[0];
    const { error: profileError } = await supabase
      .from('profiles')
      .insert({ id: user.id, full_name: displayName });
    if (profileError) {
      console.error('[VistoImobi] signUp: falha ao criar profile:', profileError);
      throw profileError;
    }

    // Cria a membership com status 'pending' — aguarda aprovação do admin
    const { error: membershipError } = await supabase
      .from('memberships')
      .insert({
        user_id: user.id,
        organization_id: VISTOIMORG_ID,
        role: 'vistoriador',
        status: 'pending',
        invited_at: new Date().toISOString()
      });
    if (membershipError) {
      console.error('[VistoImobi] signUp: falha ao criar membership:', membershipError);
      throw membershipError;
    }

    // Se o projeto confirmar e-mails automaticamente, getSession enriquece;
    // caso contrário, o usuário precisa confirmar o e-mail antes de logar.
    const session = await getSession();
    return session;
  }

  /**
   * Logout.
   */
  async function signOut() {
    if (!supabase) supabase = await waitForClient();

    const { error } = await supabase.auth.signOut();
    if (error) throw error;

    sessionCache = null;
    notifySessionChange(null);
  }

  /**
   * Solicita e-mail de recuperação de senha.
   * @param {string} email
   */
  async function requestPasswordReset(email) {
    if (!supabase) supabase = await waitForClient();

    const { error } = await supabase.auth.resetPasswordForEmail(email, {
      redirectTo: window.location.origin + window.location.pathname + '?reset=true'
    });
    if (error) throw error;
  }

  /**
   * Atualiza a senha do usuário logado (após recovery).
   * @param {string} newPassword
   */
  async function updatePassword(newPassword) {
    if (!supabase) supabase = await waitForClient();

    const { error } = await supabase.auth.updateUser({ password: newPassword });
    if (error) throw error;
  }

  /**
   * Registra callback para mudanças de sessão.
   * Dispara em: sign-in, sign-out, token refresh, password recovery.
   * @param {(session: {user, profile, membership, role, organizationId}|null) => void} callback
   * @returns {() => void} Função para remover o listener
   */
  function onSessionChange(callback) {
    sessionChangeCallbacks.add(callback);
    return () => sessionChangeCallbacks.delete(callback);
  }

  function notifySessionChange(session) {
    sessionChangeCallbacks.forEach((cb) => {
      try { cb(session); } catch (e) { console.error('[VistoImobi] onSessionChange callback error:', e); }
    });
  }

  // Escuta eventos de auth do Supabase
  async function setupAuthListener() {
    if (!supabase) supabase = await waitForClient();

    supabase.auth.onAuthStateChange(async (event, session) => {
      // Eventos: INITIAL_SESSION, SIGNED_IN, SIGNED_OUT, TOKEN_REFRESHED, USER_UPDATED, PASSWORD_RECOVERY
      if (event === 'SIGNED_OUT') {
        sessionCache = null;
        notifySessionChange(null);
        return;
      }

      if (session?.user) {
        const enriched = await getSession();
        notifySessionChange(enriched);
      } else {
        sessionCache = null;
        notifySessionChange(null);
      }
    });
  }

  // Inicialização
  waitForClient().then((client) => {
    supabase = client;
    setupAuthListener();
    // Sessão inicial
    getSession().then((s) => notifySessionChange(s));
  });

  // Expõe no namespace
  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.auth = {
    getSession,
    signIn,
    signUp,
    signOut,
    requestPasswordReset,
    updatePassword,
    onSessionChange,
    // Cache interno para uso síncrono em permissions.js
    get _cachedSession() { return sessionCache; }
  };
})();