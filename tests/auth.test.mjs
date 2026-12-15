// VistoImobi — Testes de autenticação e permissões (sem rede)
// Executa com: node --test tests/auth.test.mjs

import { describe, it, before, after } from 'node:test';
import assert from 'node:assert';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = resolve(fileURLToPath(import.meta.url), '..');
const projectRoot = resolve(__dirname, '..');

// Carrega os módulos como scripts clássicos em um contexto vm simulado
function createWindow() {
  const win = {
    localStorage: {
      _store: {},
      getItem(key) { return this._store[key] ?? null; },
      setItem(key, val) { this._store[key] = String(val); },
      removeItem(key) { delete this._store[key]; },
      clear() { this._store = {}; }
    },
    dispatchEvent: () => true,
    addEventListener: () => {},
    removeEventListener: () => {},
    CustomEvent: class CustomEvent {
      constructor(type, detail) { this.type = type; this.detail = detail; }
    },
    location: { origin: 'http://localhost', pathname: '/', href: 'http://localhost/' },
    VistoImobiConfig: {
      supabaseUrl: 'https://iwmccutxypxnfmjvhyoa.supabase.co',
      supabasePublishableKey: 'sb_publishable_test'
    },
    supabase: {
      createClient: () => ({
        auth: {
          getSession: async () => ({ data: { session: null }, error: null }),
          signInWithPassword: async () => ({ data: { user: null, session: null }, error: { message: 'Not implemented' } }),
          signOut: async () => ({ error: null }),
          resetPasswordForEmail: async () => ({ error: null }),
          updateUser: async () => ({ error: null }),
          onAuthStateChange: (cb) => {
            // Simula INITIAL_SESSION
            setTimeout(() => cb('INITIAL_SESSION', null), 0);
            return { data: { subscription: { unsubscribe: () => {} } } };
          }
        },
        from: () => ({
          select: () => ({
            eq: () => ({
              eq: () => ({
                maybeSingle: async () => ({ data: null, error: null }),
                single: async () => ({ data: null, error: null })
              })
            })
          })
        })
      })
    }
  };
  win.window = win;
  return win;
}

// Avalia um script no contexto do window simulado
function evalScript(win, code) {
  const fn = new Function('window', 'document', 'localStorage', 'CustomEvent', code);
  fn(win, win, win.localStorage, win.CustomEvent);
}

