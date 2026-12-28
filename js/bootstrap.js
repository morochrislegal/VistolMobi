// VistoImobi — Bootstrap de autenticação e entrada no app (script clássico, após app.js)

(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  const ROLE_LABELS = { admin: 'Administrador', vistoriador: 'Vistoriador', revisor: 'Revisor' };
  const forms = () => [$('authLogin'), $('authSignUp'), $('authReset'), $('authUpdatePassword'), $('noMembershipView')];

  let enteredKey = null; // usuário+org já carregados, evita loadState/renderAll duplicados
  let recovering = false;
  let unsubscribe = null;

  const toUserMessage = (err) =>
    window.vistoimobi?.errors?.toUserMessage?.(err) || 'Não foi possível completar a operação. Tente novamente.';

  function showOnly(el) {
    forms().forEach((form) => { if (form) form.hidden = form !== el; });
  }

  function showMessage(el, message) {
    if (!el) return;
    el.textContent = message || '';
    el.hidden = !message;
  }

  function clearMessages() {
    ['authError', 'resetError', 'resetSuccess', 'updateError'].forEach((id) => showMessage($(id), ''));
  }

  function showLogin() {
    document.body.classList.add('auth-showing');
    if ($('authView')) $('authView').hidden = false;
    clearMessages();
    showOnly($('authLogin'));
    if ($('authTitle')) $('authTitle').textContent = 'Entrar';
    if ($('authSubtitle')) $('authSubtitle').textContent = 'Acesse sua conta para continuar';
  }

  function showSignUp() {
    document.body.classList.add('auth-showing');
    if ($('authView')) $('authView').hidden = false;
    clearMessages();
    showOnly($('authSignUp'));
    if ($('authTitle')) $('authTitle').textContent = 'Criar conta';
    if ($('authSubtitle')) $('authSubtitle').textContent = 'Cadastre-se para começar a usar o VistoImobi';
  }

  function showReset() {
    document.body.classList.add('auth-showing');
    if ($('authView')) $('authView').hidden = false;
    clearMessages();
    showOnly($('authReset'));
    if ($('authTitle')) $('authTitle').textContent = 'Esqueceu a senha?';
    if ($('authSubtitle')) $('authSubtitle').textContent = 'Informe seu e-mail para receber o link de recuperação';
  }

  function showUpdatePassword() {
    document.body.classList.add('auth-showing');
    if ($('authView')) $('authView').hidden = false;
    clearMessages();
    showOnly($('authUpdatePassword'));
    if ($('authTitle')) $('authTitle').textContent = 'Nova senha';
    if ($('authSubtitle')) $('authSubtitle').textContent = 'Defina sua nova senha';
  }

  function setLoading(button, loading) {
    if (!button) return;
    button.disabled = loading;
    const text = button.querySelector('.button-text');
    const spinner = button.querySelector('.button-loading');
    if (text) text.hidden = loading;
    if (spinner) spinner.hidden = !loading;
  }

  function clearSensitiveFields() {
    ['authPassword', 'newPassword', 'confirmPassword'].forEach((id) => {
      const input = $(id);
      if (input) {
        input.value = '';
        input.type = 'password';
      }
    });
    document.querySelectorAll('.password-toggle').forEach((button) => button.setAttribute('aria-pressed', 'false'));
  }

  function initials(session) {
    const name = session.profile?.full_name?.trim();
    if (name) {
      return name.split(/\s+/).slice(0, 2).map((part) => part[0]).join('').toUpperCase();
    }
    return (session.user.email || '?').slice(0, 2).toUpperCase();
  }

  async function updateHeader(session) {
    if ($('userAvatar')) $('userAvatar').textContent = initials(session);
    if ($('userName')) $('userName').textContent = session.profile?.full_name || session.user.email || '';
    if ($('userRole')) $('userRole').textContent = ROLE_LABELS[session.role] || session.role || '';
    const orgEl = $('userOrg');
    if (orgEl && session.organizationId) {
      // Nome da organização não vem na sessão enriquecida; busca única e opcional
      try {
        const { data } = await window.vistoimobi.supabase
          .from('organizations').select('name').eq('id', session.organizationId).maybeSingle();
        if (data?.name) orgEl.textContent = data.name;
      } catch (_) { /* cabeçalho sem org não impede o uso */ }
    }
  }

  async function enterApp(session) {
    const key = session.user.id + ':' + session.organizationId;
    if (enteredKey === key) { updateHeader(session); return; }
    enteredKey = key;
    try {
      state = await window.vistoimobi.data.loadState(); // `state` e `renderAll` vêm do app.js (escopo global)
      renderAll();
      document.body.classList.remove('auth-showing');
      if ($('authView')) $('authView').hidden = true;
      updateHeader(session);
      if (!unsubscribe && typeof window.vistoimobi.data.subscribe === 'function') {
        try {
          unsubscribe = window.vistoimobi.data.subscribe((newState) => {
            state = newState;
            renderAll();
          }) || null;
        } catch (_) { unsubscribe = null; } // realtime é opcional
      }
    } catch (err) {
      console.error('[VistoImobi] enterApp falhou:', err);
      enteredKey = null;
      showLogin();
      showMessage($('authError'), toUserMessage(err));
    }
  }

  async function applySession(session) {
    if (!session?.user) {
      enteredKey = null;
      showLogin();
      return;
    }
    if (!session.organizationId) {
      document.body.classList.add('auth-showing');
      if ($('authView')) $('authView').hidden = false;
      clearMessages();
      showOnly($('noMembershipView'));
      return;
    }
    await enterApp(session);
  }

  async function refreshSessionState() {
    const auth = window.vistoimobi?.auth;
    if (!auth) return;
    enteredKey = null;
    await applySession(await auth.getSession());
  }

  async function logout() {
    recovering = false;
    enteredKey = null;
    if (unsubscribe) {
      try { unsubscribe(); } catch (_) { /* canal já morto */ }
      unsubscribe = null;
    }
    try { await window.vistoimobi.auth.signOut(); } catch (_) { /* UI volta ao login mesmo assim */ }
    clearSensitiveFields();
    if ($('authEmail')) $('authEmail').value = '';
    if ($('resetEmail')) $('resetEmail').value = '';
    showLogin();
  }

  function bindForms() {
    $('loginForm')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const email = $('authEmail').value.trim();
      const password = $('authPassword').value;
      clearMessages();
      if (!email || !password) {
        showMessage($('authError'), 'Informe e-mail e senha.');
        return;
      }
      setLoading($('authSubmit'), true);
      try {
        const session = await window.vistoimobi.auth.signIn(email, password);
        showMessage($('authError'), '');
        if ($('authPassword')) $('authPassword').value = '';
        await applySession(session);
      } catch (err) {
        console.error('[VistoImobi] login falhou:', err);
        showMessage($('authError'), toUserMessage(err));
      } finally {
        setLoading($('authSubmit'), false);
      }
    });

    $('forgotPasswordLink')?.addEventListener('click', (event) => {
      event.preventDefault();
      clearMessages();
      if ($('resetEmail') && $('authEmail')) $('resetEmail').value = $('authEmail').value.trim();
      showReset();
    });

    $('signUpLink')?.addEventListener('click', (event) => {
      event.preventDefault();
      clearMessages();
      showSignUp();
    });

    $('signUpBackToLoginLink')?.addEventListener('click', (event) => {
      event.preventDefault();
      showLogin();
    });

    $('backToLoginLink')?.addEventListener('click', (event) => {
      event.preventDefault();
      showLogin();
    });

    $('resetRequestForm')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const email = $('resetEmail').value.trim();
      clearMessages();
      if (!email) {
        showMessage($('resetError'), 'Informe seu e-mail.');
        return;
      }
      setLoading($('resetSubmit'), true);
      try {
        await window.vistoimobi.auth.requestPasswordReset(email);
        showMessage($('resetSuccess'), 'Se o e-mail estiver cadastrado, você receberá o link de recuperação.');
      } catch (err) {
        showMessage($('resetError'), toUserMessage(err));
      } finally {
        setLoading($('resetSubmit'), false);
      }
    });

    $('signUpForm')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const email = $('signUpEmail')?.value.trim();
      const password = $('signUpPassword')?.value;
      const confirmPassword = $('signUpConfirmPassword')?.value;
      clearMessages();
      if (!email || !password) {
        showMessage($('signUpError'), 'Informe e-mail e senha.');
        return;
      }
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) {
        showMessage($('signUpError'), 'E-mail inválido. Informe um endereço de e-mail válido.');
        return;
      }
      if (password.length < 6) {
        showMessage($('signUpError'), 'A senha deve ter pelo menos 6 caracteres.');
        return;
      }
      if (password !== confirmPassword) {
        showMessage($('signUpError'), 'As senhas não coincidem.');
        return;
      }
      setLoading($('signUpSubmit'), true);
      try {
        const session = await window.vistoimobi.auth.signUp(email, password);
        showMessage($('signUpSuccess'), 'Conta criada com sucesso!');
        if ($('signUpPassword')) $('signUpPassword').value = '';
        if ($('signUpConfirmPassword')) $('signUpConfirmPassword').value = '';
        if (session) {
          showMessage($('signUpSuccess'), '');
          await applySession(session);
        } else {
          showMessage($('signUpSuccess'), 'Conta criada. Confirme seu e-mail para entrar.');
        }
      } catch (err) {
        showMessage($('signUpError'), toUserMessage(err));
      } finally {
        setLoading($('signUpSubmit'), false);
      }
    });

    $('updatePasswordForm')?.addEventListener('submit', async (event) => {
      event.preventDefault();
      const password = $('newPassword').value;
      clearMessages();
      if (password.length < 6) {
        showMessage($('updateError'), 'A senha deve ter pelo menos 6 caracteres.');
        return;
      }
      if (password !== $('confirmPassword').value) {
        showMessage($('updateError'), 'As senhas não coincidem.');
        return;
      }
      setLoading($('updateSubmit'), true);
      try {
        await window.vistoimobi.auth.updatePassword(password);
        recovering = false;
        clearSensitiveFields();
        await logout();
        showToast('Senha atualizada com sucesso. Faça login com a nova senha.');
      } catch (err) {
        showMessage($('updateError'), toUserMessage(err));
      } finally {
        setLoading($('updateSubmit'), false);
      }
    });

    $('logoutButton')?.addEventListener('click', logout);
    $('logoutNoMembership')?.addEventListener('click', logout);

    document.querySelectorAll('.password-toggle').forEach((button) => {
      button.addEventListener('click', () => {
        const input = button.closest('.password-field')?.querySelector('input');
        if (!input) return;
        const show = input.type === 'password';
        input.type = show ? 'text' : 'password';
        button.setAttribute('aria-pressed', String(show));
      });
    });
  }

  function waitForAuth(timeoutMs = 8000) {
    return new Promise((resolve, reject) => {
      const ready = () => window.vistoimobi?.auth && window.vistoimobi?.supabase;
      if (ready()) { resolve(); return; }
      const check = () => { if (ready()) { cleanup(); resolve(); } };
      const poll = setInterval(check, 100);
      const timer = setTimeout(() => { cleanup(); reject(new Error('timeout')); }, timeoutMs);
      function cleanup() {
        clearInterval(poll);
        clearTimeout(timer);
        window.removeEventListener('vistoimobi:supabase-ready', check);
      }
      window.addEventListener('vistoimobi:supabase-ready', check);
    });
  }

  async function init() {
    showLogin(); // esconde o app até a sessão ser conhecida
    bindForms();
    try {
      await waitForAuth();
      const { auth, supabase } = window.vistoimobi;
      // Evento de recuperação não chega pelo onSessionChange (só entrega a sessão)
      supabase.auth.onAuthStateChange((event) => {
        if (event === 'PASSWORD_RECOVERY') {
          recovering = true;
          document.body.classList.add('auth-showing');
          if ($('authView')) $('authView').hidden = false;
          clearMessages();
          showUpdatePassword();
        }
      });
      auth.onSessionChange((session) => {
        if (recovering) return;
        applySession(session).catch((err) => {
          showLogin();
          showMessage($('authError'), toUserMessage(err));
        });
      });
      await applySession(await auth.getSession());
    } catch (err) {
      showLogin();
      showMessage($('authError'), toUserMessage(err));
    }
  }

  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.bootstrap = { refresh: refreshSessionState };

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
