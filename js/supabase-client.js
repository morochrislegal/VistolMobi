// VistoImobi — Cliente Supabase (UMD global)
// Cria o cliente com persistência de sessão, refresh automático e detecção de URL de auth.

(function () {
  'use strict';

  // Aguarda config e supabase global (carregado via vendor/supabase.min.js)
  function init() {
    const config = window.VistoImobiConfig;
    const Supabase = window.supabase; // UMD exporta como `supabase`

    if (!config?.supabaseUrl || !config?.supabasePublishableKey) {
      console.error('[VistoImobi] VistoImobiConfig não encontrado. Verifique js/config.js');
      return;
    }
    if (!Supabase?.createClient) {
      console.error('[VistoImobi] @supabase/supabase-js não carregado. Verifique vendor/supabase.min.js');
      return;
    }

    const client = Supabase.createClient(config.supabaseUrl, config.supabasePublishableKey, {
      auth: {
        persistSession: true,
        autoRefreshToken: true,
        detectSessionInUrl: true,
        storageKey: 'vistoimobi.auth', // chave distinta para não colidir com outros apps
        storage: window.localStorage
      }
    });

    window.vistoimobi = window.vistoimobi || {};
    window.vistoimobi.supabase = client;

    // Dispara evento para sinalizar que o cliente está pronto
    window.dispatchEvent(new CustomEvent('vistoimobi:supabase-ready', { detail: { client } }));
  }

  // Se config já existe, inicializa; senão espera o script config.js (defer garante ordem)
  if (window.VistoImobiConfig) {
    init();
  } else {
    window.addEventListener('vistoimobi:config-ready', init);
  }
})();