(function () {
  'use strict';

  // ============================================================
  // SUPABASE CLIENT & SESSION HELPERS
  // ============================================================
  let supabaseClient = null;
  let loadPromise = null;
  let stateCache = null;

  const BACKUP_KEY = 'vistoimobi_backup_v1';

  async function getClient() {
    if (supabaseClient) return supabaseClient;

    // Usa o cliente já criado pelo supabase-client.js, se disponível
    if (window.vistoimobi?.supabase) {
      supabaseClient = window.vistoimobi.supabase;
      return supabaseClient;
    }

    const { createClient } = window.supabase;
    const config = window.VistoImobiConfig;
    if (!config?.supabaseUrl || !config?.supabasePublishableKey) {
      throw new Error('Supabase config não encontrado. Verifique js/config.js');
    }
    supabaseClient = createClient(config.supabaseUrl, config.supabasePublishableKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    });
    return supabaseClient;
  }

  async function getSession() {
    const auth = window.vistoimobi?.auth;
    if (!auth) throw new Error('Módulo auth não carregado');
    return auth.getSession();
  }

  // ============================================================
  // LOAD STATE FROM SUPABASE
  // ============================================================
  /**
   * Carrega todo o estado da organização atual do Supabase.
   * @returns {Promise<Object>} Estado completo mapeado para o formato do frontend.
   */
  async function loadState() {
    if (stateCache) return stateCache;
    if (loadPromise) return loadPromise;

    loadPromise = (async () => {
      const client = await getClient();
      const session = await getSession();
      if (!session?.organizationId) throw new Error('Sessão inválida: organizationId ausente');

      const orgId = session.organizationId;

      // Parallel fetch all tables
      const [
        propertiesRes,
        stagesRes,
        tagsRes,
        inspectionsRes,
        inspectionTagsRes,
        inspectionRoomsRes,
        inspectionItemsRes,
        stageHistoryRes,
        routeHistoryRes,
        notificationConfigRes,
        archivedEntriesRes
      ] = await Promise.all([
        client.from('properties').select('*').eq('organization_id', orgId),
        client.from('stages').select('*').eq('organization_id', orgId),
        client.from('tags').select('*').eq('organization_id', orgId),
        client.from('inspections').select('*').eq('organization_id', orgId),
        client.from('inspection_tags').select('*').eq('organization_id', orgId),
        client.from('inspection_rooms').select('*').eq('organization_id', orgId),
        client.from('inspection_items').select('*').eq('organization_id', orgId),
        client.from('inspection_stage_history').select('*').eq('organization_id', orgId),
        client.from('inspection_route_history').select('*').eq('organization_id', orgId),
        client.from('notification_configs').select('*').eq('organization_id', orgId).maybeSingle(),
        client.from('archived_entries').select('*').eq('organization_id', orgId)
      ]);

      // Check for errors
      const results = [
        propertiesRes, stagesRes, tagsRes, inspectionsRes, inspectionTagsRes,
        inspectionRoomsRes, inspectionItemsRes, stageHistoryRes, routeHistoryRes,
        notificationConfigRes, archivedEntriesRes
      ];
      for (const res of results) {
        if (res.error) {
          throw new Error(`Falha ao carregar dados: ${res.error.message}`);
        }
      }

      const rows = {
        properties: propertiesRes.data || [],
        stages: stagesRes.data || [],
        tags: tagsRes.data || [],
        inspections: inspectionsRes.data || [],
        inspection_tags: inspectionTagsRes.data || [],
        inspection_rooms: inspectionRoomsRes.data || [],
        inspection_items: inspectionItemsRes.data || [],
        inspection_stage_history: stageHistoryRes.data || [],
        inspection_route_history: routeHistoryRes.data || [],
        notification_configs: notificationConfigRes.data ? [notificationConfigRes.data] : [],
        archived_entries: archivedEntriesRes.data || []
      };

      const state = window.vistoimobi.mapping.mapRowsToState(rows, session);
      stateCache = state;
      return state;
    })();

    try {
      return await loadPromise;
    } finally {
      loadPromise = null;
    }
  }

  // ============================================================
  // SAVE STATE TO SUPABASE (with optimistic concurrency)
  // ============================================================
  /**
   * Salva o estado atual no Supabase com controle de concorrência otimista.
   * @param {Object} state - Estado completo do frontend
   * @param {Object} session - Sessão do usuário autenticado
   * @returns {Promise<{success: boolean, message?: string, conflicts?: Array}>}
   */
  async function saveState(state, session) {
    const client = await getClient();
    const orgId = session.organizationId;
    const userId = session.user.id;

    // Map state to rows
    const rows = window.vistoimobi.mapping.mapStateToRows(state, session);

    const isAdmin = session.role === 'admin';

    // Lock otimista: só atualiza se a versão no banco for a que o cliente leu.
    async function upsertVersioned(table, dataRows, stateItems) {
      const saved = [];
      for (const row of dataRows) {
        const expected = Number(row.version || 1);
        const payload = { ...row, version: expected + 1, updated_at: new Date().toISOString() };
        const { data, error } = await client
          .from(table)
          .update(payload)
          .eq('organization_id', orgId)
          .eq('id', row.id)
          .eq('version', expected)
          .select();
        if (error) return { data: null, error };
        if (data && data.length) { saved.push(data[0]); continue; }
        const { data: inserted, error: insertError } = await client.from(table).insert(payload).select();
        if (insertError) {
          if (insertError.code === '23505') return { data: null, error: { code: '23505', message: 'Registro alterado por outra pessoa.' } };
          return { data: null, error: insertError };
        }
        saved.push(...(inserted || []));
      }
      // Devolve a versão gravada ao estado local, senão o próximo salvamento conflita.
      saved.forEach(row => {
        const item = stateItems.find(entry => entry.uuid === row.id || entry.id === row.id);
        if (item) item.version = row.version;
      });
      return { data: saved, error: null };
    }

    // Ambientes e itens não têm coluna version: upsert simples, sem inventar colunas.
    async function upsertPlain(table, dataRows) {
      if (!dataRows.length) return { data: [], error: null };
      const { data, error } = await client
        .from(table)
        .upsert(dataRows.map(r => ({ ...r, updated_at: new Date().toISOString() })), { onConflict: 'organization_id,id' })
        .select();
      return { data: data || [], error };
    }

    // Remove linhas que deixaram de existir no estado (apagar dados, restaurar cópia).
    async function deleteAbsent(table, dataRows) {
      const ids = dataRows.map(r => r.id);
      let query = client.from(table).select('id').eq('organization_id', orgId);
      query = ids.length ? query.not('id', 'in', `(${ids.join(',')})`) : query.not('id', 'is', null);
      const { error } = await query.delete();
      return error;
    }

    // Histórico é append-only: insere apenas o que ainda não existe no banco.
    async function insertNewHistory(table, historyRows) {
      if (!historyRows.length) return null;
      const { data: existing, error: selectError } = await client.from(table).select('id').eq('organization_id', orgId);
      if (selectError) return selectError;
      const known = new Set((existing || []).map(r => r.id));
      const fresh = historyRows.filter(r => !known.has(r.id));
      if (!fresh.length) return null;
      const { error } = await client.from(table).insert(fresh);
      return error;
    }

    // ---- Properties (parent) ----
    // Use upsert on organization_id, id (UUID)
    const propRes = await upsertVersioned('properties', rows.properties, state.properties);
    if (propRes.error) return { success: false, conflict: propRes.error.code === '23505', message: `Erro ao salvar imóveis: ${propRes.error.message}` };

    // Build updated UUID map for properties (in case new rows got generated UUIDs)
    // Note: The mapping function already assigns UUIDs for new rows via deterministicUuid
    // or null (letting DB generate). We need to sync back if DB generated.
    // For simplicity, we rely on deterministicUuid for new rows.

    // ---- Stages (parent) ----
    const stageRes = await upsertVersioned('stages', rows.stages, state.stages);
    if (stageRes.error) return { success: false, conflict: stageRes.error.code === '23505', message: `Erro ao salvar etapas: ${stageRes.error.message}` };

    // ---- Tags (parent) ----
    const tagRes = await upsertVersioned('tags', rows.tags, state.tags);
    if (tagRes.error) return { success: false, conflict: tagRes.error.code === '23505', message: `Erro ao salvar etiquetas: ${tagRes.error.message}` };

    // ---- Inspections (depends on properties, stages) ----
    const inspRes = await upsertVersioned('inspections', rows.inspections, state.inspections);
    if (inspRes.error) return { success: false, conflict: inspRes.error.code === '23505', message: `Erro ao salvar vistorias: ${inspRes.error.message}` };

    // ---- Inspection Tags (depends on inspections, tags) ----
    // Delete existing then insert (no upsert for junction table)
    // Use a transaction-like approach: delete then insert; if insert fails, we can't easily rollback
    // but we at least attempt to restore.
    if (rows.inspection_tags.length) {
      const inspIds = [...new Set(rows.inspection_tags.map(r => r.inspection_id))];
      // Delete existing tags for these inspections
      const { error: delError } = await client
        .from('inspection_tags')
        .delete()
        .in('inspection_id', inspIds)
        .eq('organization_id', orgId);
      if (delError) return { success: false, message: `Erro ao limpar etiquetas: ${delError.message}` };

      const { error: insError } = await client
        .from('inspection_tags')
        .insert(rows.inspection_tags);
      if (insError) return { success: false, message: `Erro ao salvar etiquetas de vistorias: ${insError.message}` };
    }

    // ---- Rooms (depends on inspections) ----
    const roomRes = await upsertPlain('inspection_rooms', rows.inspection_rooms);
    if (roomRes.error) return { success: false, message: `Erro ao salvar ambientes: ${roomRes.error.message}` };

    // ---- Items (depends on rooms) ----
    const itemRes = await upsertPlain('inspection_items', rows.inspection_items);
    if (itemRes.error) return { success: false, message: `Erro ao salvar itens: ${itemRes.error.message}` };

    // ---- Stage History (append-only, sem duplicar a cada salvamento) ----
    const histError = await insertNewHistory('inspection_stage_history', rows.inspection_stage_history.map(h => ({
      ...h, changed_by: h.changed_by || userId, changed_at: h.changed_at || new Date().toISOString()
    })));
    if (histError) return { success: false, message: `Erro ao salvar histórico de etapas: ${histError.message}` };

    // ---- Route History (append-only, sem duplicar a cada salvamento) ----
    const routeError = await insertNewHistory('inspection_route_history', rows.inspection_route_history.map(h => ({
      ...h, routed_by: h.routed_by || userId, routed_at: h.routed_at || new Date().toISOString()
    })));
    if (routeError) return { success: false, message: `Erro ao salvar histórico de encaminhamento: ${routeError.message}` };

    // ---- Notification Config ----
    if (rows.notification_configs.length) {
      const nc = rows.notification_configs[0];
      const { error: ncError } = await client
        .from('notification_configs')
        .upsert([{
          ...nc,
          version: (nc.version || 1) + 1,
          updated_at: new Date().toISOString()
        }], { onConflict: 'organization_id' });
      if (ncError) return { success: false, message: `Erro ao salvar configuração de notificações: ${ncError.message}` };
    }

    // ---- Archived Entries ----
    if (rows.archived_entries.length) {
      const { error: archError } = await client
        .from('archived_entries')
        .upsert(rows.archived_entries, { onConflict: 'organization_id,id' });
      if (archError) return { success: false, message: `Erro ao salvar arquivados: ${archError.message}` };
    }

    // Exclusões: só admin, e só depois de todas as gravações terem sucesso.
    if (isAdmin) {
      const deletions = [
        ['inspection_items', rows.inspection_items],
        ['inspection_rooms', rows.inspection_rooms],
        ['inspections', rows.inspections],
        ['properties', rows.properties],
        ['stages', rows.stages],
        ['tags', rows.tags],
        ['archived_entries', rows.archived_entries]
      ];
      for (const [table, tableRows] of deletions) {
        const error = await deleteAbsent(table, tableRows);
        if (error) return { success: false, message: `Erro ao remover registros de ${table}: ${error.message}` };
      }
    }

    // Invalidate cache so next loadState fetches fresh data
    stateCache = null;

    return { success: true };
  }

  // ============================================================
  // IMPORT BACKUP
  // ============================================================
  /**
   * Importa um backup via RPC import_backup.
   * @param {Object} payload - Backup payload {app, schemaVersion, exportedAt, data}
   * @returns {Promise<{success: boolean, message?: string, conflicts?: Array, inserted?: number, updated?: number, duplicate?: boolean}>}
   */
  async function importBackup(payload) {
    const client = await getClient();
    const session = await getSession();
    if (!session?.user?.id) throw new Error('Usuário não autenticado');

    // Normalize payload to match expected state shape
    const data = payload.data || payload;
    if (!data || !Array.isArray(data.inspections) || !Array.isArray(data.properties)) {
      return { success: false, message: 'Formato de backup inválido' };
    }

    // Prepare rows for RPC directly from backup data (no round-trip through mapRowsToState)
    // The backup data is in frontend format; convert to DB rows format
    const tempState = {
      properties: data.properties || [],
      stages: data.stages || [],
      tags: data.tags || [],
      inspections: data.inspections || [],
      notificationConfig: data.notificationConfig,
      archivedEntries: data.archivedEntries || []
    };

    const rows = window.vistoimobi.mapping.mapStateToRows(tempState, session);

    // Compute SHA-256 source hash of the ORIGINAL backup file/envelope text
    // Compute SHA-256 of the exact backup envelope string sent to RPC.
    // Must be 64-char hex to pass RPC validation (^[a-f0-9]{64}$).
    // Fail loudly if WebCrypto is unavailable — no fallback.
    if (!crypto?.subtle?.digest) {
      throw new Error('WebCrypto API (crypto.subtle.digest) unavailable — cannot compute source_hash for import_backup');
    }
    const encoder = new TextEncoder();
    const buffer = encoder.encode(JSON.stringify(payload)); // hash the original backup envelope
    const hashBuffer = await crypto.subtle.digest('SHA-256', buffer);
    const hashArray = Array.from(new Uint8Array(hashBuffer));
    const sourceHash = hashArray.map(b => b.toString(16).padStart(2, '0')).join('');
    if (sourceHash.length !== 64 || !/^[a-f0-9]{64}$/.test(sourceHash)) {
      throw new Error('Computed source_hash is not valid 64-char hex');
    }

    // Call RPC - org_id and user_id are derived server-side from auth.uid()
    // p_payload = rows object (snake_case arrays), p_source_hash = SHA-256 hex
    const { data: rpcData, error: rpcError } = await client.rpc('import_backup', {
      p_payload: rows,
      p_source_hash: sourceHash
    });

    if (rpcError) {
      // Handle missing RPC (Task 7 not implemented yet)
      if (rpcError.message?.includes('function') && rpcError.message?.includes('import_backup')) {
        return { success: false, message: 'RPC import_backup não implementado (Task 7 pendente)', rpcMissing: true };
      }
      return { success: false, message: `Erro ao importar backup: ${rpcError.message}` };
    }

    // Invalidate cache
    stateCache = null;

    return {
      success: true,
      conflicts: rpcData?.conflicts || [],
      inserted: rpcData?.inserted || 0,
      updated: rpcData?.updated || 0,
      duplicate: rpcData?.duplicate || false,
      message: rpcData?.message || 'Backup importado com sucesso'
    };
  }

  // ============================================================
  // EXPORT BACKUP
  // ============================================================
  async function exportBackup() {
    const state = await loadState();
    return {
      app: 'VistoImobi',
      schemaVersion: 2,
      exportedAt: new Date().toISOString(),
      data: state
    };
  }

  // ============================================================
  // SUBSCRIBE — realtime para mudanças na organização
  // ============================================================
  function subscribe(onChange) {
    let channel = null;
    (async () => {
      const client = await getClient();
      const session = await getSession();
      if (!session?.organizationId) return;
      const orgId = session.organizationId;
      channel = client.channel(`org:${orgId}:changes`, {
        config: { broadcast: { self: false } }
      })
        .on('postgres_changes', { event: '*', schema: 'public', table: 'properties', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'stages', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'tags', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspections', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_tags', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_rooms', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_items', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_stage_history', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_route_history', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'notification_configs', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'archived_entries', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'inspection_reviews', filter: `organization_id=eq.${orgId}` }, () => reload())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'import_batches', filter: `organization_id=eq.${orgId}` }, () => reload())
        .subscribe();

      async function reload() {
        stateCache = null;
        loadPromise = null;
        const newState = await loadState();
        onChange(newState);
      }
    })();
    return () => {
      if (channel) {
        channel.unsubscribe();
        channel = null;
      }
    };
  }

  // ============================================================
  // LEGACY MIGRATION HELPER (opcional)
  // ============================================================
  async function migrateFromLocalStorage() {
    try {
      const saved = localStorage.getItem(BACKUP_KEY);
      if (!saved) return { success: false, message: 'Nenhum dado local encontrado' };
      const parsed = JSON.parse(saved);
      const data = parsed.data || parsed;
      if (!data || !Array.isArray(data.inspections)) return { success: false, message: 'Formato local inválido' };
      const result = await importBackup({ app: 'VistoImobi', schemaVersion: 2, exportedAt: new Date().toISOString(), data });
      return result;
    } catch (err) {
      return { success: false, message: 'Erro na migração: ' + err.message };
    }
  }

  // Expõe no namespace
  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.data = {
    loadState,
    saveState,
    importBackup,
    exportBackup,
    subscribe,
    migrateFromLocalStorage,
    get _stateCache() { return stateCache; }
  };
})();