describe('VistoImobi Auth & Permissions', () => {
  let window;
  let vistoimobi;

  before(() => {
    window = createWindow();

    // Carrega errors.js
    const errorsCode = readFileSync(resolve(projectRoot, 'js/errors.js'), 'utf-8');
    evalScript(window, errorsCode);

    // Carrega permissions.js
    const permissionsCode = readFileSync(resolve(projectRoot, 'js/permissions.js'), 'utf-8');
    evalScript(window, permissionsCode);

    // Carrega auth.js (precisa do supabase-client primeiro)
    const supabaseClientCode = readFileSync(resolve(projectRoot, 'js/supabase-client.js'), 'utf-8');
    evalScript(window, supabaseClientCode);

    const authCode = readFileSync(resolve(projectRoot, 'js/auth.js'), 'utf-8');
    evalScript(window, authCode);

    vistoimobi = window.vistoimobi;
  });

  describe('errors.toUserMessage', () => {
    it('deve retornar mensagem para 401/sessão expirada', () => {
      const msg = vistoimobi.errors.toUserMessage({ status: 401 });
      assert.match(msg, /sessão expirou/i);
    });

    it('deve retornar mensagem para 403/sem permissão', () => {
      const msg = vistoimobi.errors.toUserMessage({ status: 403 });
      assert.match(msg, /não tem permissão/i);
    });

    it('deve retornar mensagem para credenciais inválidas', () => {
      const msg = vistoimobi.errors.toUserMessage({ code: 'INVALID_CREDENTIALS' });
      assert.match(msg, /e-mail ou senha incorretos/i);
    });

    it('deve retornar mensagem para erro de rede', () => {
      const msg = vistoimobi.errors.toUserMessage(new TypeError('Failed to fetch'));
      assert.match(msg, /sem conexão/i);
    });

    it('deve retornar fallback genérico para erro desconhecido', () => {
      const msg = vistoimobi.errors.toUserMessage(new Error('Unknown error'));
      assert.match(msg, /não foi possível completar/i);
    });

    it('não deve vazar detalhes técnicos', () => {
      const msg = vistoimobi.errors.toUserMessage({ status: 401, hint: 'secret', code: 'JWT_EXPIRED', message: 'Internal: token xyz' });
      assert.ok(!msg.includes('secret'));
      assert.ok(!msg.includes('JWT_EXPIRED'));
      assert.ok(!msg.includes('token xyz'));
      assert.ok(!msg.includes('Internal'));
    });
  });

  describe('permissions.can', () => {
    function setSession(session) {
      // Define a property on the auth object to override the getter
      Object.defineProperty(window.vistoimobi.auth, '_cachedSession', {
        value: session,
        writable: true,
        configurable: true
      });
    }

    it('deve negar tudo sem sessão', () => {
      setSession(null);
      assert.strictEqual(vistoimobi.permissions.can('manage_team'), false);
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), false);
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', { assignedTo: 'user-1' }), false);
    });

    it('deve negar tudo com membership inativa', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Test' },
        membership: { role: 'admin', status: 'inactive', organization_id: 'org-1' },
        role: 'admin',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('manage_team'), false);
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), false);
    });

    it('admin: deve permitir todas as ações', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Admin' },
        membership: { role: 'admin', status: 'active', organization_id: 'org-1' },
        role: 'admin',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('manage_team'), true);
      assert.strictEqual(vistoimobi.permissions.can('manage_settings'), true);
      assert.strictEqual(vistoimobi.permissions.can('manage_properties'), true);
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), true);
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', { assignedTo: 'other-user' }), true);
      assert.strictEqual(vistoimobi.permissions.can('review_inspection'), true);
      assert.strictEqual(vistoimobi.permissions.can('export_data'), true);
    });

    it('vistoriador: deve permitir create_inspection', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Vistoriador' },
        membership: { role: 'vistoriador', status: 'active', organization_id: 'org-1' },
        role: 'vistoriador',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), true);
    });

    it('vistoriador: deve permitir edit_inspection apenas se assignedTo === userId', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Vistoriador' },
        membership: { role: 'vistoriador', status: 'active', organization_id: 'org-1' },
        role: 'vistoriador',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', { assignedTo: 'user-1' }), true);
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', { assignedTo: 'user-2' }), false);
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', {}), false);
    });

    it('vistoriador: deve negar review_inspection e ações admin', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Vistoriador' },
        membership: { role: 'vistoriador', status: 'active', organization_id: 'org-1' },
        role: 'vistoriador',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('review_inspection'), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_team'), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_settings'), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_properties'), false);
      assert.strictEqual(vistoimobi.permissions.can('export_data'), false);
    });

    it('revisor: deve permitir apenas review_inspection', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Revisor' },
        membership: { role: 'revisor', status: 'active', organization_id: 'org-1' },
        role: 'revisor',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('review_inspection'), true);
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), false);
      assert.strictEqual(vistoimobi.permissions.can('edit_inspection', { assignedTo: 'user-1' }), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_team'), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_settings'), false);
      assert.strictEqual(vistoimobi.permissions.can('manage_properties'), false);
      assert.strictEqual(vistoimobi.permissions.can('export_data'), false);
    });

    it('role desconhecida: deve negar tudo', () => {
      setSession({
        user: { id: 'user-1' },
        profile: { full_name: 'Unknown' },
        membership: { role: 'unknown', status: 'active', organization_id: 'org-1' },
        role: 'unknown',
        organizationId: 'org-1'
      });
      assert.strictEqual(vistoimobi.permissions.can('create_inspection'), false);
    });
  });

  describe('Interfaces expostas', () => {
    it('deve expor window.VistoImobiConfig', () => {
      assert.ok(window.VistoImobiConfig);
      assert.strictEqual(window.VistoImobiConfig.supabaseUrl, 'https://iwmccutxypxnfmjvhyoa.supabase.co');
      assert.strictEqual(window.VistoImobiConfig.supabasePublishableKey, 'sb_publishable_test');
    });

    it('deve expor window.vistoimobi.supabase', () => {
      assert.ok(vistoimobi.supabase);
    });

    it('deve expor window.vistoimobi.auth com métodos necessários', () => {
      assert.ok(vistoimobi.auth);
      assert.strictEqual(typeof vistoimobi.auth.getSession, 'function');
      assert.strictEqual(typeof vistoimobi.auth.signIn, 'function');
      assert.strictEqual(typeof vistoimobi.auth.signOut, 'function');
      assert.strictEqual(typeof vistoimobi.auth.requestPasswordReset, 'function');
      assert.strictEqual(typeof vistoimobi.auth.updatePassword, 'function');
      assert.strictEqual(typeof vistoimobi.auth.onSessionChange, 'function');
    });

    it('deve expor window.vistoimobi.permissions.can', () => {
      assert.ok(vistoimobi.permissions);
      assert.strictEqual(typeof vistoimobi.permissions.can, 'function');
    });

    it('deve expor window.vistoimobi.errors.toUserMessage', () => {
      assert.ok(vistoimobi.errors);
      assert.strictEqual(typeof vistoimobi.errors.toUserMessage, 'function');
    });
  });
});