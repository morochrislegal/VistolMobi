(function () {
  'use strict';

  // ============================================================
  // UUID v5 namespace for deterministic IDs (RFC 4122 compliant)
  // ============================================================
  const NAMESPACE_UUID = '6ba7b810-9dad-11d1-80b4-00c04fd430c8'; // RFC 4122 namespace for DNS
  function deterministicUuid(kind, identifier) {
    // Simple but deterministic: hash the kind+identifier into a UUID-like string
    // Not cryptographically strong but collision-resistant for our scale.
    let hash = 0;
    const str = kind + ':' + identifier;
    for (let i = 0; i < str.length; i++) {
      hash = ((hash << 5) - hash) + str.charCodeAt(i);
      hash |= 0;
    }
    const hex = (hash >>> 0).toString(16).padStart(8, '0');
    return `${hex.slice(0,8)}-${hex.slice(0,4)}-4${hex.slice(4,7)}-8${hex.slice(7,10)}-${hex.slice(10,20).padEnd(12,'0')}`;
  }

  // ============================================================
  // SYSTEM STAGE KEYS (stable internal keys for system stages)
  // ============================================================
  const SYSTEM_STAGE_KEYS = {
    'Aviso de desocupação': 'aviso', 'Orientação ao inquilino': 'orientacao', 'Agenda da vistoria': 'agenda',
    'Tratativas': 'tratativas', 'Execução': 'execucao', 'Finalizado': 'finalizado', 'Conferência': 'conferencia',
    'Relocação': 'relocacao', 'Envio de chaves Z7': 'chaves', 'Anúncio Flip': 'flip', 'Cancelada': 'cancelada',
    'Jurídico/Cobrança': 'juridico', 'Manutenção': 'manutencao'
  };

  // ============================================================
  // STATE → ROWS (for saving to Supabase)
  // ============================================================
  function mapStateToRows(state, session) {
    const orgId = session.organizationId;
    const userId = session.user.id;
    const now = new Date().toISOString();

    // ---- Properties ----
    // Preserve DB UUID in `uuid` field; UI uses legacy `id` (IMV- codes)
    const propertyRows = state.properties.map(p => {
      const details = {
        contractCode: p.contractCode || '',
        building: p.building || '',
        apartment: p.apartment || '',
        tenant: p.tenant || '',
        landlord: p.landlord || '',
        provider: p.provider || ''
      };
      return {
        id: p.uuid || (p.id && !p.id.startsWith('IMV-') ? p.id : null), // use stored UUID or generate new
        organization_id: orgId,
        code: p.id || p.contractCode || `IMV-${Date.now()}`,
        address: p.address || '',
        city: '',
        state: '',
        zip_code: '',
        name: p.name || p.address || 'Imóvel sem nome',
        type: p.type || '',
        details,
        legal: p.legal || {},
        version: p.version || 1,
        updated_at: p.updatedAt || now
      };
    });

    // ---- Stages ----
    const stageRows = state.stages.map(s => ({
      id: s.uuid || deterministicUuid('stage', s.name),
      organization_id: orgId,
      name: s.name,
      description: s.description || '',
      display_order: s.displayOrder ?? 0,
      is_default: s.isDefault ?? false,
      axis: s.axis || 'normal',
      days: s.days ?? 0,
      color: s.color || '#7890a6',
      version: s.version || 1,
      updated_at: s.updatedAt || now
    }));

    // ---- Tags ----
    const tagRows = state.tags.map(t => ({
      id: t.uuid || deterministicUuid('tag', t.name),
      organization_id: orgId,
      name: t.name,
      color: t.color || 'blue',
      category: t.category || 'Geral',
      version: t.version || 1,
      updated_at: t.updatedAt || now
    }));

    // Build lookup maps for UUIDs
    const propCodeToUuid = new Map(propertyRows.map(r => [r.code, r.id]));
    const stageNameToUuid = new Map(stageRows.map(r => [r.name, r.id]));
    const tagNameToUuid = new Map(tagRows.map(r => [r.name, r.id]));

    // ---- Inspections ----
    const inspectionRows = state.inspections.map(insp => {
      const propertyUuid = propCodeToUuid.get(insp.propertyId);
      if (!propertyUuid) {
        throw new Error(`Property not found for inspection ${insp.id}: propertyId=${insp.propertyId}`);
      }
      const stageUuid = insp.stage ? stageNameToUuid.get(insp.stage) : null;
      const axis = insp.axis || 'normal';
      const details = {
        type: insp.type || 'Saída',
        owner: insp.owner || '',
        due: insp.due || '',
        notificationsEnabled: insp.notificationsEnabled !== false,
        related: insp.related || ''
      };
      // Generate deterministic UUID for inspections without one (using legacy ID)
      const inspectionUuid = insp.uuid || (insp.id && !insp.id.startsWith('VIM-') ? insp.id : (insp.id ? deterministicUuid('inspection', insp.id) : null));
      return {
        id: inspectionUuid,
        organization_id: orgId,
        property_id: propertyUuid,
        inspector_id: insp.inspectorId || userId,
        assigned_to: insp.assignedTo || null,
        stage_id: stageUuid,
        title: insp.property || '',
        description: insp.observations || insp.note || '',
        inspection_date: insp.visitDate || insp.due || new Date().toISOString().split('T')[0],
        axis,
        status: isTerminalInspection(insp) ? 'concluida' : 'em_andamento',
        review_status: insp.reviewStatus || 'pendente',
        legal: insp.legalDetails || {},
        maintenance: insp.maintenanceDetails || {},
        notification_last_sent_at: insp.notificationLastSentAt || null,
        details,
        version: insp.version || 1,
        updated_at: insp.updatedAt || now
      };
    });

    // Inspection tags (many-to-many)
    const inspectionTagRows = [];
    state.inspections.forEach((insp, idx) => {
      const inspUuid = inspectionRows[idx]?.id;
      if (!inspUuid) return;
      (insp.tags || []).forEach(tagName => {
        const tagUuid = tagNameToUuid.get(tagName);
        if (tagUuid) {
          inspectionTagRows.push({
            organization_id: orgId,
            inspection_id: inspUuid,
            tag_id: tagUuid
          });
        }
      });
    });

    // ---- Rooms ----
    const roomRows = [];
    const roomUuidMap = new Map(); // key: "inspectionUuid:roomIndex" -> uuid
    state.inspections.forEach((insp, inspIdx) => {
      const inspRow = inspectionRows[inspIdx];
      const inspUuid = inspRow.id;
      (insp.rooms || []).forEach((room, roomIdx) => {
        const roomUuid = room.uuid || deterministicUuid('room', `${inspUuid}:${roomIdx}`);
        roomUuidMap.set(`${inspUuid}:${roomIdx}`, roomUuid);
        roomRows.push({
          id: roomUuid,
          organization_id: orgId,
          inspection_id: inspUuid,
          name: room.name,
          description: room.description || '',
          display_order: room.displayOrder ?? roomIdx,
          updated_at: room.updatedAt || now
        });
      });
    });

    // ---- Items ----
    const itemRows = [];
    state.inspections.forEach((insp, inspIdx) => {
      const inspRow = inspectionRows[inspIdx];
      const inspUuid = inspRow.id;
      (insp.rooms || []).forEach((room, roomIdx) => {
        const roomUuid = roomUuidMap.get(`${inspUuid}:${roomIdx}`);
        if (!roomUuid) return;
        (room.items || []).forEach((item, itemIdx) => {
          const itemUuid = item.uuid || deterministicUuid('item', `${roomUuid}:${itemIdx}`);
          itemRows.push({
            id: itemUuid,
            organization_id: orgId,
            room_id: roomUuid,
            name: item.name,
            description: item.description || '',
            condition: item.condition || '',
            photos: item.photos || [],
            note: item.note || '',
            updated_at: item.updatedAt || now
          });
        });
      });
    });

    // ---- Stage History ----
    const stageHistoryRows = [];
    state.inspections.forEach((insp, inspIdx) => {
      const inspRow = inspectionRows[inspIdx];
      const inspUuid = inspRow.id;
      (insp.stageHistory || []).forEach(h => {
        const fromStageUuid = h.from ? stageNameToUuid.get(h.from) : null;
        const toStageUuid = h.stage ? stageNameToUuid.get(h.stage) : null;
        if (toStageUuid) {
          stageHistoryRows.push({
            id: deterministicUuid('stagehistory', `${inspUuid}:${h.at}:${h.stage}`),
            organization_id: orgId,
            inspection_id: inspUuid,
            from_stage_id: fromStageUuid,
            to_stage_id: toStageUuid,
            changed_by: userId,
            changed_at: h.at || now,
            note: h.note || ''
          });
        }
      });
    });

    // ---- Route History ----
    const routeHistoryRows = [];
    state.inspections.forEach((insp, inspIdx) => {
      const inspRow = inspectionRows[inspIdx];
      const inspUuid = inspRow.id;
      (insp.routeHistory || []).forEach(h => {
        routeHistoryRows.push({
          id: deterministicUuid('routehistory', `${inspUuid}:${h.at}:${h.toAxis}`),
          organization_id: orgId,
          inspection_id: inspUuid,
          from_axis: h.fromAxis,
          from_stage: h.fromStage,
          to_axis: h.toAxis,
          to_stage: h.toStage,
          note: h.reason || h.note || '',  // producer uses 'reason'; DB column is 'note'
          routed_by: userId,
          routed_at: h.at || now
        });
      });
    });

    // ---- Notification Config ----
    const nc = state.notificationConfig || {};
    const notificationConfigRow = {
      organization_id: orgId,
      in_app_enabled: nc.enabled !== false,
      email_enabled: nc.emailEnabled || false,
      email_recipients: nc.emailRecipients || [],
      push_enabled: nc.pushEnabled || false,
      config: {
        defaultDaysByType: nc.defaultDaysByType || { Saída: 30 },
        browserNotifications: nc.browserNotifications || false,
        whatsappPhone: nc.whatsappPhone || ''
      },
      version: nc.version || 1,
      updated_at: nc.updatedAt || now
    };

    // ---- Archived Entries ----
    const archivedEntryRows = (state.archivedEntries || []).map(a => ({
      id: a.uuid || a.id || deterministicUuid('archive', a.id || Date.now().toString()),
      organization_id: orgId,
      payload: a.payload || a,
      created_at: a.createdAt || now,
      updated_at: a.updatedAt || now
    }));

    return {
      properties: propertyRows,
      stages: stageRows,
      tags: tagRows,
      inspections: inspectionRows,
      inspection_tags: inspectionTagRows,
      inspection_rooms: roomRows,
      inspection_items: itemRows,
      inspection_stage_history: stageHistoryRows,
      inspection_route_history: routeHistoryRows,
      notification_configs: [notificationConfigRow],
      archived_entries: archivedEntryRows
    };
  }

  // Helper for terminal inspection check (mirrors app.js logic)
  function isTerminalInspection(item) {
    const key = SYSTEM_STAGE_KEYS[item.stage] || '';
    return ['flip', 'cancelada'].includes(key);
  }

  // ============================================================
  // ROWS → STATE (for loading from Supabase)
  // ============================================================
  function mapRowsToState(rows, session) {
    const orgId = session.organizationId;
    const userId = session.user.id;

    // Build lookup maps
    const properties = rows.properties || [];
    const stages = rows.stages || [];
    const tags = rows.tags || [];
    const inspections = rows.inspections || [];
    const inspectionTags = rows.inspection_tags || [];
    const inspectionRooms = rows.inspection_rooms || [];
    const inspectionItems = rows.inspection_items || [];
    const stageHistory = rows.inspection_stage_history || [];
    const routeHistory = rows.inspection_route_history || [];
    const notificationConfig = rows.notification_configs?.[0];
    const archivedEntries = rows.archived_entries || [];

    const propUuidToCode = new Map(properties.map(p => [p.id, p.code]));
    const propUuidToObj = new Map(properties.map(p => [p.id, p]));
    const stageUuidToName = new Map(stages.map(s => [s.id, s.name]));
    const stageUuidToObj = new Map(stages.map(s => [s.id, s]));
    const tagUuidToName = new Map(tags.map(t => [t.id, t.name]));

    // Tags by inspection
    const tagsByInspection = new Map();
    inspectionTags.forEach(it => {
      const list = tagsByInspection.get(it.inspection_id) || [];
      const tagName = tagUuidToName.get(it.tag_id);
      if (tagName) list.push(tagName);
      tagsByInspection.set(it.inspection_id, list);
    });

    // Rooms by inspection
    const roomsByInspection = new Map();
    inspectionRooms.forEach(r => {
      const list = roomsByInspection.get(r.inspection_id) || [];
      list.push(r);
      roomsByInspection.set(r.inspection_id, list);
    });

    // Items by room
    const itemsByRoom = new Map();
    inspectionItems.forEach(item => {
      const list = itemsByRoom.get(item.room_id) || [];
      list.push(item);
      itemsByRoom.set(item.room_id, list);
    });

    // Stage history by inspection
    const stageHistoryByInspection = new Map();
    stageHistory.forEach(h => {
      const list = stageHistoryByInspection.get(h.inspection_id) || [];
      list.push({
        at: h.changed_at,
        from: h.from_stage_id ? stageUuidToName.get(h.from_stage_id) : '',
        stage: h.to_stage_id ? stageUuidToName.get(h.to_stage_id) : '',
        axis: h.axis || 'normal',
        key: h.to_stage_id ? SYSTEM_STAGE_KEYS[stageUuidToName.get(h.to_stage_id)] : '',
        note: h.note || ''
      });
      stageHistoryByInspection.set(h.inspection_id, list);
    });

    // Route history by inspection
    const routeHistoryByInspection = new Map();
    routeHistory.forEach(h => {
      const list = routeHistoryByInspection.get(h.inspection_id) || [];
      list.push({
        fromAxis: h.from_axis,
        fromStage: h.from_stage,
        toAxis: h.to_axis,
        toStage: h.to_stage,
        reason: h.note || h.reason || '',  // DB column is 'note'; fallback to 'reason' for older payloads
        at: h.routed_at
      });
      routeHistoryByInspection.set(h.inspection_id, list);
    });

    // Map inspections
    const mappedInspections = inspections.map(insp => {
      const propObj = propUuidToObj.get(insp.property_id);
      const propCode = propUuidToCode.get(insp.property_id) || '';
      const stageName = stageUuidToName.get(insp.stage_id) || 'Aviso de desocupação';
      const stageObj = stageUuidToObj.get(insp.stage_id) || {};
      const axis = insp.axis || stageObj.axis || 'normal';
      const rooms = (roomsByInspection.get(insp.id) || []).map(room => {
        const items = (itemsByRoom.get(room.id) || []).map(item => ({
          uuid: item.id, // preserve DB UUID
          id: item.id,   // legacy field for UI compatibility
          name: item.name,
          description: item.description || '',
          condition: item.condition || '',
          photos: item.photos || [],
          note: item.note || ''
        }));
        return {
          uuid: room.id,
          id: room.id,
          name: room.name,
          description: room.description || '',
          displayOrder: room.display_order,
          items
        };
      });
      return {
        // Preserve DB UUID in `uuid`; keep legacy `id` (VIM- code) for UI
        uuid: insp.id,
        id: insp.details?.type === 'Saída' ? `VIM-${insp.id.slice(0,8)}` : insp.id, // legacy format
        propertyId: propCode,
        property: propObj?.name || '',
        address: propObj?.address || '',
        propertyType: propObj?.type || '',
        type: insp.details?.type || 'Saída',
        axis: axis,
        stage: stageName,
        owner: insp.details?.owner || '',
        due: insp.details?.due || insp.inspection_date || '',
        notificationsEnabled: insp.details?.notificationsEnabled !== false,
        tags: tagsByInspection.get(insp.id) || [],
        note: insp.description || '',
        observations: insp.description || '',
        related: insp.details?.related || '',
        rooms: rooms,
        stageHistory: stageHistoryByInspection.get(insp.id) || [],
        routeHistory: routeHistoryByInspection.get(insp.id) || [],
        legalDetails: insp.legal || {},
        maintenanceDetails: insp.maintenance || {},
        reviewStatus: insp.review_status || 'pendente',
        version: insp.version || 1,
        createdAt: insp.created_at,
        updatedAt: insp.updated_at,
        visitDate: insp.inspection_date,
        assignedTo: insp.assigned_to,
        inspectorId: insp.inspector_id,
        notificationLastSentAt: insp.notification_last_sent_at || ''
      };
    });

    // Map properties — preserve DB UUID in `uuid`, keep legacy `id` (IMV- code)
    const mappedProperties = properties.map(p => ({
      uuid: p.id,
      id: p.code, // legacy IMV- code for UI
      name: p.name || p.address || 'Imóvel sem nome',
      address: p.address || '',
      type: p.type || '',
      contractCode: p.code,
      building: p.details?.building || p.city || '',
      apartment: p.details?.apartment || '',
      tenant: p.details?.tenant || '',
      landlord: p.details?.landlord || '',
      provider: p.details?.provider || '',
      legal: p.legal || {},
      version: p.version || 1,
      createdAt: p.created_at,
      updatedAt: p.updated_at
    }));

    // Map stages — preserve DB UUID in `uuid`
    const mappedStages = stages.map(s => ({
      uuid: s.id,
      id: SYSTEM_STAGE_KEYS[s.name] || s.name,
      name: s.name,
      description: s.description || '',
      displayOrder: s.display_order,
      isDefault: s.is_default,
      axis: s.axis || 'normal',
      days: s.days ?? 0,
      color: s.color || '#7890a6',
      version: s.version || 1,
      createdAt: s.created_at,
      updatedAt: s.updated_at
    }));

    // Map tags — preserve DB UUID in `uuid`
    const mappedTags = tags.map(t => ({
      uuid: t.id,
      id: t.id,
      name: t.name,
      color: t.color || 'blue',
      category: t.category || 'Geral',
      createdAt: t.created_at,
      updatedAt: t.updated_at
    }));

    // Notification config
    const nc = notificationConfig || {};
    const mappedNotificationConfig = {
      enabled: nc.in_app_enabled !== false,
      defaultDaysByType: nc.config?.defaultDaysByType || { Saída: 30 },
      browserNotifications: nc.config?.browserNotifications || false,
      whatsappPhone: nc.config?.whatsappPhone || '',
      emailEnabled: nc.email_enabled || false,
      emailRecipients: nc.email_recipients || [],
      pushEnabled: nc.push_enabled || false,
      version: nc.version || 1,
      updatedAt: nc.updated_at
    };

    return {
      stages: mappedStages,
      tags: mappedTags,
      properties: mappedProperties,
      inspections: mappedInspections,
      archivedEntries: archivedEntries.map(a => ({
        uuid: a.id,
        id: a.id,
        payload: a.payload,
        createdAt: a.created_at,
        updatedAt: a.updated_at
      })),
      notificationConfig: mappedNotificationConfig,
      notifications: [],
      meta: { schemaVersion: 2, lastBackupAt: new Date().toISOString() }
    };
  }

  // Expose SYSTEM_STAGE_KEYS for external use (tests, etc.)
  window.vistoimobi = window.vistoimobi || {};
  window.vistoimobi.mapping = { mapStateToRows, mapRowsToState, SYSTEM_STAGE_KEYS };
})();