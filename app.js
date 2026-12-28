'use strict';

const STORAGE_KEY = 'vistoimobi_data_v1';
const SAFETY_KEY = 'vistoimobi_data_v1_safety'; // cópia automática feita antes de importar, limpar ou remover dados
const LEGACY_BACKUP_KEY = 'vistoimobi_backup_v1'; // mesma chave lida por js/data.js migrateFromLocalStorage
const LEGACY_IMPORTED_KEY = 'vistoimobi_legacy_imported_v1'; // só registra que a importação remota concluiu; não contém dados
const UI_THEME_KEY = 'vistoimobi_ui_theme_v1';
const SCHEMA_VERSION = 2;
const BACKUP_MAX_BYTES = 8 * 1024 * 1024;
const BACKUP_WARN_DAYS = 7;
function notificationDedupeKey(organizationId, inspectionId, kind, dueDate) {
  return [organizationId, inspectionId, kind, dueDate].map(value => String(value || '').trim()).join(':');
}
function parseLegacyBackup(raw) {
  if (!raw) return null;
  const parsed = JSON.parse(raw);
  const data = parsed?.data || parsed;
  if (!data || typeof data !== 'object' || Array.isArray(data) || !Array.isArray(data.properties) || !Array.isArray(data.inspections)) {
    throw new Error('O conteúdo legado não é um backup válido do VistoImobi.');
  }
  const counts = {};
  ['properties', 'inspections', 'stages', 'tags', 'notifications', 'archivedEntries'].forEach(key => {
    counts[key] = Array.isArray(data[key]) ? data[key].length : 0;
  });
  return { data, counts };
}
// Chaves internas estáveis das etapas: o nome exibido pode ser renomeado, a chave não.
const SYSTEM_STAGE_KEYS = {
  'Aviso de desocupação': 'aviso', 'Orientação ao inquilino': 'orientacao', 'Agenda da vistoria': 'agenda',
  'Tratativas': 'tratativas', 'Execução': 'execucao', 'Finalizado': 'finalizado', 'Conferência': 'conferencia',
  'Relocação': 'relocacao', 'Envio de chaves Z7': 'chaves', 'Anúncio Flip': 'flip', 'Cancelada': 'cancelada',
  'Jurídico/Cobrança': 'juridico', 'Manutenção': 'manutencao'
};
const TERMINAL_STAGE_KEYS = ['flip', 'cancelada'];
// CURRENT_USER_ROLE removido: papel vem da sessão real (window.vistoimobi.auth.getSession)
const TAG_PALETTE = ['blue', 'sky', 'green', 'mint', 'amber', 'red', 'purple', 'slate'];
const TAG_CATEGORIES = ['Prioridade', 'Pendência', 'Execução', 'Documentação', 'Geral'];
const STAGE_COLORS = ['#367bd0', '#55a7db', '#d99a37', '#8664ce', '#20a37d', '#d85a64', '#7890a6'];
const AXES = {
  normal: { label: 'Fluxo normal', title: 'Eixo 1 · Fluxo normal', description: 'Etapas regulares da vistoria, do aviso de desocupação ao anúncio do imóvel.', color: '#4389d7' },
  juridico: { label: 'Jurídico / Cobrança', title: 'Eixo 2 · Jurídico / Cobrança', description: 'Caminho excepcional para vistorias que precisam de análise jurídica ou cobrança.', color: '#d85a64' },
  manutencao: { label: 'Manutenção', title: 'Eixo 3 · Manutenção', description: 'Caminho excepcional para reparos e serviços identificados durante a execução.', color: '#d99a37' }
};
const DEFAULT_STAGES_RAW = [
  { axis: 'normal', name: 'Aviso de desocupação', days: 1, color: '#7890a6' },
  { axis: 'normal', name: 'Orientação ao inquilino', days: 2, color: '#4389d7' },
  { axis: 'normal', name: 'Agenda da vistoria', days: 2, color: '#55a7db' },
  { axis: 'normal', name: 'Tratativas', days: 2, color: '#8664ce' },
  { axis: 'normal', name: 'Execução', days: 3, color: '#d99a37' },
  { axis: 'normal', name: 'Finalizado', days: 0, color: '#20a37d' },
  { axis: 'normal', name: 'Conferência', days: 1, color: '#4389d7' },
  { axis: 'normal', name: 'Relocação', days: 1, color: '#55a7db' },
  { axis: 'normal', name: 'Envio de chaves Z7', days: 1, color: '#20a37d' },
  { axis: 'normal', name: 'Anúncio Flip', days: 0, color: '#20a37d' },
  { axis: 'normal', name: 'Cancelada', days: 0, color: '#d85a64' },
  { axis: 'juridico', name: 'Jurídico/Cobrança', days: 3, color: '#d85a64' },
  { axis: 'manutencao', name: 'Manutenção', days: 3, color: '#d99a37' }
];
const DEFAULT_STAGES = DEFAULT_STAGES_RAW.map(stage => ({ key: SYSTEM_STAGE_KEYS[stage.name], ...stage }));
const LEGACY_STAGE_MAP = {
  'Aguardando agendamento': 'Aviso de desocupação',
  'Agendada': 'Agenda da vistoria',
  'Em execução': 'Execução',
  'Em revisão': 'Conferência',
  'Concluída': 'Anúncio Flip',
  'Cancelada': 'Cancelada'
};
function getAxisLabel(axis) { return AXES[axis]?.label || AXES.normal.label; }
function stagesForAxis(axis = 'normal', stages = state.stages) { return stages.filter(stage => (stage.axis || 'normal') === axis); }
function stageNameByKey(key, stages = state.stages) { return stages.find(stage => stage.key === key)?.name || ''; }
function stageKeyOf(item, stages = state.stages) {
  const axis = item?.axis || 'normal';
  const stage = stages.find(entry => (entry.axis || 'normal') === axis && entry.name === item?.stage) || stages.find(entry => entry.name === item?.stage);
  return stage?.key || '';
}
function isTerminalInspection(item) { return TERMINAL_STAGE_KEYS.includes(stageKeyOf(item)); }
function defaultStageForAxis(axis, stages = state.stages) {
  const key = axis === 'juridico' ? 'juridico' : axis === 'manutencao' ? 'manutencao' : 'aviso';
  return stageNameByKey(key, stages) || stagesForAxis(AXES[axis] ? axis : 'normal', stages)[0]?.name || 'Aviso de desocupação';
}
// ===== Validações de formulário =====
function validateDateValue(value) {
  if (!value) return '';
  const year = Number(value.slice(0, 4));
  return /^\d{4}-\d{2}-\d{2}$/.test(value) && year >= 2000 && year <= 2100 && !Number.isNaN(Date.parse(value)) ? '' : 'Informe uma data válida (entre 2000 e 2100).';
}
function validateContact(value, phoneOnly = false) {
  if (!value) return '';
  const phoneMessage = phoneOnly ? 'Informe um telefone válido com DDD, ex.: (44) 99999-9999.' : 'Informe um telefone com DDD ou um e-mail válido.';
  if (!phoneOnly && value.includes('@')) return /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(value) ? '' : 'Informe um e-mail válido, ex.: nome@empresa.com.';
  if (!/^[\d\s()+\-.]+$/.test(value)) return phoneMessage;
  let digits = value.replace(/\D/g, '');
  if (digits.startsWith('55') && digits.length > 11) digits = digits.slice(2);
  return digits.length === 10 || digits.length === 11 ? '' : phoneMessage;
}
function parseMoney(value) {
  const text = String(value ?? '').replace(/R\$/gi, '').replace(/\s/g, '');
  if (!text) return null;
  let normalized;
  if (/^\d{1,3}(\.\d{3})*(,\d{1,2})?$/.test(text) || /^\d+(,\d{1,2})?$/.test(text)) normalized = text.replace(/\./g, '').replace(',', '.');
  else if (/^\d+(\.\d{1,2})?$/.test(text)) normalized = text;
  else return null;
  const number = Number(normalized);
  return Number.isFinite(number) && number >= 0 && number < 1e9 ? number : null;
}
function validateMoney(value) { return !value || parseMoney(value) !== null ? '' : 'Informe um valor em reais, ex.: R$ 450,00.'; }
function normalizeMoney(value) {
  const number = parseMoney(value);
  return number === null ? value : number.toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' }).replace(/\u00a0/g, ' ');
}
function validateIntegerRange(value, min, max, label) {
  if (value === '') return `Informe ${label}.`;
  const number = Number(value);
  return Number.isInteger(number) && number >= min && number <= max ? '' : `${label[0].toUpperCase()}${label.slice(1)} deve ser um número inteiro entre ${min} e ${max}.`;
}
function validateFields(root, rules = [], { checkRequired = true } = {}) {
  if (root instanceof HTMLFormElement) root.noValidate = true;
  root.querySelectorAll('[aria-invalid="true"]').forEach(clearFieldError);
  const problems = [];
  if (checkRequired) {
    root.querySelectorAll('input, select, textarea').forEach(element => {
      if (element.disabled || element.closest('.hidden') || ['checkbox', 'radio', 'hidden', 'file'].includes(element.type)) return;
      if (element.required && !String(element.value).trim()) problems.push([element, 'Preencha este campo.']);
    });
  }
  rules.forEach(([element, check]) => {
    if (!element || element.disabled || element.closest('.hidden') || problems.some(([other]) => other === element)) return;
    const message = check(element.value.trim());
    if (message) problems.push([element, message]);
  });
  problems.sort((a, b) => (a[0].compareDocumentPosition(b[0]) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
  problems.forEach(([element, message]) => showFieldError(element, message, { focus: false }));
  if (problems.length) problems[0][0].focus();
  return problems.length === 0;
}
function currentUserName() {
  const session = window.vistoimobi?.auth?._cachedSession;
  if (session?.profile?.full_name) return session.profile.full_name;
  if (session?.user?.email) return session.user.email.split('@')[0];
  return 'Usuário';
}
// Registra a entrada do cartão na etapa atual (só quando a etapa/eixo realmente mudou).
function recordStageEntry(item, via, at = new Date().toISOString(), stages = state.stages, approx = false) {
  item.stageHistory = Array.isArray(item.stageHistory) ? item.stageHistory : [];
  const axis = item.axis || 'normal';
  const key = stageKeyOf(item, stages);
  const last = item.stageHistory[item.stageHistory.length - 1];
  if (last && last.axis === axis && (key ? last.key === key : last.stage === item.stage)) return false;
  item.stageHistory.push({ at, axis, stage: item.stage, key, from: last ? (last.stage || '') : '', via, by: approx ? '' : currentUserName(), ...(approx ? { approx: true } : {}) });
  return true;
}
function stageEnteredAt(item) { return item.stageHistory?.[item.stageHistory.length - 1]?.at || item.updatedAt || item.createdAt || ''; }
function daysInStage(item) {
  const entered = new Date(stageEnteredAt(item));
  if (Number.isNaN(entered.getTime())) return 0;
  return Math.max(0, daysBetween(localDateString(entered), localDateString()));
}
function stageLimitDays(item) {
  const axis = item.axis || 'normal';
  const stage = state.stages.find(entry => (entry.axis || 'normal') === axis && entry.name === item.stage);
  return Math.max(0, Number(stage?.days) || 0);
}
function isStageExceeded(item) {
  const limit = stageLimitDays(item);
  return !isTerminalInspection(item) && limit > 0 && daysInStage(item) > limit;
}
function stageTimeLabel(item) {
  const days = daysInStage(item);
  const limit = stageLimitDays(item);
  const base = days === 0 ? 'Entrou hoje na etapa' : `${days} ${days === 1 ? 'dia' : 'dias'} na etapa`;
  return limit ? `${base} (esperado: ${limit}d)` : base;
}
function stageCell(item) {
  return `${escapeHTML(item.stage || '—')}<small class="${isStageExceeded(item) ? 'overdue' : ''}">${escapeHTML(stageTimeLabel(item))}</small>`;
}
function slugifyKey(value) {
  return String(value || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'etapa';
}
function assignStageKeys(stages) {
  const used = new Set();
  stages.forEach(stage => { if (stage.key && !used.has(stage.key)) used.add(stage.key); else stage.key = ''; });
  stages.forEach(stage => { const key = SYSTEM_STAGE_KEYS[stage.name]; if (!stage.key && key && !used.has(key)) { stage.key = key; used.add(key); } });
  Object.keys(AXES).forEach(axis => { // etapas padrão renomeadas na versão anterior: recupera pela posição
    const list = stages.filter(stage => (stage.axis || 'normal') === axis);
    const defaults = DEFAULT_STAGES.filter(stage => stage.axis === axis);
    if (list.length !== defaults.length) return;
    list.forEach((stage, index) => { if (!stage.key && !used.has(defaults[index].key)) { stage.key = defaults[index].key; used.add(stage.key); } });
  });
  stages.forEach(stage => {
    if (stage.key) return;
    const base = `custom-${slugifyKey(stage.name)}`;
    let key = base; let n = 2;
    while (used.has(key)) key = `${base}-${n++}`;
    stage.key = key; used.add(key);
  });
  return stages;
}
const DEFAULT_NOTIFICATION_CONFIG = {
  enabled: true,
  defaultDaysByType: { Saída: 30 },
  browserNotifications: false,
  whatsappPhone: ''
};
const DEFAULT_TAGS = [
  { name: 'Prioritária', color: 'blue', category: 'Prioridade' },
  { name: 'Atenção', color: 'amber', category: 'Prioridade' },
  { name: 'Danos identificados', color: 'red', category: 'Pendência' },
  { name: 'Aguardando orçamento', color: 'purple', category: 'Execução' },
  { name: 'Sem pendências', color: 'green', category: 'Geral' }
];

function dateOffset(days) {
  const date = new Date();
  date.setDate(date.getDate() + days);
  return localDateString(date);
}

const DEMO_DATA = {
  stages: DEFAULT_STAGES,
  tags: DEFAULT_TAGS,
  properties: [
    { name: 'Apartamento 302', address: 'Rua das Flores, 120 · Centro', type: 'Apartamento', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' },
    { name: 'Casa 18', address: 'Av. Brasil, 540 · Zona Sul', type: 'Casa', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' },
    { name: 'Sala comercial 05', address: 'Rua Paraná, 88 · Centro', type: 'Sala comercial', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' },
    { name: 'Apartamento 1101', address: 'Rua das Acácias, 90 · Jardim', type: 'Apartamento', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' },
    { name: 'Casa 07', address: 'Rua Pioneiro, 33 · Vila Nova', type: 'Casa', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' }
  ],
  notificationConfig: DEFAULT_NOTIFICATION_CONFIG,
  notifications: [],
  inspections: [
    { id: 'VIS-2026-001', property: 'Apartamento 302', address: 'Rua das Flores, 120 · Centro', propertyType: 'Apartamento', type: 'Saída', axis: 'normal', stage: 'Agenda da vistoria', owner: 'Equipe A', due: dateOffset(3), notificationsEnabled: false, tags: ['Prioritária'], note: 'Registrar estado geral dos ambientes.', related: '' },
    { id: 'VIS-2026-002', property: 'Casa 18', address: 'Av. Brasil, 540 · Zona Sul', propertyType: 'Casa', type: 'Saída', axis: 'normal', stage: 'Execução', owner: 'Equipe B', due: dateOffset(-2), notificationsEnabled: false, tags: ['Atenção', 'Danos identificados'], note: 'Verificar pintura da sala e estado das portas.', related: '' },
    { id: 'VIS-2026-003', property: 'Sala comercial 05', address: 'Rua Paraná, 88 · Centro', propertyType: 'Sala comercial', type: 'Saída', axis: 'normal', stage: 'Aviso de desocupação', owner: 'Equipe A', due: dateOffset(6), notificationsEnabled: false, tags: [], note: '', related: '' },
    { id: 'VIS-2026-004', property: 'Apartamento 1101', address: 'Rua das Acácias, 90 · Jardim', propertyType: 'Apartamento', type: 'Saída', axis: 'normal', stage: 'Conferência', owner: 'Equipe C', due: dateOffset(-1), notificationsEnabled: false, tags: ['Atenção'], note: 'Conferir acabamento e condições dos itens.', related: '' },
    { id: 'VIS-2026-005', property: 'Casa 07', address: 'Rua Pioneiro, 33 · Vila Nova', propertyType: 'Casa', type: 'Saída', axis: 'normal', stage: 'Anúncio Flip', owner: 'Equipe B', due: dateOffset(-4), notificationsEnabled: false, tags: ['Sem pendências'], note: '', related: '' }
  ]
};

let state = loadState();
let editingInspectionId = null;
let editingPropertyId = null;
let editingTagIndex = null;
let inspectionDraft = null;
let kanbanViewMode = 'board';
let kanbanSort = { key: 'building', direction: 'asc' };
let reportSort = { key: 'building', direction: 'asc' };
let pendingRoute = null;
let toastTimer = null;
let connectionState = navigator.onLine ? 'synced' : 'offline'; // synced | syncing | offline (última operação remota falhou)
let teamMembersCache = [];
let legacyBackupDownloaded = false; // exige novo download a cada carga da página antes de importar
let legacyImportResult = null;
// Ações que gravam dados: bloqueadas offline para nunca parecerem persistidas.
const OFFLINE_BLOCKED_ACTIONS = new Set([
  'save-notification-config', 'request-browser-notifications', 'save-inspection-notification',
  'mark-notification-read', 'mark-all-notifications-read', 'remove-tag', 'remove-stage', 'remove-stage-days',
  'route-juridico', 'route-manutencao', 'return-from-juridico', 'return-from-manutencao',
  'import-backup', 'restore-safety', 'load-demo', 'remove-demo', 'clear-all-data',
  'team-toggle-access', 'legacy-import', 'legacy-clear'
]);
function ensureOnline() {
  if (navigator.onLine) return true;
  setConnectionState('offline');
  showToast('Você está offline: as alterações NÃO são salvas. Reconecte-se para continuar.', 4500);
  return false;
}

function applyTheme(theme, persist = true) {
  const selected = theme === 'dark' ? 'dark' : 'light';
  document.documentElement.dataset.theme = selected;
  document.documentElement.style.colorScheme = selected;
  const toggle = document.getElementById('themeToggle');
  if (toggle) {
    const isDark = selected === 'dark';
    toggle.innerHTML = isDark
      ? '<span aria-hidden="true"><svg class="lucide-icon" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="5"/><path d="M12 1v2M12 21v2M4.22 4.22l1.42 1.42M18.36 18.36l1.42 1.42M1 12h2M21 12h2M4.22 19.78l1.42-1.42M18.36 5.64l1.42-1.42"/></svg></span>'
      : '<span aria-hidden="true"><svg class="lucide-icon" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z"/></svg></span>';
    toggle.setAttribute('aria-label', isDark ? 'Ativar modo claro' : 'Ativar modo noturno');
    toggle.title = isDark ? 'Ativar modo claro' : 'Ativar modo noturno';
    toggle.classList.toggle('is-dark', isDark);
  }
  const themeColor = document.querySelector('meta[name="theme-color"]');
  if (themeColor) themeColor.content = selected === 'dark' ? '#111817' : '#f3f5f3';
  if (persist) {
    try { localStorage.setItem(UI_THEME_KEY, selected); } catch (error) { console.warn('Não foi possível salvar o tema:', error); }
  }
}
function initializeTheme() {
  let saved = 'dark';
  try { saved = localStorage.getItem(UI_THEME_KEY) || 'dark'; } catch (error) { /* mantém o tema claro quando o armazenamento não está disponível */ }
  applyTheme(saved, false);
}
function setFilterPanelExpanded(targetId, expanded) {
  const panel = document.getElementById(targetId);
  const button = document.querySelector(`[data-action="toggle-filter-panel"][data-target="${targetId}"]`);
  if (!panel || !button) return;
  panel.classList.toggle('hidden', !expanded);
  button.setAttribute('aria-expanded', String(expanded));
  button.setAttribute('aria-label', expanded ? 'Ocultar filtros' : 'Mostrar filtros');
  button.title = expanded ? 'Ocultar filtros' : 'Mostrar filtros';
  button.classList.toggle('is-open', expanded);
}
function setPropertiesListExpanded(expanded) {
  const content = document.getElementById('propertyListContent');
  const button = document.getElementById('propertyListToggle');
  if (!content || !button) return;
  content.classList.toggle('hidden', !expanded);
  button.setAttribute('aria-expanded', String(expanded));
  button.textContent = expanded ? 'Ocultar imóveis' : 'Mostrar imóveis';
}

function clone(value) { return JSON.parse(JSON.stringify(value)); }
function createEmptyState() {
  return {
    stages: clone(DEFAULT_STAGES),
    tags: clone(DEFAULT_TAGS),
    properties: [],
    inspections: [],
    archivedEntries: [],
    notificationConfig: clone(DEFAULT_NOTIFICATION_CONFIG),
    notifications: [],
    meta: { schemaVersion: SCHEMA_VERSION, lastBackupAt: '' }
  };
}
function normalizeState(parsed) {
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('Formato de dados inválido.');
  const hasAxisStages = Array.isArray(parsed.stages) && parsed.stages.some(stage => stage && stage.axis);
  const next = {
    stages: assignStageKeys((hasAxisStages ? parsed.stages.filter(stage => stage && stage.name).map(stage => ({ ...stage, axis: AXES[stage.axis] ? stage.axis : 'normal' })) : clone(DEFAULT_STAGES))),
    tags: Array.isArray(parsed.tags) ? parsed.tags.filter(tag => tag && String(tag.name || '').toLocaleLowerCase('pt-BR') !== 'revisar fotos').map(tag => ({ ...tag, category: TAG_CATEGORIES.includes(tag.category) ? tag.category : 'Geral' })) : clone(DEFAULT_TAGS),
    properties: Array.isArray(parsed.properties) ? parsed.properties.filter(property => property && typeof property === 'object').map(property => ({ contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '', ...property, name: String(property.name ?? '') })) : [],
    inspections: Array.isArray(parsed.inspections) ? parsed.inspections.filter(item => item && typeof item === 'object' && item.type !== 'Entrada').map(item => ({ ...item, type: 'Saída' })) : [],
    archivedEntries: [...(Array.isArray(parsed.archivedEntries) ? parsed.archivedEntries : []), ...(Array.isArray(parsed.inspections) ? parsed.inspections.filter(item => item?.type === 'Entrada') : [])],
    notificationConfig: {
      ...clone(DEFAULT_NOTIFICATION_CONFIG),
      ...(parsed.notificationConfig || {}),
      defaultDaysByType: { ...DEFAULT_NOTIFICATION_CONFIG.defaultDaysByType, ...(parsed.notificationConfig?.defaultDaysByType || {}) }
    },
    notifications: Array.isArray(parsed.notifications) ? parsed.notifications : [],
    meta: { schemaVersion: SCHEMA_VERSION, lastBackupAt: String(parsed.meta?.lastBackupAt || '') }
  };
  // Cada imóvel passa a ter um ID próprio (o nome deixa de ser a chave de ligação).
  const usedPropertyIds = new Set();
  next.properties.forEach(property => {
    if (!property.id || usedPropertyIds.has(property.id)) property.id = createId('IMV');
    usedPropertyIds.add(property.id);
  });
  const norm = value => String(value ?? '').toLocaleLowerCase('pt-BR');
  const usedInspectionIds = new Set();
  next.inspections.forEach(item => {
    if (!item.id || usedInspectionIds.has(item.id)) item.id = createId('VIM');
    usedInspectionIds.add(item.id);
    let property = item.propertyId ? next.properties.find(entry => entry.id === item.propertyId) : null;
    if (!property) property = next.properties.find(entry => norm(entry.name) === norm(item.property));
    if (!property) {
      property = { id: createId('IMV'), name: String(item.property ?? ''), address: item.address || '', type: item.propertyType || 'Outro', contractCode: '', building: '', apartment: '', tenant: '', landlord: '', provider: '' };
      next.properties.push(property);
    }
    item.propertyId = property.id;
    item.tags = Array.isArray(item.tags) ? item.tags : [];
    item.rooms = Array.isArray(item.rooms) ? item.rooms : [];
    item.rooms.forEach(room => (room.items || []).forEach(entry => { if (entry && typeof entry === 'object') delete entry.photos; }));
    item.tags = item.tags.filter(name => String(name).toLocaleLowerCase('pt-BR') !== 'revisar fotos');
    item.observations = item.observations ?? item.note ?? '';
    item.note = item.observations;
    if (!AXES[item.axis]) {
      item.axis = 'normal';
      const legacyName = LEGACY_STAGE_MAP[item.stage] || item.stage;
      item.stage = next.stages.some(stage => (stage.axis || 'normal') === 'normal' && stage.name === legacyName)
        ? legacyName
        : (stageNameByKey(SYSTEM_STAGE_KEYS[legacyName], next.stages) || defaultStageForAxis('normal', next.stages));
    } else if (!next.stages.some(stage => (stage.axis || 'normal') === item.axis && stage.name === item.stage)) {
      item.stage = defaultStageForAxis(item.axis, next.stages);
    }
    item.stageHistory = (Array.isArray(item.stageHistory) ? item.stageHistory : [])
      .filter(entry => entry && entry.at && entry.stage)
      .map(entry => ({ at: String(entry.at), axis: AXES[entry.axis] ? entry.axis : 'normal', stage: String(entry.stage), key: String(entry.key || ''), from: String(entry.from || ''), via: String(entry.via || ''), by: String(entry.by || ''), ...(entry.approx ? { approx: true } : {}) }));
    recordStageEntry(item, 'migração', item.updatedAt || item.createdAt || new Date().toISOString(), next.stages, true);
    item.routeHistory = Array.isArray(item.routeHistory) ? item.routeHistory : [];
    if (typeof item.notificationsEnabled !== 'boolean') item.notificationsEnabled = Boolean(item.createdAt || item.visitDate);
    item.notificationLastSentAt = item.notificationLastSentAt || '';
  });
  return next;
}
function loadState() {
  let saved = null;
  try {
    saved = localStorage.getItem(STORAGE_KEY);
    if (!saved) return createEmptyState(); // primeiro acesso: base vazia, sem dados fictícios
    return normalizeState(JSON.parse(saved));
  } catch (error) {
    console.warn('Não foi possível ler os dados locais. Os dados originais foram preservados em uma cópia.', error);
    try { if (saved) localStorage.setItem(`${STORAGE_KEY}_corrupt_backup`, saved); } catch (storageError) { /* sem espaço */ }
    return createEmptyState();
  }
}
async function saveState() {
  if (!ensureOnline()) return false;
  setConnectionState('syncing');
  try {
    // Persiste no Supabase via camada de dados; a sessão é passada para compatibilidade com a assinatura (state, session).
    const session = await window.vistoimobi?.auth?.getSession?.();
    if (!session?.organizationId) throw new Error('Sessão inválida ou sem organização ativa.');
    const result = await window.vistoimobi.data.saveState(state, session);
    if (!result?.success) {
      setConnectionState('offline');
      if (result?.conflict || result?.conflicts?.length) {
        showToast('Conflito: ' + result.message);
        state = await window.vistoimobi.data.loadState();
        renderAll();
      } else {
        showToast('Não foi possível salvar na nuvem: ' + (result?.message || 'falha desconhecida'), 5000);
      }
      return false;
    }
    setConnectionState('synced');
    return true;
  } catch (error) {
    console.error('[VistoImobi] Erro ao salvar no Supabase:', error);
    setConnectionState('offline');
    showToast('Alterações NÃO foram salvas: ' + (error?.message || 'verifique sua conexão e sessão.'), 5000);
    return false;
  }
}
function escapeHTML(value) {
  return String(value ?? '').replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[char]));
}
function formatDate(value) {
  if (!value) return '—';
  const parsed = new Date(`${value}T12:00:00`);
  return Number.isNaN(parsed.getTime()) ? '—' : parsed.toLocaleDateString('pt-BR', { day: '2-digit', month: 'short' }).replace('.', '');
}
function localDateString(date = new Date()) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  return `${year}-${month}-${day}`;
}
function dateOffsetFrom(baseDate, days) {
  const base = baseDate ? new Date(`${baseDate}T12:00:00`) : new Date();
  if (Number.isNaN(base.getTime())) return dateOffset(days);
  base.setDate(base.getDate() + Number(days || 0));
  return localDateString(base);
}
function daysBetween(startDate, endDate = localDateString()) {
  if (!startDate || !endDate) return 0;
  const start = Date.parse(`${startDate}T00:00:00Z`);
  const end = Date.parse(`${endDate}T00:00:00Z`);
  return Number.isFinite(start) && Number.isFinite(end) ? Math.round((end - start) / 86400000) : 0;
}
function configuredDaysForType(type) {
  const configured = Number(state.notificationConfig?.defaultDaysByType?.[type]);
  return Number.isFinite(configured) && configured > 0 ? Math.min(365, configured) : 30;
}
async function isCurrentUserAdmin() {
  const session = await window.vistoimobi?.auth?.getSession?.();
  return session?.role === 'admin' && session?.membership?.status === 'active';
}
function getNotificationStartDate(inspection) {
  return inspection.createdAt ? localDateString(new Date(inspection.createdAt)) : (inspection.visitDate || localDateString());
}
function updateNotificationBadge() {
  const badge = document.getElementById('notificationNavCount');
  if (!badge) return;
  const unread = (state.notifications || []).filter(item => !item.read).length;
  badge.textContent = unread > 99 ? '99+' : String(unread);
  badge.classList.toggle('hidden', unread === 0);
}
function mapRemoteNotification(row) {
  return {
    id: row.id,
    inspectionId: row.data?.inspection_id || '',
    kind: row.type || 'upcoming',
    title: row.title || 'Notificação',
    message: row.message || '',
    createdAt: row.created_at,
    read: Boolean(row.read),
    dedupeKey: row.dedupe_key || ''
  };
}
async function loadRemoteNotifications() {
  const session = window.vistoimobi?.auth?._cachedSession;
  const client = window.vistoimobi?.supabase;
  if (!client || !session?.organizationId || !session?.user?.id || !navigator.onLine) return false;
  const { data, error } = await client.from('notifications').select('*')
    .eq('organization_id', session.organizationId).eq('user_id', session.user.id)
    .order('created_at', { ascending: false }).limit(200);
  if (error) { console.warn('Não foi possível carregar as notificações:', error.message); return false; }
  state.notifications = (data || []).map(mapRemoteNotification);
  updateNotificationBadge();
  if (currentPage === 'notifications') renderNotifications();
  return true;
}
async function emitInspectionNotification(inspection, kind, remainingDays) {
  const propertyName = inspection.property || 'Imóvel sem identificação';
  const code = inspection.id || 'Vistoria';
  let title;
  let message;
  if (kind === 'overdue') {
    title = `Prazo vencido · ${code}`;
    message = `${propertyName}: prazo vencido há ${Math.abs(remainingDays)} ${Math.abs(remainingDays) === 1 ? 'dia' : 'dias'}. Verifique a vistoria.`;
  } else if (kind === 'due-today') {
    title = `Prazo termina hoje · ${code}`;
    message = `${propertyName}: o prazo de conclusão termina hoje.`;
  } else {
    title = `Lembrete de prazo · ${code}`;
    message = `${propertyName}: faltam ${remainingDays} ${remainingDays === 1 ? 'dia' : 'dias'} para o prazo terminar.`;
  }
  const session = await window.vistoimobi?.auth?.getSession?.();
  const client = window.vistoimobi?.supabase;
  if (!client || !session?.organizationId || !session?.user?.id) throw new Error('Sessão inválida para gravar notificações.');
  const dedupeKey = notificationDedupeKey(session.organizationId, code, kind, inspection.due);
  // UNIQUE(organization_id, dedupe_key) + ignoreDuplicates = ON CONFLICT DO NOTHING.
  const { error } = await client.from('notifications').upsert({
    organization_id: session.organizationId,
    user_id: session.user.id,
    type: kind,
    title,
    message,
    data: { inspection_id: code, due_date: inspection.due || '' },
    dedupe_key: dedupeKey,
    read: false
  }, { onConflict: 'organization_id,dedupe_key', ignoreDuplicates: true });
  if (error) throw new Error(error.message);
  inspection.notificationLastSentAt = localDateString();
  if (state.notificationConfig?.browserNotifications && 'Notification' in window && Notification.permission === 'granted') {
    try {
      const browserNotice = new Notification(title, { body: message, tag: `vistoimobi-${code}-${kind}` });
      browserNotice.onclick = () => { window.focus(); goToPage('notifications'); browserNotice.close(); };
    } catch (error) { console.warn('Notificação do navegador indisponível:', error); }
  }
}
async function runNotificationScheduler() {
  if (!state.notificationConfig?.enabled || !navigator.onLine) return;
  const today = localDateString();
  let changed = false;
  let failed = false;
  for (const inspection of state.inspections) {
    if (isTerminalInspection(inspection) || inspection.notificationsEnabled === false || !inspection.due) continue;
    const remainingDays = daysBetween(today, inspection.due);
    const lastSent = inspection.notificationLastSentAt || '';
    let kind = '';
    if (remainingDays < 0) {
      if (lastSent !== today) kind = 'overdue'; // Após o vencimento, um aviso por dia.
    } else if (remainingDays === 0) {
      if (lastSent !== today) kind = 'due-today';
    } else {
      const referenceDate = lastSent || getNotificationStartDate(inspection);
      const elapsed = daysBetween(referenceDate, today);
      if (elapsed >= 5) kind = 'upcoming'; // Primeiro aviso após 5 dias; os próximos se repetem a cada 5 dias.
    }
    if (!kind) continue;
    try {
      await emitInspectionNotification(inspection, kind, remainingDays);
      changed = true;
    } catch (error) {
      failed = true;
      console.warn('Falha ao gravar notificação:', error.message);
    }
  }
  if (changed) await saveState();
  await loadRemoteNotifications();
  renderSidebar();
  if (currentPage === 'notifications') renderNotifications();
  if (failed) showToast('Alguns avisos não puderam ser gravados na nuvem.', 4500);
}
async function requestBrowserNotifications() {
  if (!(await isCurrentUserAdmin())) { showToast('Somente administradores podem alterar as notificações.'); return; }
  if (!('Notification' in window)) { showToast('Este navegador não oferece notificações de área de trabalho.'); return; }
  try {
    const permission = await Notification.requestPermission();
    state.notificationConfig.browserNotifications = permission === 'granted';
    await saveState();
    renderNotifications();
    showToast(permission === 'granted' ? 'Notificações do navegador ativadas.' : 'Permissão de notificações não concedida. A central do site continuará funcionando.');
  } catch (error) {
    showToast('Não foi possível solicitar a permissão neste navegador.');
  }
}
async function saveNotificationConfig() {
  if (!(await isCurrentUserAdmin())) { showToast('Somente administradores podem alterar as notificações.'); return; }
  const settingsValid = validateFields(document.getElementById('page-notifications'), [
    [document.getElementById('defaultExitDays'), value => validateIntegerRange(value, 1, 365, 'o prazo de saída')],
    [document.getElementById('notificationWhatsappPhone'), value => validateContact(value, true)]
  ], { checkRequired: false });
  if (!settingsValid) { showToast('Corrija os campos destacados para salvar.'); return; }
  const exitDays = Number(document.getElementById('defaultExitDays').value);
  state.notificationConfig.enabled = document.getElementById('notificationMasterSwitch').checked;
  state.notificationConfig.defaultDaysByType = { Saída: exitDays };
  state.notificationConfig.whatsappPhone = document.getElementById('notificationWhatsappPhone')?.value.trim() || '';
  if (!(await saveState())) return;
  renderNotifications();
  showToast('Configurações de notificação salvas.');
}
async function saveInspectionNotificationSettings(button) {
  if (!(await isCurrentUserAdmin())) { showToast('Somente administradores podem alterar as notificações.'); return; }
  const row = button.closest('[data-notification-row]');
  const inspection = state.inspections.find(item => item.id === row?.dataset.notificationRow);
  if (!inspection) return;
  const wasEnabled = inspection.notificationsEnabled !== false;
  const enabled = row.querySelector('[data-notification-enabled]').checked;
  const newDue = row.querySelector('[data-notification-due]').value;
  const dueProblem = !newDue ? 'Informe uma data de prazo válida.' : validateDateValue(newDue) || (inspection.visitDate && newDue < inspection.visitDate ? 'O prazo não pode ser anterior à data da vistoria.' : '');
  if (dueProblem) { showToast(dueProblem); return; }
  inspection.due = newDue;
  inspection.notificationsEnabled = enabled;
  if (!wasEnabled && enabled) inspection.notificationLastSentAt = localDateString();
  inspection.updatedAt = new Date().toISOString();
  await saveState();
  await runNotificationScheduler();
  renderAll();
  showToast('Prazo e notificações da vistoria atualizados.');
}
async function markNotificationRead(id) {
  if (!ensureOnline()) return;
  const notice = state.notifications.find(item => item.id === id);
  if (!notice) return;
  const session = window.vistoimobi?.auth?._cachedSession;
  const client = window.vistoimobi?.supabase;
  if (!client || !session?.user?.id) { showToast('Sessão inválida: a notificação não foi marcada como lida.'); return; }
  const { error } = await client.from('notifications').update({ read: true }).eq('id', id).eq('user_id', session.user.id);
  if (error) { showToast('Não foi possível marcar como lida: ' + error.message, 5000); return; }
  notice.read = true;
  updateNotificationBadge();
  renderNotifications();
}
async function markAllNotificationsRead() {
  if (!ensureOnline()) return;
  const session = window.vistoimobi?.auth?._cachedSession;
  const client = window.vistoimobi?.supabase;
  if (!client || !session?.organizationId || !session?.user?.id) { showToast('Sessão inválida: as notificações não foram alteradas.'); return; }
  const { error } = await client.from('notifications').update({ read: true })
    .eq('organization_id', session.organizationId).eq('user_id', session.user.id).eq('read', false);
  if (error) { showToast('Não foi possível marcar todas como lidas: ' + error.message, 5000); return; }
  state.notifications.forEach(item => { item.read = true; });
  updateNotificationBadge();
  renderNotifications();
}
function isOverdue(inspection) {
  if (!inspection.due || isTerminalInspection(inspection)) return false;
  return new Date(`${inspection.due}T23:59:59`) < new Date();
}
function getStatus(inspection) {
  if (stageKeyOf(inspection) === 'flip') return { label: 'Concluída', className: 'success' };
  if (stageKeyOf(inspection) === 'cancelada') return { label: 'Cancelada', className: 'neutral' };
  if (isOverdue(inspection)) return { label: 'Atrasada', className: 'danger' };
  return { label: 'No prazo', className: 'success' };
}
function showToast(message, duration = 2800) {
  const toast = document.getElementById('toast');
  toast.textContent = message;
  toast.classList.remove('hidden');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.add('hidden'), duration);
}
function updateConnectionStatus() {
  const dot = document.getElementById('connectionDot');
  const label = document.getElementById('connectionLabel');
  if (!dot || !label) return;
  const offline = !navigator.onLine || connectionState === 'offline';
  dot.classList.toggle('offline', offline);
  dot.classList.toggle('syncing', !offline && connectionState === 'syncing');
  label.textContent = offline ? 'Offline · sem gravar' : connectionState === 'syncing' ? 'Sincronizando' : 'Sincronizado';
}
function setConnectionState(next) {
  connectionState = next;
  updateConnectionStatus();
}
let currentPage = 'dashboard';
const PAGE_RENDERERS = {
  dashboard: () => renderDashboard(), kanban: () => renderKanban(), inspections: () => renderInspectionTable(),
  properties: () => renderProperties(), reports: () => renderReports(), notifications: () => { renderNotifications(); loadRemoteNotifications(); },
  stages: () => renderStages(), tags: () => renderTags(), team: () => renderTeam(), data: () => renderDataPage()
};
function debounce(fn, wait = 200) {
  let timer = null;
  return (...args) => { clearTimeout(timer); timer = setTimeout(() => fn(...args), wait); };
}
function goToPage(page) {
  if (!(page in PAGE_RENDERERS)) page = 'dashboard';
  currentPage = page;
  document.querySelectorAll('.nav-item').forEach(button => button.classList.toggle('active', button.dataset.page === page));
  document.querySelectorAll('.page').forEach(section => section.classList.toggle('hidden', section.id !== `page-${page}`));
  PAGE_RENDERERS[page]();
  renderDataStatus();
}
function statusPill(inspection) {
  const status = getStatus(inspection);
  return `<span class="status-pill ${status.className}">${status.label}</span>`;
}
function tagChip(name, compact = false) {
  const tag = state.tags.find(item => item.name === name);
  if (!tag) return '';
  const color = TAG_PALETTE.includes(tag.color) ? tag.color : 'blue';
  return `<span class="tag-chip ${color}">${escapeHTML(tag.name)}</span>`;
}
function renderMetric(title, value, detail, icon, tone = '') {
  return `<article class="metric-card"><div class="metric-top"><span>${title}</span><span class="metric-icon ${tone}">${icon}</span></div><strong>${value}</strong><small>${detail}</small></article>`;
}

function renderDashboard() {
  const active = state.inspections.filter(item => !isTerminalInspection(item)).length;
  const overdue = state.inspections.filter(isOverdue).length;
  const done = state.inspections.filter(item => stageKeyOf(item) === 'flip').length;
  const onTime = state.inspections.filter(item => !isOverdue(item) && !isTerminalInspection(item)).length;
  document.getElementById('dashboardMetrics').innerHTML = [
    renderMetric('Vistorias ativas', active, 'Em andamento na operação', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M17 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/></svg>'),
    renderMetric('Dentro do prazo', onTime, 'Acompanhamento regular', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/></svg>', 'green'),
    renderMetric('Em atraso', overdue, 'Requerem atenção', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12" y2="17"/></svg>', 'red'),
    renderMetric('Concluídas', done, 'Vistorias finalizadas', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>', 'purple')
  ].join('');

  document.getElementById('stageChart').innerHTML = state.stages.map(stage => {
    const count = state.inspections.filter(item => item.stage === stage.name).length;
    const percent = state.inspections.length ? Math.round((count / state.inspections.length) * 100) : 0;
    return `<div class="stage-row"><span>${escapeHTML(stage.name)}<small class="stage-axis-caption">${escapeHTML(getAxisLabel(stage.axis))}</small></span><div class="stage-track"><div class="stage-fill" style="width:${percent}%;background:${safeStageColor(stage.color)}"></div></div><strong>${count}</strong></div>`;
  }).join('');

  const slowItems = state.inspections.filter(item => !isOverdue(item) && isStageExceeded(item));
  const lateItems = [...state.inspections.filter(isOverdue), ...slowItems].slice(0, 6);
  document.getElementById('lateCount').textContent = overdue + slowItems.length;
  document.getElementById('attentionList').innerHTML = lateItems.length ? lateItems.map(item => {
    const initials = (item.owner || 'SV').split(/\s+/).map(part => part[0]).join('').slice(0, 2).toUpperCase();
    return `<div class="attention-item"><div class="attention-avatar">${escapeHTML(initials)}</div><div class="attention-copy"><strong>${escapeHTML(item.property)}</strong><small>${escapeHTML(item.id)} · ${escapeHTML(item.stage)}</small></div><span class="attention-date">${isOverdue(item) ? formatDate(item.due) : `${daysInStage(item)}d na etapa`}</span></div>`;
  }).join('') : '<div class="empty-state">Nenhuma vistoria exige atenção.</div>';

  document.getElementById('recentRows').innerHTML = state.inspections.slice(0, 5).map(item => `
    <tr><td class="code-link">${escapeHTML(item.id)}</td><td><strong>${escapeHTML(item.property)}</strong><small>${escapeHTML(item.address)}</small></td><td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td>${escapeHTML(item.stage)}</td><td>${formatDate(item.due)}</td><td>${statusPill(item)}</td></tr>
  `).join('') || '<tr><td colspan="6" class="empty-state">Nenhuma vistoria cadastrada.</td></tr>';
  renderDashboardSearch();
}

function renderTagFilter() {
  const select = document.getElementById('kanTag');
  const current = select.value;
  select.innerHTML = '<option value="">Todas as etiquetas</option>' + state.tags.map(tag => `<option value="${escapeHTML(tag.name)}">${escapeHTML(tag.name)}</option>`).join('');
  if (state.tags.some(tag => tag.name === current)) select.value = current;
}
function renderRouteHistory(item) {
  const history = item.routeHistory || [];
  if (!history.length) return '';
  return `<details class="route-history"><summary>Histórico de encaminhamentos (${history.length})</summary>${history.slice().reverse().map(entry => `<div class="route-history-entry"><strong>${escapeHTML(getAxisLabel(entry.toAxis))}</strong><span>${escapeHTML(entry.fromStage)} → ${escapeHTML(entry.toStage)}</span><small>${escapeHTML(entry.reason || 'Sem motivo informado')} · ${new Date(entry.at).toLocaleString('pt-BR')}</small></div>`).join('')}</details>`;
}
function renderStageHistory(item) {
  const history = Array.isArray(item.stageHistory) ? item.stageHistory : [];
  if (!history.length) return '';
  const rows = history.map((entry, index) => {
    const end = history[index + 1]?.at || new Date().toISOString();
    const days = Math.max(0, daysBetween(localDateString(new Date(entry.at)), localDateString(new Date(end))));
    return { entry, days, name: stageNameByKey(entry.key) || entry.stage, current: index === history.length - 1 };
  }).reverse();
  return `<details class="route-history stage-history"><summary>Histórico de etapas (${history.length})</summary>${rows.map(row => `<div class="route-history-entry"><strong>${escapeHTML(row.name)}${row.current ? ' · atual' : ''}</strong><span>${escapeHTML(getAxisLabel(row.entry.axis))} · ${row.days} ${row.days === 1 ? 'dia' : 'dias'}</span><small>${escapeHTML(formatDateTime(row.entry.at))}${row.entry.via ? ` · ${escapeHTML(row.entry.via)}` : ''}${row.entry.by ? ` · ${escapeHTML(row.entry.by)}` : ''}${row.entry.approx ? ' · data aproximada' : ''}</small></div>`).join('')}</details>`;
}
function renderCardRouteActions(item) {
  const routes = [];
  if (canRoute(item, 'juridico')) {
    routes.push(`<button class="card-action route-action route-legal" type="button" data-action="route-juridico" data-id="${escapeHTML(item.id)}"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><path d="M15 3h6v6"/><path d="M10 14 21 3"/></svg>Encaminhar ao Jurídico</button>`);
  }
  if (canRoute(item, 'manutencao')) {
    routes.push(`<button class="card-action route-action route-maintenance" type="button" data-action="route-manutencao" data-id="${escapeHTML(item.id)}"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><path d="M15 3h6v6"/><path d="M10 14 21 3"/></svg>Encaminhar à Manutenção</button>`);
  }
  if (routes.length) return routes.join('');
  if (item.axis === 'juridico') {
    return `<button class="card-action route-action route-return" type="button" data-action="return-from-juridico" data-id="${escapeHTML(item.id)}"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><polyline points="20 6 9 17 4 12"/></svg>Retornar à ${escapeHTML(stageNameByKey('execucao') || defaultStageForAxis('normal'))}</button>`;
  }
  if (item.axis === 'manutencao') {
    return `<button class="card-action route-action route-return" type="button" data-action="return-from-manutencao" data-id="${escapeHTML(item.id)}"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><polyline points="20 6 9 17 4 12"/></svg>Retornar ao ${escapeHTML(stageNameByKey('finalizado') || defaultStageForAxis('normal'))}</button>`;
  }
  return '';
}
function getAxisDetailsSummary(item) {
  if (item.axis === 'juridico') {
    const details = item.legalDetails || {};
    const parts = [details.guaranteeType, details.lawyerContact, details.lawyerPhone].filter(Boolean);
    return parts.length ? `<p class="axis-card-details legal-card-details"><strong>Jurídico:</strong> ${escapeHTML(parts.join(' · '))}</p>` : '';
  }
  if (item.axis === 'manutencao') {
    const details = item.maintenanceDetails || {};
    const parts = [details.service, details.provider].filter(Boolean);
    const issue = details.issue ? `${details.issue.slice(0, 105)}${details.issue.length > 105 ? '…' : ''}` : '';
    return parts.length || issue ? `<p class="axis-card-details maintenance-card-details"><strong>Manutenção:</strong> ${escapeHTML([issue, ...parts].filter(Boolean).join(' · '))}</p>` : '';
  }
  return '';
}

function renderInspectionCard(item) {
  const labels = (item.tags || []).map(name => tagChip(name)).join('');
  const late = isOverdue(item);
  const stageExceeded = isStageExceeded(item);
  const axis = AXES[item.axis] ? item.axis : 'normal';
  const stageOptions = stagesForAxis(axis).map(stage => `<option value="${escapeHTML(stage.name)}" ${stage.name === item.stage ? 'selected' : ''}>${escapeHTML(stage.name)}</option>`).join('');
  const checklistCount = (item.rooms || []).reduce((sum, room) => sum + (room.items || []).length, 0);
  const evaluatedCount = (item.rooms || []).reduce((sum, room) => sum + (room.items || []).filter(entry => entry.condition && entry.condition !== 'Não verificado').length, 0);
  return `<article class="inspection-card">
    <div class="inspection-card-top"><span class="inspection-code">${escapeHTML(item.id)}</span><button class="card-menu-button" type="button" data-action="edit-inspection" data-id="${escapeHTML(item.id)}" aria-label="Abrir vistoria">•••</button></div>
    <h3>${escapeHTML(item.property)}</h3><p class="address">${escapeHTML(item.address)}</p>
    <div class="card-pills">${labels}${late ? '<span class="status-pill danger">ATRASADA</span>' : ''}${stageExceeded && !late ? '<span class="status-pill warning" title="O cartão está na etapa há mais tempo que o esperado">ETAPA EXCEDIDA</span>' : ''}</div>
    <div class="card-meta-line"><span><svg class="lucide-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><line x1="8" y1="3" x2="21" y2="3"/><line x1="8" y1="7" x2="17" y2="7"/><line x1="8" y1="12" x2="21" y2="12"/><line x1="8" y1="17" x2="21" y2="17"/><line x1="3" y1="21" x2="3" y2="21"/></svg>${evaluatedCount} de ${checklistCount} itens avaliados</span><span class="${stageExceeded ? 'overdue' : ''}" title="Tempo desde a entrada na etapa atual"><svg class="lucide-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="margin-right:4px;position:relative;top:1px"><circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/></svg>${escapeHTML(stageTimeLabel(item))}</span></div>
    ${item.observations || item.note ? `<p class="card-observation">${escapeHTML((item.observations || item.note).slice(0, 100))}${(item.observations || item.note).length > 100 ? '…' : ''}</p>` : ''}
    ${item.lastRouteReason ? `<p class="route-reason"><strong>Encaminhamento:</strong> ${escapeHTML(item.lastRouteReason)}</p>` : ''}
    ${getAxisDetailsSummary(item)}
    <div class="card-footer"><span>${escapeHTML(item.owner || 'Sem responsável')}</span><span class="${late ? 'overdue' : ''}">${formatDate(item.due)}</span></div>
    <div class="card-actions"><button class="card-action" type="button" data-action="edit-inspection" data-id="${escapeHTML(item.id)}">Abrir / preencher</button></div>
    ${renderCardRouteActions(item)}
    <div class="card-stage-select"><select class="control" aria-label="Alterar etapa" data-action="move-stage" data-id="${escapeHTML(item.id)}">${stageOptions}</select></div>
    ${renderRouteHistory(item)}
    ${renderStageHistory(item)}
  </article>`;
}
function renderAxisBoard(axis, filtered) {
  const axisStages = stagesForAxis(axis);
  const itemsInAxis = filtered.filter(item => (item.axis || 'normal') === axis);
  const config = AXES[axis];
  const columns = axisStages.map(stage => {
    const items = itemsInAxis.filter(item => item.stage === stage.name);
    return `<section class="kanban-column"><div class="kanban-column-header"><div class="kanban-stage-title"><i class="stage-dot" style="background:${safeStageColor(stage.color)}"></i><span>${escapeHTML(stage.name)}</span><b class="kanban-count">${items.length}</b></div><span class="kanban-day" title="Tempo esperado na etapa (sem valor = sem limite)">${stage.days ? `${stage.days}d` : '∞'}</span></div>${items.length ? items.map(renderInspectionCard).join('') : '<div class="empty-state">Nenhuma vistoria</div>'}</section>`;
  }).join('');
  return `<section class="workflow-axis workflow-axis-${axis}"><header class="workflow-axis-header"><div class="workflow-axis-title-wrap"><span class="workflow-axis-mark">${axis === 'normal' ? '01' : axis === 'juridico' ? '02' : '03'}</span><div><h2>${escapeHTML(config.title)}</h2><p>${escapeHTML(config.description)}</p></div></div><span class="workflow-axis-count">${itemsInAxis.length} ${itemsInAxis.length === 1 ? 'vistoria' : 'vistorias'}</span></header><div class="kanban-board axis-kanban-board">${columns}</div></section>`;
}
function getPropertyForInspection(inspection) {
  return state.properties.find(property => inspection.propertyId ? property.id === inspection.propertyId : property.name === inspection.property) || {
    name: inspection.property || '', address: inspection.address || '', type: inspection.propertyType || '',
    contractCode: inspection.contractCode || '', building: inspection.building || '', apartment: inspection.apartment || '',
    tenant: inspection.tenant || '', landlord: inspection.landlord || '', provider: inspection.provider || ''
  };
}
function setFilterOptions(selectId, values, placeholder) {
  const select = document.getElementById(selectId);
  const current = select.value;
  const unique = [...new Set(values.map(value => String(value || '').trim()).filter(Boolean))]
    .sort((a, b) => a.localeCompare(b, 'pt-BR', { sensitivity: 'base', numeric: true }));
  select.innerHTML = `<option value="">${placeholder}</option>` + unique.map(value => `<option value="${escapeHTML(value)}">${escapeHTML(value)}</option>`).join('');
  select.value = unique.includes(current) ? current : '';
}
function renderKanbanPropertyFilters() {
  setFilterOptions('kanBuilding', state.properties.map(item => item.building), 'Todos os edifícios');
}
function getKanbanFilteredInspections() {
  const axis = document.getElementById('kanAxis').value;
  const building = document.getElementById('kanBuilding').value;
  const contract = document.getElementById('kanContract').value.trim().toLocaleLowerCase('pt-BR');
  const tag = document.getElementById('kanTag').value;
  return state.inspections.filter(item => {
    const property = getPropertyForInspection(item);
    return (!axis || (item.axis || 'normal') === axis)
      && (!building || property.building === building)
      && (!contract || String(property.contractCode || '').toLocaleLowerCase('pt-BR').includes(contract))
      && (!tag || (item.tags || []).includes(tag));
  });
}
function compareKanbanValues(a, b, key) {
  const getValue = item => {
    const property = getPropertyForInspection(item);
    if (key === 'axis') return getAxisLabel(item.axis || 'normal');
    if (key === 'due') return item.due || '';
    if (key === 'property') return property.name || item.property || '';
    if (key === 'type' || key === 'stage') return item[key] || '';
    return property[key] ?? item[key] ?? '';
  };
  const av = String(getValue(a) || '').trim();
  const bv = String(getValue(b) || '').trim();
  if (!av && bv) return 1;
  if (av && !bv) return -1;
  return av.localeCompare(bv, 'pt-BR', { sensitivity: 'base', numeric: true });
}
function renderKanbanSpreadsheet(filtered) {
  const sorted = [...filtered].sort((a, b) => {
    const result = compareKanbanValues(a, b, kanbanSort.key);
    if (result) return result * (kanbanSort.direction === 'asc' ? 1 : -1);
    return compareKanbanValues(a, b, 'apartment') || compareKanbanValues(a, b, 'property');
  });
  const rows = sorted.map(item => {
    const property = getPropertyForInspection(item);
    const empty = value => value ? escapeHTML(value) : '—';
    return `<tr>
      <td>${empty(property.building)}</td><td>${empty(property.apartment)}</td><td class="code-link">${empty(property.contractCode)}</td>
      <td>${empty(property.tenant)}</td><td>${empty(property.landlord)}</td><td>${empty(property.provider)}</td>
      <td><strong>${escapeHTML(item.property || property.name || '—')}</strong><small>${escapeHTML(item.address || property.address || '')}</small></td>
      <td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td>${stageCell(item)}</td>
      <td>${formatDate(item.due)}</td><td>${statusPill(item)}</td><td><button class="button button-small" type="button" data-action="edit-inspection" data-id="${escapeHTML(item.id)}">Abrir</button></td>
    </tr>`;
  }).join('');
  document.getElementById('kanbanSpreadsheetRows').innerHTML = rows || '<tr><td colspan="12" class="empty-state">Nenhuma vistoria encontrada para os filtros selecionados.</td></tr>';
  document.getElementById('kanbanSpreadsheetCount').textContent = `${filtered.length} ${filtered.length === 1 ? 'registro' : 'registros'}`;
  document.querySelectorAll('[data-action="sort-kanban"]').forEach(button => {
    const labels = { building: 'EDIFÍCIO', apartment: 'APARTAMENTO', contractCode: 'CÓDIGO CONTRATO', tenant: 'LOCATÁRIO', landlord: 'LOCADOR', provider: 'PRESTADOR', property: 'IMÓVEL', type: 'VISTORIA', axis: 'MÓDULO', stage: 'ETAPA', due: 'PRAZO' };
    const label = labels[button.dataset.sort] || button.dataset.sort.toUpperCase();
    button.textContent = `${label}${kanbanSort.key === button.dataset.sort ? (kanbanSort.direction === 'asc' ? ' ↑' : ' ↓') : ''}`;
    button.setAttribute('aria-sort', kanbanSort.key === button.dataset.sort ? (kanbanSort.direction === 'asc' ? 'ascending' : 'descending') : 'none');
  });
}
function setKanbanView(mode) {
  kanbanViewMode = mode === 'table' ? 'table' : 'board';
  document.getElementById('kanbanBoard').classList.toggle('hidden', kanbanViewMode !== 'board');
  document.getElementById('kanbanSpreadsheet').classList.toggle('hidden', kanbanViewMode !== 'table');
  document.querySelector('[data-action="kanban-view-board"]').classList.toggle('is-active', kanbanViewMode === 'board');
  document.querySelector('[data-action="kanban-view-table"]').classList.toggle('is-active', kanbanViewMode === 'table');
}
let showAllModules = false;
function renderKanban() {
  renderTagFilter();
  renderKanbanPropertyFilters();
  const filtered = getKanbanFilteredInspections();
  document.getElementById('kanbanSummary').textContent = `${filtered.length} de ${state.inspections.length} vistorias`;
  document.getElementById('kanbanNavCount').textContent = state.inspections.filter(item => !isTerminalInspection(item)).length;
  const selectedAxis = document.getElementById('kanAxis').value;
  const axes = selectedAxis ? [selectedAxis] : showAllModules ? ['normal', 'juridico', 'manutencao'] : ['normal'];
  document.getElementById('kanbanBoard').innerHTML = axes.map(axis => renderAxisBoard(axis, filtered)).join('');
  renderKanbanSpreadsheet(filtered);
  setKanbanView(kanbanViewMode);
}
function normalizeSearchText(value) {
  return String(value ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase('pt-BR').trim();
}
function getInspectionSearchText(item) {
  const property = getPropertyForInspection(item);
  const roomDetails = (item.rooms || []).flatMap(room => [room.name, ...(room.items || []).flatMap(entry => [entry.name, entry.condition, entry.note])]).join(' ');
  return normalizeSearchText([
    item.id, item.property, item.address, item.propertyType, getAxisLabel(item.axis || 'normal'), item.stage,
    item.owner, item.visitDate, item.due, formatDate(item.due), item.observations, item.note,
    property.name, property.address, property.type, property.contractCode, property.building, property.apartment,
    property.tenant, property.landlord, property.provider,
    item.legalDetails?.guaranteeType, item.legalDetails?.guarantorName, item.legalDetails?.lawyerContact, item.legalDetails?.lawyerPhone, item.legalDetails?.notes,
    item.maintenanceDetails?.issue, item.maintenanceDetails?.service, item.maintenanceDetails?.provider, item.maintenanceDetails?.contact, item.maintenanceDetails?.estimatedCost, item.maintenanceDetails?.notes,
    (item.tags || []).join(' '), roomDetails
  ].join(' '));
}
function matchesInspectionSearch(item, query) {
  const terms = normalizeSearchText(query).split(/\s+/).filter(Boolean);
  if (!terms.length) return true;
  const searchable = getInspectionSearchText(item);
  return terms.every(term => searchable.includes(term));
}
function dashboardSearchMatches(item, filters) {
  if (filters.axis && (item.axis || 'normal') !== filters.axis) return false;
  if (filters.status === 'active' && isTerminalInspection(item)) return false;
  if (filters.status === 'late' && !isOverdue(item)) return false;
  if (filters.status === 'ontime' && (isOverdue(item) || isTerminalInspection(item))) return false;
  if (filters.status === 'done' && stageKeyOf(item) !== 'flip') return false;
  if (filters.status === 'cancelled' && stageKeyOf(item) !== 'cancelada') return false;
  return matchesInspectionSearch(item, filters.query);
}
function renderDashboardSearch() {
  const input = document.getElementById('dashboardSearch');
  if (!input) return;
  const filters = {
    query: normalizeSearchText(input.value),
    axis: document.getElementById('dashboardSearchAxis').value,
    status: document.getElementById('dashboardSearchStatus').value
  };
  const active = Boolean(filters.query || filters.axis || filters.status);
  const results = active ? state.inspections.filter(item => dashboardSearchMatches(item, filters)) : [];
  const box = document.getElementById('dashboardSearchResults');
  if (!active) {
    box.innerHTML = '<div class="search-empty-hint">Digite algo ou selecione um filtro para localizar uma vistoria.</div>';
    return;
  }
  if (!results.length) {
    box.innerHTML = '<div class="search-empty-hint">Nenhuma vistoria corresponde à pesquisa. Experimente outro nome, código ou filtro.</div>';
    return;
  }
  const rows = results.slice().sort((a, b) => String(a.property || '').localeCompare(String(b.property || ''), 'pt-BR', { sensitivity: 'base', numeric: true })).map(item => {
    const property = getPropertyForInspection(item);
    const tags = (item.tags || []).map(tagChip).join(' ') || '<span class="search-muted">Sem etiquetas</span>';
    return `<tr><td class="code-link">${escapeHTML(item.id)}</td><td><strong>${escapeHTML(item.property || 'Imóvel')}</strong><small>${escapeHTML(property.building || property.address || 'Endereço não informado')} · ${escapeHTML(property.apartment || property.type || '')}</small></td><td>${escapeHTML(property.contractCode || '—')}</td><td>${escapeHTML(property.tenant || '—')}</td><td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td>${escapeHTML(item.stage || '—')}</td><td>${formatDate(item.due)}</td><td>${tags}</td><td><button class="button button-small" type="button" data-action="edit-inspection" data-id="${escapeHTML(item.id)}">Abrir</button></td></tr>`;
  }).join('');
  box.innerHTML = `<div class="dashboard-search-summary"><strong>${results.length}</strong> ${results.length === 1 ? 'vistoria encontrada' : 'vistorias encontradas'}</div><div class="table-wrap"><table class="data-table dashboard-search-table"><thead><tr><th>CÓDIGO</th><th>IMÓVEL / EDIFÍCIO</th><th>CONTRATO</th><th>LOCATÁRIO</th><th>MÓDULO</th><th>ETAPA</th><th>PRAZO</th><th>ETIQUETAS</th><th></th></tr></thead><tbody>${rows}</tbody></table></div>`;
}

function renderInspectionTable() {
  const query = normalizeSearchText(document.getElementById('listSearch').value);
  const rows = state.inspections.filter(item => matchesInspectionSearch(item, query));
  document.getElementById('inspectionRows').innerHTML = rows.map(item => `<tr>
    <td class="code-link">${escapeHTML(item.id)}</td><td><strong>${escapeHTML(item.property)}</strong><small>${escapeHTML(item.address)}</small></td><td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td>${escapeHTML(item.stage)}</td><td>${escapeHTML(item.owner || '—')}</td><td>${formatDate(item.due)}</td><td>${statusPill(item)}</td><td><button class="button button-small" data-action="edit-inspection" data-id="${escapeHTML(item.id)}">Abrir</button></td>
  </tr>`).join('') || '<tr><td colspan="8" class="empty-state">Nenhuma vistoria encontrada.</td></tr>';
}
function renderProperties() {
  const countSummary = document.getElementById('propertyCountSummary');
  if (countSummary) countSummary.textContent = `${state.properties.length} ${state.properties.length === 1 ? 'imóvel' : 'imóveis'}`;
  const query = document.getElementById('propertySearch').value.toLocaleLowerCase('pt-BR');
  const rows = state.properties.filter(item => `${item.name} ${item.address} ${item.type} ${item.contractCode} ${item.building} ${item.apartment} ${item.tenant} ${item.landlord} ${item.provider}`.toLocaleLowerCase('pt-BR').includes(query))
    .sort((a, b) => String(a.building || '').localeCompare(String(b.building || ''), 'pt-BR', { sensitivity: 'base', numeric: true }) || String(a.apartment || '').localeCompare(String(b.apartment || ''), 'pt-BR', { sensitivity: 'base', numeric: true }) || String(a.name || '').localeCompare(String(b.name || ''), 'pt-BR', { sensitivity: 'base' }));
  document.getElementById('propertyRows').innerHTML = rows.map(item => `<tr>
    <td class="code-link">${escapeHTML(item.contractCode || '—')}</td><td>${escapeHTML(item.building || '—')}</td><td>${escapeHTML(item.apartment || '—')}</td>
    <td>${escapeHTML(item.tenant || '—')}</td><td>${escapeHTML(item.landlord || '—')}</td><td>${escapeHTML(item.provider || '—')}</td>
    <td><strong>${escapeHTML(item.name)}</strong><small>${escapeHTML(item.address || 'Endereço não informado')} · ${escapeHTML(item.type || 'Imóvel')}</small></td>
    <td>${state.inspections.filter(inspection => inspection.propertyId === item.id).length}</td>
    <td><div class="table-actions"><button class="button button-small" data-action="edit-property" data-id="${escapeHTML(item.id)}">Editar</button><button class="button button-small button-secondary" data-action="new-inspection-for-property" data-id="${escapeHTML(item.id)}">Nova vistoria</button></div></td>
  </tr>`).join('') || '<tr><td colspan="9" class="empty-state">Nenhum imóvel cadastrado. Crie o primeiro imóvel.</td></tr>';
}
function reportStatusKey(item) {
  if (stageKeyOf(item) === 'cancelada') return 'cancelled';
  if (stageKeyOf(item) === 'flip') return 'done';
  if (isOverdue(item)) return 'late';
  return 'ontime';
}
function getReportFilteredInspections() {
  const search = normalizeSearchText(document.getElementById('reportSearch').value);
  const axis = document.getElementById('reportAxis').value;
  const stage = document.getElementById('reportStage').value;
  const status = document.getElementById('reportStatus').value;
  const building = document.getElementById('reportBuilding').value;
  const contract = normalizeSearchText(document.getElementById('reportContract').value);
  return state.inspections.filter(item => {
    const property = getPropertyForInspection(item);
    return (!search || getInspectionSearchText(item).includes(search))
      && (!axis || (item.axis || 'normal') === axis)
      && (!stage || item.stage === stage)
      && (!status || (status === 'active' ? !isTerminalInspection(item) : status === 'stage' ? isStageExceeded(item) : reportStatusKey(item) === status))
      && (!building || property.building === building)
      && (!contract || normalizeSearchText(property.contractCode).includes(contract));
  });
}
function compareReportValues(a, b, key) {
  const getValue = item => {
    const property = getPropertyForInspection(item);
    if (key === 'axis') return getAxisLabel(item.axis || 'normal');
    if (key === 'visitDate' || key === 'due' || key === 'type' || key === 'stage' || key === 'property') return item[key] || '';
    return property[key] ?? item[key] ?? '';
  };
  const av = String(getValue(a) || '').trim();
  const bv = String(getValue(b) || '').trim();
  if (!av && bv) return 1;
  if (av && !bv) return -1;
  return av.localeCompare(bv, 'pt-BR', { sensitivity: 'base', numeric: true });
}
function renderReportChart(filtered) {
  const modules = [
    { key: 'normal', label: 'Fluxo normal', className: 'normal' },
    { key: 'juridico', label: 'Jurídico / Cobrança', className: 'legal' },
    { key: 'manutencao', label: 'Manutenção', className: 'maintenance' }
  ];
  const counts = modules.map(module => ({ ...module, count: filtered.filter(item => (item.axis || 'normal') === module.key).length }));
  const max = Math.max(1, ...counts.map(item => item.count));
  document.getElementById('reportChart').innerHTML = counts.map(item => {
    const percent = Math.round(item.count / max * 100);
    const share = filtered.length ? Math.round(item.count / filtered.length * 100) : 0;
    return `<div class="report-chart-row"><div class="report-chart-label"><strong>${escapeHTML(item.label)}</strong><span>${item.count} ${item.count === 1 ? 'vistoria' : 'vistorias'} · ${share}%</span></div><div class="report-chart-track"><div class="report-chart-bar ${item.className}" style="width:${percent}%"></div></div></div>`;
  }).join('') + `<div class="report-chart-total"><span>Total no gráfico</span><strong>${filtered.length}</strong></div>`;
  document.getElementById('reportChartSummary').textContent = `${filtered.length} registros filtrados`;
}
function renderReports() {
  const stageSelect = document.getElementById('reportStage');
  const currentStage = stageSelect.value;
  const stageOptions = '<option value="">Todas as etapas</option>' + state.stages.map(item => `<option value="${escapeHTML(item.name)}">${escapeHTML(item.name)}</option>`).join('');
  if (stageSelect.innerHTML !== stageOptions) stageSelect.innerHTML = stageOptions;
  stageSelect.value = state.stages.some(item => item.name === currentStage) ? currentStage : '';
  setFilterOptions('reportBuilding', state.properties.map(item => item.building), 'Todos os edifícios');
  const filtered = getReportFilteredInspections();
  const metrics = [
    ['Vistorias filtradas', filtered.length, 'Resultado dos filtros', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/></svg>', ''],
    ['No prazo', filtered.filter(item => reportStatusKey(item) === 'ontime').length, 'Dentro do prazo', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/></svg>', 'green'],
    ['Atrasadas', filtered.filter(item => reportStatusKey(item) === 'late').length, 'Precisam de atenção', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12" y2="17"/></svg>', 'red'],
    ['Concluídas', filtered.filter(item => reportStatusKey(item) === 'done').length, 'Finalizadas', '<svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>', 'purple']
  ];
  document.getElementById('reportMetrics').innerHTML = metrics.map(item => renderMetric(item[0], item[1], item[2], item[3], item[4])).join('');
  renderReportChart(filtered);
  const sorted = [...filtered].sort((a, b) => {
    const result = compareReportValues(a, b, reportSort.key);
    if (result) return result * (reportSort.direction === 'asc' ? 1 : -1);
    return compareReportValues(a, b, 'apartment') || compareReportValues(a, b, 'property');
  });
  const dash = value => value ? escapeHTML(value) : '—';
  const rows = sorted.map(item => {
    const property = getPropertyForInspection(item);
    let moduleDetails = '—';
    if (item.axis === 'juridico') {
      const details = item.legalDetails || {};
      moduleDetails = [details.guaranteeType, details.lawyerContact, details.lawyerPhone].filter(Boolean).join(' · ') || 'Detalhes não preenchidos';
    } else if (item.axis === 'manutencao') {
      const details = item.maintenanceDetails || {};
      moduleDetails = [details.issue, details.service, details.provider].filter(Boolean).join(' · ') || 'Detalhes não preenchidos';
    }
    const tags = (item.tags || []).map(tagChip).join(' ') || '<span class="search-muted">—</span>';
    return `<tr>
      <td>${dash(property.building)}</td><td>${dash(property.apartment)}</td><td class="code-link">${dash(property.contractCode)}</td>
      <td><strong>${escapeHTML(item.property || property.name || '—')}</strong><small>${escapeHTML(item.address || property.address || '')}</small></td>
      <td>${dash(property.tenant)}</td><td>${dash(property.landlord)}</td><td>${dash(item.axis === 'manutencao' ? (item.maintenanceDetails?.provider || property.provider) : property.provider)}</td>
      <td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td>${stageCell(item)}</td>
      <td>${formatDate(item.visitDate)}</td><td>${formatDate(item.due)}</td><td>${statusPill(item)}</td>
      <td class="report-module-details">${escapeHTML(moduleDetails)}</td><td class="report-tags-cell">${tags}</td>
      <td><button class="button button-small" type="button" data-action="edit-inspection" data-id="${escapeHTML(item.id)}">Abrir</button></td>
    </tr>`;
  }).join('');
  document.getElementById('reportRows').innerHTML = rows || '<tr><td colspan="15" class="empty-state">Nenhuma vistoria encontrada para os filtros selecionados.</td></tr>';
  document.getElementById('reportResultCount').textContent = `${filtered.length} ${filtered.length === 1 ? 'registro' : 'registros'}`;
  const activeFilters = ['reportSearch','reportAxis','reportStage','reportStatus','reportBuilding','reportContract'].filter(id => Boolean(document.getElementById(id).value)).length;
  document.getElementById('reportFilterSummary').textContent = activeFilters ? `${activeFilters} filtro(s) aplicado(s)` : 'Todos os registros';
  const labels = { building: 'EDIFÍCIO', apartment: 'APARTAMENTO', contractCode: 'CONTRATO', property: 'IMÓVEL', tenant: 'LOCATÁRIO', landlord: 'LOCADOR', provider: 'PRESTADOR', type: 'VISTORIA', axis: 'MÓDULO', stage: 'ETAPA', visitDate: 'DATA', due: 'PRAZO' };
  document.querySelectorAll('[data-action="sort-report"]').forEach(button => {
    const key = button.dataset.sort;
    button.textContent = `${labels[key] || key.toUpperCase()}${reportSort.key === key ? (reportSort.direction === 'asc' ? ' ↑' : ' ↓') : ''}`;
    button.setAttribute('aria-sort', reportSort.key === key ? (reportSort.direction === 'asc' ? 'ascending' : 'descending') : 'none');
  });
}
function clearReportFilters() {
  ['reportSearch','reportAxis','reportStage','reportStatus','reportBuilding','reportContract'].forEach(id => { document.getElementById(id).value = ''; });
  renderReports();
}
function exportReportCSV() {
  exportCSV(getReportFilteredInspections(), 'vistoimobi-relatorio-filtrado.csv');
}

// Todas as etapas podem ser excluídas; só o fluxo normal precisa manter ao menos uma.
function canRemoveStage(stage) {
  return (stage.axis || 'normal') !== 'normal' || stagesForAxis('normal').length > 1;
}
// Se a etapa que libera um encaminhamento foi excluída, o botão vale para qualquer etapa em andamento.
function canRoute(item, targetAxis) {
  if ((item.axis || 'normal') !== 'normal' || !stagesForAxis(targetAxis).length) return false;
  const key = targetAxis === 'juridico' ? 'tratativas' : 'execucao';
  return stageNameByKey(key) ? stageKeyOf(item) === key : !isTerminalInspection(item);
}
async function removeStage(index) {
  const stage = state.stages[index];
  if (!stage || !canRemoveStage(stage)) return;
  const axis = stage.axis || 'normal';
  const list = stagesForAxis(axis);
  const position = list.indexOf(stage);
  const usable = entry => entry !== stage && !TERMINAL_STAGE_KEYS.includes(entry.key);
  let targetAxis = axis;
  let target = list.slice(0, position).reverse().find(usable) || list.slice(position + 1).find(usable) || list.find(entry => entry !== stage);
  if (!target) { // última etapa do Jurídico/Manutenção: as vistorias voltam ao fluxo normal
    targetAxis = 'normal';
    target = stagesForAxis('normal').find(usable) || stagesForAxis('normal')[0];
  }
  const affected = () => state.inspections.filter(item => (item.axis || 'normal') === axis && item.stage === stage.name);
  const count = affected().length;
  const notes = [];
  if (count) notes.push(`${count} ${count === 1 ? 'vistoria será movida' : 'vistorias serão movidas'} para “${target.name}”.`);
  if (stage.key === 'flip') notes.push(`“${target.name}” passará a ser a etapa de conclusão.`);
  if (stage.key === 'cancelada' && count) notes.push('As vistorias canceladas voltarão a contar como em andamento.');
  const ok = await confirmDialog({ title: 'Excluir etapa', confirmLabel: 'Excluir', danger: true, message: `Excluir a etapa “${stage.name}”? ${notes.join(' ')}` });
  if (!ok || state.stages[index] !== stage) return;
  const moved = affected();
  state.stages.splice(index, 1);
  if (stage.key === 'flip' && target.key !== 'cancelada') target.key = 'flip';
  moved.forEach(item => { item.axis = targetAxis; item.stage = target.name; recordStageEntry(item, 'etapa excluída'); });
  await saveState();
  renderAll();
  showToast('Etapa excluída.');
}
async function removeStageDays(index) {
  const stage = state.stages[index];
  if (!stage) return;
  const ok = await confirmDialog({ title: 'Remover prazo', confirmLabel: 'Remover', danger: true, message: `Remover o tempo esperado da etapa “${stage.name}”? Ela ficará sem limite.` });
  if (!ok || state.stages[index] !== stage) return;
  stage.days = 0;
  await saveState();
  renderAll();
  showToast('Prazo removido.');
}
function renderStages() {
  const groups = ['normal', 'juridico', 'manutencao'].map(axis => {
    const rows = stagesForAxis(axis).map(stage => {
      const index = state.stages.indexOf(stage);
      return `<div class="stage-setting"><i class="stage-setting-dot" style="background:${safeStageColor(stage.color)}"></i><strong class="stage-setting-name">${escapeHTML(stage.name)}</strong><span class="stage-setting-days">Tempo esperado: ${stage.days ? `${stage.days} ${stage.days === 1 ? 'dia' : 'dias'}` : 'sem limite'}</span><div class="table-actions" style="flex-wrap:wrap"><button class="button button-small" data-action="edit-stage" data-index="${index}">Editar</button>${stage.days ? `<button class="button button-small button-secondary" type="button" data-action="remove-stage-days" data-index="${index}">Remover prazo</button>` : ''}${canRemoveStage(stage) ? `<button class="button button-small button-danger" type="button" data-action="remove-stage" data-index="${index}">Excluir etapa</button>` : ''}</div></div>`;
    }).join('');
    return `<div class="stage-axis-group"><h3>${escapeHTML(AXES[axis].title)}</h3>${rows || '<div class="empty-state">Nenhuma etapa cadastrada.</div>'}</div>`;
  }).join('');
  document.getElementById('stageSettings').innerHTML = groups + `<form novalidate class="stage-add-form" id="stageForm"><input class="control" id="stageName" maxlength="45" placeholder="Nome da nova etapa" required><select class="control" id="stageAxis"><option value="normal">Fluxo normal</option><option value="juridico">Jurídico / Cobrança</option><option value="manutencao">Manutenção</option></select><input class="control" id="stageDays" type="number" min="0" max="365" placeholder="Dias" style="width:85px"><select class="control" id="stageColor"><option value="#4389d7">Azul</option><option value="#55a7db">Azul-claro</option><option value="#20a37d">Verde</option><option value="#d99a37">Amarelo</option><option value="#8664ce">Roxo</option><option value="#d85a64">Vermelho</option></select><button class="button button-primary" type="submit">＋ Adicionar etapa</button></form>`;
}
function renderTags() {
  document.getElementById('tagList').innerHTML = state.tags.length ? state.tags.map((tag, index) => {
    const usage = state.inspections.filter(item => (item.tags || []).includes(tag.name)).length;
    return `<div class="tag-manage-item"><div class="tag-manage-main">${tagChip(tag.name)}<span class="tag-category-label">${escapeHTML(tag.category || 'Geral')}</span><small>${usage} ${usage === 1 ? 'vistoria' : 'vistorias'}</small></div><div class="tag-manage-actions"><button class="button button-small" type="button" data-action="edit-tag" data-index="${index}">Editar</button><button class="tag-remove" type="button" data-action="remove-tag" data-index="${index}" aria-label="Remover etiqueta ${escapeHTML(tag.name)}">×</button></div></div>`;
  }).join('') : '<div class="empty-state">Nenhuma etiqueta cadastrada.</div>';
}
function renderNotifications() {
  const config = state.notificationConfig || DEFAULT_NOTIFICATION_CONFIG;
  const page = document.getElementById('page-notifications');
  if (!page) return;
  const unread = (state.notifications || []).filter(item => !item.read).length;
  const admin = Boolean(window.vistoimobi?.permissions?.can('manage_settings'));
  const activeInspections = state.inspections.filter(item => !isTerminalInspection(item));
  const permissionLabel = ('Notification' in window)
    ? (Notification.permission === 'granted' ? 'Permissão concedida' : Notification.permission === 'denied' ? 'Permissão bloqueada no navegador' : 'Permissão ainda não solicitada')
    : 'Recurso não suportado neste navegador';
  const settings = document.getElementById('notificationSettings');
  if (settings) {
    if (!admin) {
      settings.innerHTML = '<div class="hint-card"><strong>Acesso restrito</strong><span>Somente administradores podem configurar prazos e ativar ou desativar notificações.</span></div>';
    } else {
      settings.innerHTML = `
        <div class="notification-config-grid">
          <article class="panel">
            <div class="panel-heading"><div><h2>Regras gerais</h2><p>Aplicadas às novas vistorias cadastradas. Os avisos são gerados somente enquanto o site estiver aberto: não há agendador no servidor.</p></div><span class="status-pill ${config.enabled ? 'success' : 'neutral'}">${config.enabled ? 'Ativas' : 'Desativadas'}</span></div>
            <div class="panel-body form-stack">
              <label class="notification-toggle"><input type="checkbox" id="notificationMasterSwitch" ${config.enabled ? 'checked' : ''}><span><strong>Ativar sistema de notificações</strong><small>Desative para pausar todos os avisos automáticos.</small></span></label>
              <div class="form-grid notification-defaults">
                <div class="form-field"><label for="defaultExitDays">Prazo padrão — Saída (dias)</label><input class="control" type="number" min="1" max="365" id="defaultExitDays" value="${Number(config.defaultDaysByType?.Saída) || 30}"></div>
              </div>
              <div class="notification-rule-list"><div><strong>A cada 5 dias</strong><span>Lembretes recorrentes antes do vencimento, começando após os primeiros 5 dias.</span></div><div><strong>Todos os dias após vencer</strong><span>Um aviso diário até a vistoria ser concluída ou cancelada.</span></div></div>
              <button class="button button-primary" type="button" data-action="save-notification-config">Salvar regras gerais</button>
            </div>
          </article>
          <article class="panel">
            <div class="panel-heading"><div><h2>Notificações no dispositivo</h2><p>Alertas do navegador além da central do site.</p></div></div>
            <div class="panel-body form-stack">
              <div class="notification-permission"><span class="permission-dot ${config.browserNotifications && ('Notification' in window) && Notification.permission === 'granted' ? 'active' : ''}"></span><div><strong>${config.browserNotifications && ('Notification' in window) && Notification.permission === 'granted' ? 'Alertas do navegador ativados' : 'Alertas do navegador não ativados'}</strong><small>${escapeHTML(permissionLabel)}</small></div></div>
              <button class="button button-secondary" type="button" data-action="request-browser-notifications">Ativar notificações do navegador</button>
              <div class="form-field"><label for="notificationWhatsappPhone">WhatsApp da equipe (não integrado — apenas referência)</label><input class="control" id="notificationWhatsappPhone" type="tel" value="${escapeHTML(config.whatsappPhone || '')}" placeholder="Ex.: 55 44 99999-9999"></div>
              <p class="notification-integration-note"><strong>WhatsApp não integrado:</strong> nenhuma mensagem é enviada pelo WhatsApp. Os avisos existem apenas na central do site e, com permissão, como alertas do navegador, e são gerados enquanto o site estiver aberto.</p>
              <button class="button button-secondary" type="button" data-action="save-notification-config">Salvar telefone</button>
            </div>
          </article>
        </div>
        <article class="panel notification-watchlist">
          <div class="panel-heading"><div><h2>Prazos por vistoria</h2><p>Estenda a data limite ou desative os avisos de um registro específico.</p></div><span class="count-badge">${activeInspections.length}</span></div>
          <div class="table-wrap"><table class="data-table notification-table"><thead><tr><th>VISTORIA / IMÓVEL</th><th>EIXO</th><th>DATA LIMITE</th><th>RESTAM</th><th>NOTIFICAÇÕES</th><th></th></tr></thead><tbody>
            ${activeInspections.length ? activeInspections.map(item => {
              const remaining = daysBetween(localDateString(), item.due || localDateString());
              const left = remaining < 0 ? `${Math.abs(remaining)}d em atraso` : remaining === 0 ? 'Vence hoje' : `${remaining} dias`;
              return `<tr data-notification-row="${escapeHTML(item.id)}"><td><strong>${escapeHTML(item.id)}</strong><small class="notification-property">${escapeHTML(item.property || 'Imóvel')}</small></td><td>${escapeHTML(getAxisLabel(item.axis || 'normal'))}</td><td><input class="control notification-date" type="date" data-notification-due value="${escapeHTML(item.due || '')}" aria-label="Novo prazo da vistoria ${escapeHTML(item.id)}"></td><td><span class="${remaining < 0 ? 'overdue' : ''}">${left}</span></td><td><label class="inline-toggle"><input type="checkbox" data-notification-enabled ${item.notificationsEnabled === false ? '' : 'checked'}><span>${item.notificationsEnabled === false ? 'Desativadas' : 'Ativas'}</span></label></td><td><button class="button button-small button-secondary" type="button" data-action="save-inspection-notification">Salvar</button></td></tr>`;
            }).join('') : '<tr><td colspan="6"><div class="empty-state">Não há vistorias ativas para acompanhar.</div></td></tr>'}
          </tbody></table></div>
        </article>
        <div class="hint-card notification-admin-note"><strong>Permissões reais</strong><span>As regras acima valem para a sua organização e são aplicadas pelo servidor. Administradores configuram prazos e ativações; vistoriadores e revisores apenas consultam.</span></div>`;
    }
  }
  const feed = document.getElementById('notificationFeed');
  if (feed) {
    const notices = state.notifications || [];
    feed.innerHTML = notices.length ? notices.map(notice => {
      const date = notice.createdAt ? new Date(notice.createdAt).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' }) : '';
      const badge = notice.kind === 'overdue' ? 'Atrasada' : notice.kind === 'due-today' ? 'Vence hoje' : 'Lembrete';
      return `<article class="notification-event ${notice.read ? 'is-read' : 'is-unread'}"><div class="notification-event-mark ${notice.kind === 'overdue' ? 'danger' : notice.kind === 'due-today' ? 'warning' : ''}">${notice.kind === 'overdue' ? '<svg class="lucide-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>' : '<svg class="lucide-icon" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/></svg>'}</div><div class="notification-event-copy"><div class="notification-event-heading"><strong>${escapeHTML(notice.title || 'Notificação')}</strong><span class="notification-kind">${badge}</span></div><p>${escapeHTML(notice.message || '')}</p><small>${escapeHTML(date)} · ${escapeHTML(notice.inspectionId || '')}</small></div><div class="notification-event-actions">${!notice.read ? `<button class="button button-small button-secondary" type="button" data-action="mark-notification-read" data-id="${escapeHTML(notice.id)}">Marcar como lida</button>` : '<span class="read-label">Lida</span>'}<button class="button button-small button-quiet" type="button" data-action="edit-inspection" data-id="${escapeHTML(notice.inspectionId || '')}">Abrir vistoria</button></div></article>`;
    }).join('') : '<div class="empty-state">Nenhuma notificação foi gerada ainda. Os lembretes aparecerão aqui conforme os prazos das vistorias.</div>';
  }
  const unreadSummary = document.getElementById('notificationUnreadSummary');
  if (unreadSummary) unreadSummary.textContent = `${unread} ${unread === 1 ? 'não lida' : 'não lidas'}`;
  updateNotificationBadge();
}
// Contadores e avisos da barra lateral: ficam sempre atualizados, em qualquer página.
function renderSidebar() {
  const counter = document.getElementById('kanbanNavCount');
  if (counter) counter.textContent = state.inspections.filter(item => !isTerminalInspection(item)).length;
  updateNotificationBadge();
}
// Redesenha apenas a página visível; as demais são desenhadas ao serem abertas (goToPage).
function renderAll() {
  renderSidebar();
  PAGE_RENDERERS[currentPage]();
  renderDataStatus();
}
const SOFT_STAGE_COLORS = { '#367bd0': '#2b6777', '#55a7db': '#5b8f9c', '#d99a37': '#b4883f', '#8664ce': '#7b7394', '#20a37d': '#5e9a86', '#d85a64': '#a85f68', '#7890a6': '#7c8b85', '#4389d7': '#3f7486' };
function safeStageColor(color) {
  color = SOFT_STAGE_COLORS[String(color).toLowerCase()] || color;
  return /^#[0-9a-f]{6}$/i.test(color || '') ? color : '#4389d7';
}

let modalFocusReturn = null;
let modalSnapshot = '';
function snapshotModal(modal) {
  const values = [...modal.querySelectorAll('input, select, textarea')].map(field => field.type === 'checkbox' ? field.checked : field.value);
  return JSON.stringify([values, inspectionDraft?.rooms || null]);
}
async function requestCloseModals() {
  const modal = document.querySelector('.modal-backdrop:not(.hidden):not(#dialogModal)');
  if (modal && snapshotModal(modal) !== modalSnapshot) {
    const ok = await confirmDialog({ title: 'Descartar alterações?', message: 'O que foi preenchido e não foi salvo será perdido.', confirmLabel: 'Descartar', cancelLabel: 'Continuar editando', danger: true });
    if (!ok) return;
  }
  closeModals();
}
function openModal(id) {
  const modal = document.getElementById(id);
  modalFocusReturn = document.activeElement;
  modal.classList.remove('hidden');
  document.body.style.overflow = 'hidden';
  const firstField = modal.querySelector('.modal-body input:not([disabled]):not([type="hidden"]):not([type="checkbox"]), .modal-body select:not([disabled]), .modal-body textarea:not([disabled])');
  if (firstField) firstField.focus();
  modalSnapshot = snapshotModal(modal);
}
function closeModals() {
  if (dialogState.resolve) closeDialog(null);
  document.querySelectorAll('.modal-backdrop').forEach(modal => modal.classList.add('hidden'));
  document.body.style.overflow = '';
  if (modalFocusReturn && document.contains(modalFocusReturn) && typeof modalFocusReturn.focus === 'function') modalFocusReturn.focus();
  modalFocusReturn = null;
  editingInspectionId = null;
  editingPropertyId = null;
  inspectionDraft = null;
  pendingRoute = null;
}
// ===== Diálogos próprios (substituem prompt() e confirm() nativos) =====
const dialogState = { resolve: null, restoreFocus: null, config: null, inputs: {} };
function isDialogOpen() { return !document.getElementById('dialogModal').classList.contains('hidden'); }
function clearFieldError(input) {
  const holder = input.closest('.form-field') || input.parentElement;
  holder?.querySelectorAll('.field-error').forEach(node => node.remove());
  input.removeAttribute('aria-invalid');
  input.removeAttribute('aria-describedby');
}
function showFieldError(input, message, { focus = true } = {}) {
  clearFieldError(input);
  const holder = input.closest('.form-field') || input.parentElement;
  const error = document.createElement('small');
  error.className = 'field-error';
  error.setAttribute('role', 'alert');
  error.id = `${input.id || 'campo'}-erro`;
  error.textContent = message;
  holder.appendChild(error);
  input.setAttribute('aria-invalid', 'true');
  input.setAttribute('aria-describedby', error.id);
  if (focus && typeof input.focus === 'function') input.focus();
}
function showDialog(config) {
  return new Promise(resolve => {
    if (dialogState.resolve) closeDialog(null);
    dialogState.resolve = resolve;
    dialogState.config = config;
    dialogState.inputs = {};
    dialogState.restoreFocus = document.activeElement;
    document.getElementById('dialogTitle').textContent = config.title || '';
    const message = document.getElementById('dialogMessage');
    message.textContent = config.message || '';
    message.classList.toggle('hidden', !config.message);
    const holder = document.getElementById('dialogFields');
    holder.replaceChildren();
    holder.classList.toggle('hidden', !(config.fields || []).length);
    (config.fields || []).forEach(field => {
      const wrap = document.createElement('div');
      wrap.className = 'form-field form-field-full';
      const label = document.createElement('label');
      label.htmlFor = `dlg-${field.name}`;
      label.textContent = field.label + (field.required ? ' *' : '');
      const input = document.createElement(field.type === 'textarea' ? 'textarea' : 'input');
      input.className = 'control';
      input.id = `dlg-${field.name}`;
      if (field.type === 'textarea') input.rows = 3; else input.type = field.type || 'text';
      if (field.maxlength) input.maxLength = field.maxlength;
      if (field.min !== undefined) input.min = field.min;
      if (field.max !== undefined) input.max = field.max;
      if (field.placeholder) input.placeholder = field.placeholder;
      input.autocomplete = 'off';
      input.value = field.value ?? '';
      wrap.append(label, input);
      if (field.help) {
        const help = document.createElement('small');
        help.className = 'field-help';
        help.textContent = field.help;
        wrap.appendChild(help);
      }
      holder.appendChild(wrap);
      dialogState.inputs[field.name] = input;
    });
    const confirmButton = document.getElementById('dialogConfirm');
    confirmButton.textContent = config.confirmLabel || 'Confirmar';
    confirmButton.classList.toggle('button-danger', Boolean(config.danger));
    confirmButton.classList.toggle('button-primary', !config.danger);
    document.getElementById('dialogCancel').textContent = config.cancelLabel || 'Cancelar';
    document.getElementById('dialogModal').classList.remove('hidden');
    document.body.style.overflow = 'hidden';
    const first = Object.values(dialogState.inputs)[0];
    (first || (config.danger ? document.getElementById('dialogCancel') : confirmButton)).focus();
  });
}
function closeDialog(result) {
  const resolve = dialogState.resolve;
  dialogState.resolve = null;
  document.getElementById('dialogModal').classList.add('hidden');
  if (!document.querySelector('.modal-backdrop:not(.hidden)')) document.body.style.overflow = '';
  const target = dialogState.restoreFocus;
  dialogState.restoreFocus = null;
  if (target && document.contains(target) && typeof target.focus === 'function') target.focus();
  if (resolve) resolve(result);
}
function submitDialog(event) {
  event.preventDefault();
  const fields = dialogState.config?.fields || [];
  fields.forEach(field => clearFieldError(dialogState.inputs[field.name]));
  const values = {};
  for (const field of fields) {
    const input = dialogState.inputs[field.name];
    const value = input.value.trim();
    let message = '';
    if (field.required && !value) message = 'Preencha este campo.';
    else if (field.type === 'number' && value !== '') {
      const number = Number(value);
      if (!Number.isFinite(number)) message = 'Informe um número válido.';
      else if ((field.min !== undefined && number < field.min) || (field.max !== undefined && number > field.max)) message = `Informe um valor entre ${field.min ?? '−∞'} e ${field.max ?? '∞'}.`;
    }
    if (!message && field.mustEqual && value !== field.mustEqual) message = `Digite exatamente ${field.mustEqual} para confirmar.`;
    if (!message && typeof field.validate === 'function') message = field.validate(value) || '';
    if (message) { showFieldError(input, message); return; }
    values[field.name] = value;
  }
  closeDialog(fields.length ? values : true);
}
function confirmDialog(config) { return showDialog(config).then(result => Boolean(result)); }
function trapFocus(event) {
  const open = [...document.querySelectorAll('.modal-backdrop:not(.hidden)')].pop();
  if (!open) return;
  const focusables = [...open.querySelectorAll('a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled])')].filter(element => element.getClientRects().length);
  if (!focusables.length) return;
  const first = focusables[0];
  const last = focusables[focusables.length - 1];
  if (!open.contains(document.activeElement) || (event.shiftKey && document.activeElement === first)) { event.preventDefault(); (event.shiftKey ? last : first).focus(); }
  else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
}
function renderTagChoices(selected = []) {
  const container = document.getElementById('inspectionTagChoices');
  if (!state.tags.length) {
    container.innerHTML = '<span class="field-help">Nenhuma etiqueta criada. Você pode adicionar etiquetas em “Gerenciar etiquetas”.</span>';
    return;
  }
  container.innerHTML = TAG_CATEGORIES.map(category => {
    const categoryTags = state.tags.filter(tag => (tag.category || 'Geral') === category);
    if (!categoryTags.length) return '';
    const options = categoryTags.map(tag => {
      const checked = selected.includes(tag.name) ? 'checked' : '';
      const color = TAG_PALETTE.includes(tag.color) ? tag.color : 'blue';
      return `<label class="tag-option ${color}"><input type="checkbox" name="inspectionTags" value="${escapeHTML(tag.name)}" ${checked}><span>${escapeHTML(tag.name)}</span></label>`;
    }).join('');
    return `<div class="tag-choice-group"><strong>${escapeHTML(category)}</strong><div class="tag-choice-options">${options}</div></div>`;
  }).join('');
}
function createId(prefix = 'VIM') {
  const random = window.crypto?.randomUUID ? crypto.randomUUID().slice(0, 8).toUpperCase() : Math.random().toString(36).slice(2, 10).toUpperCase();
  return `${prefix}-${new Date().getFullYear()}-${random}`;
}
function defaultRooms() {
  const templates = {
    'Sala': ['Paredes', 'Teto', 'Piso', 'Porta', 'Janelas', 'Tomadas e interruptores', 'Iluminação'],
    'Cozinha': ['Paredes e revestimentos', 'Teto', 'Piso', 'Armários', 'Bancadas', 'Pia e torneira', 'Tomadas e iluminação'],
    'Quarto': ['Paredes', 'Teto', 'Piso', 'Porta', 'Janelas', 'Armários', 'Tomadas e iluminação'],
    'Banheiro': ['Paredes e revestimentos', 'Teto', 'Piso', 'Vaso sanitário', 'Pia e torneira', 'Box e chuveiro', 'Ventilação'],
    'Área de serviço': ['Paredes', 'Teto', 'Piso', 'Tanque e torneira', 'Ponto para máquina', 'Porta e janela'],
    'Varanda': ['Piso', 'Paredes', 'Guarda-corpo', 'Porta e janelas', 'Ralos'],
    'Área externa': ['Piso', 'Muros', 'Portões', 'Iluminação', 'Drenagem'],
    'Garagem': ['Piso', 'Paredes', 'Portão', 'Iluminação']
  };
  return Object.entries(templates).map(([name, items]) => ({
    name,
    items: items.map(item => ({ name: item, condition: 'Não verificado', note: '' }))
  }));
}
function renderPropertySelect(selected = '') {
  const select = document.getElementById('fProperty');
  select.innerHTML = '<option value="">Selecione um imóvel</option>' + state.properties.map(item => `<option value="${escapeHTML(item.id)}">${escapeHTML(item.name)}</option>`).join('');
  select.value = selected;
  updatePropertySummary();
}
function updatePropertySummary() {
  const property = state.properties.find(item => item.id === document.getElementById('fProperty').value);
  const summary = document.getElementById('propertySummary');
  if (!property) {
    summary.innerHTML = '<span class="summary-icon"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><polyline points="9 22 9 12 15 12 15 22"/></svg></span><span>Selecione um imóvel para visualizar os dados do cadastro.</span>';
    return;
  }
  const details = [
    property.contractCode && `Contrato: ${property.contractCode}`,
    property.building && `Edifício: ${property.building}`,
    property.apartment && `Unidade: ${property.apartment}`,
    property.tenant && `Locatário: ${property.tenant}`,
    property.landlord && `Locador: ${property.landlord}`,
    property.provider && `Prestador: ${property.provider}`
  ].filter(Boolean).join(' · ');
  summary.innerHTML = `<span class="summary-icon"><svg class="lucide-icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><polyline points="9 22 9 12 15 12 15 22"/></svg></span><span><strong>${escapeHTML(property.address || 'Endereço não informado')}</strong><small>${escapeHTML(property.type || 'Imóvel')}${details ? ` · ${escapeHTML(details)}` : ''}</small></span>`;
}
function renderStageSelect(selected = '', axis = 'normal') {
  const axisSelect = document.getElementById('fAxis');
  if (axisSelect) axisSelect.value = AXES[axis] ? axis : 'normal';
  const select = document.getElementById('fStage');
  const options = stagesForAxis(axis);
  select.innerHTML = options.map(stage => `<option value="${escapeHTML(stage.name)}">${escapeHTML(stage.name)}</option>`).join('');
  select.value = options.some(stage => stage.name === selected) ? selected : (options[0]?.name || defaultStageForAxis(axis));
}
function renderInspectionChecklist() {
  const container = document.getElementById('inspectionChecklist');
  const total = (inspectionDraft?.rooms || []).reduce((sum, room) => sum + (room.items || []).length, 0);
  const checked = (inspectionDraft?.rooms || []).reduce((sum, room) => sum + (room.items || []).filter(item => item.condition && item.condition !== 'Não verificado').length, 0);
  document.getElementById('checklistProgress').textContent = `${checked} de ${total} itens avaliados`;
  if (!inspectionDraft?.rooms?.length) {
    container.innerHTML = '<div class="empty-state">Nenhum ambiente. Use o campo abaixo para adicionar um ambiente.</div>';
    return;
  }
  container.innerHTML = inspectionDraft.rooms.map((room, roomIndex) => {
    const roomItems = (room.items || []).map((item, itemIndex) => {
      return `<div class="inspection-item-row">
        <div class="inspection-item-main"><div class="inspection-item-title"><strong>${escapeHTML(item.name)}</strong></div>
          <div class="inspection-item-controls"><label class="sr-only" for="condition-${roomIndex}-${itemIndex}">Condição de ${escapeHTML(item.name)}</label><select class="control condition-select" id="condition-${roomIndex}-${itemIndex}" data-room-index="${roomIndex}" data-item-index="${itemIndex}" data-field="condition"><option ${item.condition === 'Não verificado' ? 'selected' : ''}>Não verificado</option><option ${item.condition === 'Bom' ? 'selected' : ''}>Bom</option><option ${item.condition === 'Regular' ? 'selected' : ''}>Regular</option><option ${item.condition === 'Ruim' ? 'selected' : ''}>Ruim</option><option ${item.condition === 'Não se aplica' ? 'selected' : ''}>Não se aplica</option></select>
</div>
          <textarea class="control item-note" rows="2" maxlength="1000" placeholder="Observação deste item..." data-room-index="${roomIndex}" data-item-index="${itemIndex}" data-field="note">${escapeHTML(item.note || '')}</textarea>
        </div>
      </div>`;
    }).join('');
    return `<article class="room-card"><div class="room-card-header"><div><span class="room-number">${String(roomIndex + 1).padStart(2, '0')}</span><h4>${escapeHTML(room.name)}</h4><small>${(room.items || []).length} itens</small></div><div class="room-card-actions"><button type="button" class="button button-small" data-action="add-room-item" data-room-index="${roomIndex}">＋ Item</button><button type="button" class="room-remove" data-action="remove-room" data-room-index="${roomIndex}" title="Remover ambiente">×</button></div></div><div class="room-items">${roomItems}</div></article>`;
  }).join('');
}
async function removeRoom(index) {
  const draft = inspectionDraft;
  const room = draft?.rooms?.[index];
  if (!room) return;
  const filled = room.items.filter(item => item.condition && item.condition !== 'Não verificado').length;
  const ok = await confirmDialog({
    title: 'Remover ambiente', confirmLabel: 'Remover', danger: true,
    message: `Remover o ambiente “${room.name}”${filled ? ` e as ${filled} avaliações já registradas nele` : ''}?`
  });
  if (!ok || inspectionDraft !== draft || !draft.rooms.includes(room)) return;
  draft.rooms.splice(draft.rooms.indexOf(room), 1);
  renderInspectionChecklist();
}
function addRoom() {
  const input = document.getElementById('newRoomName');
  const name = input.value.trim();
  if (!name) { showToast('Informe o nome do ambiente.'); input.focus(); return; }
  if (inspectionDraft.rooms.some(room => room.name.toLocaleLowerCase('pt-BR') === name.toLocaleLowerCase('pt-BR'))) {
    showToast('Este ambiente já foi adicionado.'); return;
  }
  inspectionDraft.rooms.push({ name, items: ['Paredes', 'Teto', 'Piso', 'Portas e janelas', 'Instalações'].map(item => ({ name: item, condition: 'Não verificado', note: '' })) });
  input.value = '';
  renderInspectionChecklist();
}
async function addRoomItem(roomIndex) {
  const draft = inspectionDraft;
  const room = draft?.rooms?.[roomIndex];
  if (!room) return;
  const answer = await showDialog({
    title: 'Novo item de checklist', message: `Ambiente: ${room.name}`, confirmLabel: 'Adicionar',
    fields: [{ name: 'name', label: 'Nome do item', required: true, maxlength: 80, validate: value => room.items.some(item => item.name.toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR')) ? 'Este item já existe neste ambiente.' : '' }]
  });
  if (!answer || inspectionDraft !== draft || !draft.rooms.includes(room)) return;
  room.items.push({ name: answer.name, condition: 'Não verificado', note: '' });
  renderInspectionChecklist();
}
function syncAxisDetailsFields(axis, existing = null, property = null) {
  const legalSection = document.getElementById('juridicoDetails');
  const maintenanceSection = document.getElementById('manutencaoDetails');
  const showLegal = axis === 'juridico';
  const showMaintenance = axis === 'manutencao';
  legalSection.classList.toggle('hidden', !showLegal);
  maintenanceSection.classList.toggle('hidden', !showMaintenance);
  legalSection.querySelectorAll('input,select,textarea').forEach(field => { field.disabled = !showLegal; });
  maintenanceSection.querySelectorAll('input,select,textarea').forEach(field => { field.disabled = !showMaintenance; });
  const legal = existing?.legalDetails || {};
  document.getElementById('fLegalGuaranteeType').value = legal.guaranteeType || '';
  document.getElementById('fLegalGuarantorName').value = legal.guarantorName || '';
  document.getElementById('fLegalLawyerContact').value = legal.lawyerContact || '';
  document.getElementById('fLegalLawyerPhone').value = legal.lawyerPhone || '';
  document.getElementById('fLegalNotes').value = legal.notes || '';
  const maintenance = existing?.maintenanceDetails || {};
  document.getElementById('fMaintenanceIssue').value = maintenance.issue || '';
  document.getElementById('fMaintenanceService').value = maintenance.service || '';
  document.getElementById('fMaintenanceProvider').value = maintenance.provider || property?.provider || '';
  document.getElementById('fMaintenanceContact').value = maintenance.contact || '';
  document.getElementById('fMaintenanceDate').value = maintenance.scheduledDate || '';
  document.getElementById('fMaintenanceCost').value = maintenance.estimatedCost || '';
  document.getElementById('fMaintenanceNotes').value = maintenance.notes || '';
}
function openInspectionModal(id = null, presetProperty = '', routeDraft = null) {
  if (!state.properties.length) {
    showToast('Cadastre um imóvel na seção “Imóveis” antes de iniciar uma vistoria.');
    goToPage('properties');
    return;
  }
  editingInspectionId = id;
  pendingRoute = routeDraft;
  const form = document.getElementById('inspectionForm');
  form.reset();
  const existing = id ? state.inspections.find(item => item.id === id) : null;
  const activeAxis = routeDraft?.targetAxis || existing?.axis || 'normal';
  const targetStage = routeDraft?.targetStage || existing?.stage || defaultStageForAxis(activeAxis);
  document.getElementById('inspectionModalTitle').textContent = routeDraft
    ? `Encaminhar para ${getAxisLabel(activeAxis)}`
    : existing ? `Preencher vistoria · ${existing.id}` : 'Nova vistoria';
  renderPropertySelect(existing?.propertyId || presetProperty || '');
  document.getElementById('fVisitDate').value = existing?.visitDate || localDateString();
  document.getElementById('fOwner').value = existing?.owner || '';
  document.getElementById('fDue').value = existing?.due || dateOffsetFrom(document.getElementById('fVisitDate').value, configuredDaysForType('Saída'));
  document.getElementById('fObservations').value = existing?.observations ?? existing?.note ?? '';
  renderStageSelect(targetStage, activeAxis);
  renderTagChoices(existing?.tags || []);
  syncAxisDetailsFields(activeAxis, existing, state.properties.find(item => item.id === (existing?.propertyId || presetProperty)));
  inspectionDraft = { rooms: existing?.rooms?.length ? clone(existing.rooms) : defaultRooms() };
  renderInspectionChecklist();
  captureInspectionBaseline();
  openModal('inspectionModal');
}
// Valores dos campos validados quando o formulário abriu: em edição, só validamos o que a pessoa alterou,
// para não bloquear registros antigos (ex.: vistoria atrasada) cujos dados ela nem tocou.
let inspectionFormBaseline = {};
const VALIDATED_INSPECTION_FIELDS = ['fVisitDate', 'fDue', 'fMaintenanceDate', 'fLegalLawyerPhone', 'fMaintenanceContact', 'fMaintenanceCost'];
function captureInspectionBaseline() {
  inspectionFormBaseline = Object.fromEntries(VALIDATED_INSPECTION_FIELDS.map(id => [id, document.getElementById(id)?.value ?? '']));
}
async function saveInspection(event) {
  event.preventDefault();
  const byId = id => document.getElementById(id);
  const visitInput = byId('fVisitDate');
  const baseline = editingInspectionId ? inspectionFormBaseline : {};
  const changed = id => byId(id).value !== baseline[id];
  const ifChanged = (id, check) => [byId(id), value => (changed(id) ? check(value) : '')];
  const datesTouched = changed('fVisitDate') || changed('fDue');
  const inspectionFormValid = validateFields(byId('inspectionForm'), [
    ifChanged('fVisitDate', validateDateValue),
    [byId('fDue'), value => (changed('fDue') ? validateDateValue(value) : '') || (datesTouched && value && visitInput.value && value < visitInput.value ? 'O prazo não pode ser anterior à data da vistoria.' : '')],
    [byId('fMaintenanceDate'), value => (changed('fMaintenanceDate') ? validateDateValue(value) : '') || ((changed('fMaintenanceDate') || changed('fVisitDate')) && value && visitInput.value && value < visitInput.value ? 'A previsão não pode ser anterior à data da vistoria.' : '')],
    ifChanged('fLegalLawyerPhone', value => validateContact(value)),
    ifChanged('fMaintenanceContact', value => validateContact(value)),
    ifChanged('fMaintenanceCost', validateMoney)
  ]);
  if (!inspectionFormValid) { showToast('Corrija os campos destacados para salvar.'); return; }
  const property = state.properties.find(item => item.id === document.getElementById('fProperty').value);
  if (!property) { showToast('Selecione um imóvel cadastrado antes de salvar a vistoria.'); return; }
  const type = 'Saída';
  const selectedTags = [...document.querySelectorAll('input[name="inspectionTags"]:checked')].map(input => input.value);
  const observations = document.getElementById('fObservations').value.trim();
  const axis = document.getElementById('fAxis').value || 'normal';
  const previous = editingInspectionId ? state.inspections.find(item => item.id === editingInspectionId) : null;
  const routeHistory = Array.isArray(previous?.routeHistory) ? [...previous.routeHistory] : [];
  if (pendingRoute && pendingRoute.id === editingInspectionId) {
    routeHistory.push({ fromAxis: pendingRoute.fromAxis, fromStage: pendingRoute.fromStage, toAxis: pendingRoute.targetAxis, toStage: pendingRoute.targetStage, reason: pendingRoute.reason, at: new Date().toISOString() });
  }
  const legalDetails = axis === 'juridico' ? {
    guaranteeType: document.getElementById('fLegalGuaranteeType').value,
    guarantorName: document.getElementById('fLegalGuarantorName').value.trim(),
    lawyerContact: document.getElementById('fLegalLawyerContact').value.trim(),
    lawyerPhone: document.getElementById('fLegalLawyerPhone').value.trim(),
    notes: document.getElementById('fLegalNotes').value.trim()
  } : (previous?.legalDetails || {});
  const maintenanceDetails = axis === 'manutencao' ? {
    issue: document.getElementById('fMaintenanceIssue').value.trim(),
    service: document.getElementById('fMaintenanceService').value.trim(),
    provider: document.getElementById('fMaintenanceProvider').value.trim(),
    contact: document.getElementById('fMaintenanceContact').value.trim(),
    scheduledDate: document.getElementById('fMaintenanceDate').value,
    estimatedCost: normalizeMoney(document.getElementById('fMaintenanceCost').value.trim()),
    notes: document.getElementById('fMaintenanceNotes').value.trim()
  } : (previous?.maintenanceDetails || {});
  const entry = {
    propertyId: property.id,
    property: property.name,
    address: property.address,
    propertyType: property.type,
    type,
    axis,
    stage: document.getElementById('fStage').value || defaultStageForAxis(axis),
    owner: document.getElementById('fOwner').value.trim() || 'Não atribuído',
    visitDate: document.getElementById('fVisitDate').value,
    due: document.getElementById('fDue').value,
    observations,
    note: observations,
    routeHistory,
    lastRouteReason: pendingRoute?.reason || previous?.lastRouteReason || '',
    legalDetails,
    maintenanceDetails,
    notificationsEnabled: editingInspectionId ? (state.inspections.find(item => item.id === editingInspectionId)?.notificationsEnabled !== false) : true,
    notificationLastSentAt: editingInspectionId ? (state.inspections.find(item => item.id === editingInspectionId)?.notificationLastSentAt || '') : '',
    tags: selectedTags,
    rooms: clone(inspectionDraft?.rooms || []),
    updatedAt: new Date().toISOString()
  };
  if (editingInspectionId) {
    const index = state.inspections.findIndex(item => item.id === editingInspectionId);
    if (index >= 0) state.inspections[index] = { ...state.inspections[index], ...entry };
  } else {
    const id = createId('VIM');
    state.inspections.unshift({ id, ...entry, createdAt: new Date().toISOString() });
  }
  const savedInspection = editingInspectionId ? state.inspections.find(item => item.id === editingInspectionId) : state.inspections[0];
  if (savedInspection) recordStageEntry(savedInspection, !editingInspectionId ? 'criação' : (pendingRoute ? 'encaminhamento' : 'formulário'));
  const wasRoute = Boolean(pendingRoute);
  if (!(await saveState())) return;
  closeModals();
  renderAll();
  if (wasRoute) showToast(`Vistoria encaminhada para ${getAxisLabel(axis)} com os dados do módulo registrados.`);
  else showToast(editingInspectionId ? 'Vistoria atualizada e salva.' : 'Vistoria criada e salva.');
}
function openPropertyModal(propertyId = null) {
  editingPropertyId = propertyId;
  const form = document.getElementById('propertyForm');
  form.reset();
  const property = propertyId ? state.properties.find(item => item.id === propertyId) : null;
  document.getElementById('propertyModalTitle').textContent = property ? 'Editar imóvel' : 'Novo imóvel';
  document.getElementById('pContractCode').value = property?.contractCode || '';
  document.getElementById('pBuilding').value = property?.building || '';
  document.getElementById('pApartment').value = property?.apartment || '';
  document.getElementById('pTenant').value = property?.tenant || '';
  document.getElementById('pLandlord').value = property?.landlord || '';
  document.getElementById('pProvider').value = property?.provider || '';
  document.getElementById('pName').value = property?.name || '';
  document.getElementById('pAddress').value = property?.address || '';
  document.getElementById('pType').value = property?.type || 'Apartamento';
  openModal('propertyModal');
}
async function saveProperty(event) {
  event.preventDefault();
  const name = document.getElementById('pName').value.trim();
  const address = document.getElementById('pAddress').value.trim();
  const entry = {
    name, address, type: document.getElementById('pType').value,
    contractCode: document.getElementById('pContractCode').value.trim(),
    building: document.getElementById('pBuilding').value.trim(),
    apartment: document.getElementById('pApartment').value.trim(),
    tenant: document.getElementById('pTenant').value.trim(),
    landlord: document.getElementById('pLandlord').value.trim(),
    provider: document.getElementById('pProvider').value.trim()
  };
  const contractTaken = value => value && state.properties.some(item => item.id !== editingPropertyId && String(item.contractCode || '').toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR'));
  const valid = validateFields(document.getElementById('propertyForm'), [
    [document.getElementById('pName'), value => !value ? 'Informe a identificação do imóvel.' : state.properties.some(item => item.id !== editingPropertyId && item.name.toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR')) ? 'Já existe um imóvel com essa identificação.' : ''],
    [document.getElementById('pAddress'), value => value ? '' : 'Informe o endereço do imóvel.'],
    [document.getElementById('pContractCode'), value => contractTaken(value) ? 'Já existe um imóvel com este código de contrato.' : '']
  ]);
  if (!valid) return;
  if (editingPropertyId) {
    const property = state.properties.find(item => item.id === editingPropertyId);
    if (!property) { showToast('O imóvel não foi encontrado. Atualize a página e tente novamente.'); return; }
    Object.assign(property, entry); // o ID do imóvel nunca muda; o nome pode ser alterado livremente
    state.inspections.forEach(inspection => {
      if (inspection.propertyId === property.id) {
        inspection.property = name;
        inspection.address = address;
        inspection.propertyType = entry.type;
      }
    });
  } else {
    state.properties.push({ id: createId('IMV'), ...entry });
  }
  if (!(await saveState())) return;
  closeModals();
  if (currentPage === 'properties') setPropertiesListExpanded(true);
  renderAll();
  showToast(editingPropertyId ? 'Cadastro do imóvel atualizado.' : 'Imóvel cadastrado.');
}
async function moveStage(id, stageName) {
  const item = state.inspections.find(inspection => inspection.id === id);
  const axis = item?.axis || 'normal';
  if (!item || !stagesForAxis(axis).some(stage => stage.name === stageName)) return;
  item.stage = stageName;
  recordStageEntry(item, 'kanban');
  if (!(await saveState())) return;
  renderAll();
  showToast('Etapa da vistoria atualizada.');
}
async function reviewInspection(id, reviewStatus, notes = '') {
  // Only revisor or admin can review - uses RPC set_inspection_review
  const session = await window.vistoimobi?.auth?.getSession?.();
  if (!session?.user?.id) { showToast('Sessão inválida.'); return false; }

  // Cliente único, já autenticado: criar outro aqui perderia a sessão e o papel do usuário.
  const client = window.vistoimobi?.supabase;
  if (!client) { showToast('Cliente Supabase não disponível.'); return false; }

  const { error } = await client.rpc('set_inspection_review', {
    p_inspection_id: id,
    p_review_status: reviewStatus,
    p_notes: notes
  });

  if (error) {
    showToast('Erro ao revisar: ' + error.message);
    return false;
  }

  // Reload state to reflect the review
  const newState = await window.vistoimobi.data.loadState();
  Object.assign(state, newState);
  renderAll();
  showToast(reviewStatus === 'aprovado' ? 'Vistoria aprovada.' : 'Vistoria reprovada.');
  return true;
}
async function moveAxis(id, targetAxis) {
  const item = state.inspections.find(inspection => inspection.id === id);
  if (!item || !AXES[targetAxis]) return;
  const fromAxis = item.axis || 'normal';
  if (fromAxis === targetAxis) return;
  let targetStage = defaultStageForAxis(targetAxis);
  if (fromAxis === 'juridico' && targetAxis === 'normal') targetStage = stageNameByKey('execucao') || targetStage;
  if (fromAxis === 'manutencao' && targetAxis === 'normal') targetStage = stageNameByKey('finalizado') || targetStage;
  if (targetAxis !== 'normal' && !canRoute(item, targetAxis)) return;
  if (targetAxis === 'normal' && !['juridico', 'manutencao'].includes(fromAxis)) return;
  if (!stagesForAxis(targetAxis).some(stage => stage.name === targetStage)) targetStage = stagesForAxis(targetAxis)[0]?.name || targetStage;
  let cleanReason = 'Etapa excepcional concluída; vistoria retornou ao fluxo principal.';
  if (targetAxis !== 'normal') {
    const answer = await showDialog({
      title: `Encaminhar para ${getAxisLabel(targetAxis)}`, message: `${item.id} · ${item.property}`, confirmLabel: 'Continuar',
      fields: [{ name: 'reason', label: 'Motivo do encaminhamento', type: 'textarea', required: true, maxlength: 500, placeholder: 'Descreva por que a vistoria está sendo encaminhada.' }]
    });
    const current = state.inspections.find(inspection => inspection.id === id);
    if (!answer || !current || (current.axis || 'normal') !== fromAxis) return;
    cleanReason = answer.reason;
  }
  if (targetAxis === 'normal') {
    item.routeHistory = Array.isArray(item.routeHistory) ? item.routeHistory : [];
    item.routeHistory.push({ fromAxis, fromStage: item.stage, toAxis: targetAxis, toStage: targetStage, reason: cleanReason, at: new Date().toISOString() });
    item.lastRouteReason = cleanReason;
    item.axis = targetAxis;
    item.stage = targetStage;
    recordStageEntry(item, 'retorno ao fluxo');
    if (!(await saveState())) return;
    renderAll();
    showToast('Vistoria retornou ao fluxo normal.');
    return;
  }
  openInspectionModal(id, '', { id, fromAxis, fromStage: item.stage, targetAxis, targetStage, reason: cleanReason });
}
function resetTagForm() {
  editingTagIndex = null;
  document.getElementById('tagForm').reset();
  document.getElementById('newTagCategory').value = 'Geral';
  document.getElementById('tagFormTitle').textContent = 'Nova etiqueta';
  document.getElementById('tagSubmitButton').textContent = '＋ Criar etiqueta';
  document.getElementById('cancelTagEditButton').classList.add('hidden');
}
function startTagEdit(index) {
  const tag = state.tags[index];
  if (!tag) return;
  editingTagIndex = index;
  document.getElementById('newTagName').value = tag.name;
  document.getElementById('newTagCategory').value = TAG_CATEGORIES.includes(tag.category) ? tag.category : 'Geral';
  document.getElementById('newTagColor').value = TAG_PALETTE.includes(tag.color) ? tag.color : 'blue';
  document.getElementById('tagFormTitle').textContent = 'Editar etiqueta';
  document.getElementById('tagSubmitButton').textContent = 'Salvar alterações';
  document.getElementById('cancelTagEditButton').classList.remove('hidden');
  document.getElementById('newTagName').focus();
}
async function addTag(event) {
  event.preventDefault();
  const name = document.getElementById('newTagName').value.trim();
  const category = TAG_CATEGORIES.includes(document.getElementById('newTagCategory').value) ? document.getElementById('newTagCategory').value : 'Geral';
  const color = document.getElementById('newTagColor').value;
  const normalizedName = name.toLocaleLowerCase('pt-BR');
  const tagValid = validateFields(document.getElementById('tagForm'), [
    [document.getElementById('newTagName'), value => !value ? 'Informe o nome da etiqueta.' : state.tags.some((tag, index) => tag.name.toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR') && index !== editingTagIndex) ? 'Essa etiqueta já existe. Escolha outro nome.' : '']
  ]);
  if (!tagValid) return;
  const tagData = { name, category, color: TAG_PALETTE.includes(color) ? color : 'blue' };
  const isEdit = editingTagIndex !== null;
  if (isEdit) {
    const previousName = state.tags[editingTagIndex]?.name;
    if (!previousName) { resetTagForm(); showToast('A etiqueta não foi encontrada.'); return; }
    state.tags[editingTagIndex] = tagData;
    if (previousName !== name) {
      state.inspections.forEach(item => { item.tags = (item.tags || []).map(entry => entry === previousName ? name : entry); });
    }
  } else {
    state.tags.push(tagData);
  }
  resetTagForm();
  if (!(await saveState())) return;
  renderAll();
  showToast(isEdit ? 'Etiqueta atualizada. As vistorias vinculadas foram preservadas.' : 'Etiqueta criada e disponível para as vistorias.');
}
async function removeTag(index) {
  const tag = state.tags[index];
  if (!tag) return;
  const used = state.inspections.filter(item => (item.tags || []).includes(tag.name)).length;
  const ok = await confirmDialog({
    title: 'Remover etiqueta', confirmLabel: 'Remover', danger: true,
    message: `Remover a etiqueta “${tag.name}”?${used ? `\nEla será retirada de ${used} ${used === 1 ? 'vistoria' : 'vistorias'}.` : ''}`
  });
  if (!ok || state.tags[index] !== tag) return;
  state.tags.splice(index, 1);
  state.inspections.forEach(item => { item.tags = (item.tags || []).filter(name => name !== tag.name); });
  if (editingTagIndex === index) resetTagForm();
  else if (editingTagIndex !== null && editingTagIndex > index) editingTagIndex -= 1;
  if (!(await saveState())) return;
  renderAll();
  showToast('Etiqueta removida.');
}
async function addStage(event) {
  event.preventDefault();
  const name = document.getElementById('stageName').value.trim();
  const color = document.getElementById('stageColor').value;
  const axis = document.getElementById('stageAxis').value || 'normal';
  const stageValid = validateFields(document.getElementById('stageForm'), [
    [document.getElementById('stageName'), value => !value ? 'Informe o nome da etapa.' : state.stages.some(stage => stage.name.toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR')) ? 'Essa etapa já existe.' : ''],
    [document.getElementById('stageDays'), value => validateIntegerRange(value === '' ? '0' : value, 0, 365, 'o tempo esperado (0 = sem limite)')]
  ]);
  if (!stageValid) return;
  const days = Number(document.getElementById('stageDays').value || 0);
  const lastAxisIndex = state.stages.reduce((last, stage, index) => stage.axis === axis ? index : last, -1);
  state.stages.splice(lastAxisIndex >= 0 ? lastAxisIndex + 1 : state.stages.length, 0, { key: assignStageKeys([...state.stages, { axis, name, days, color }]).at(-1).key, axis, name, days, color: safeStageColor(color) });
  if (!(await saveState())) return;
  renderAll();
  showToast('Etapa adicionada ao Kanban.');
}
async function editStage(index) {
  const stage = state.stages[index];
  if (!stage) return;
  const answer = await showDialog({
    title: 'Editar etapa', message: AXES[stage.axis || 'normal']?.title || '', confirmLabel: 'Salvar',
    fields: [
      { name: 'name', label: 'Nome da etapa', value: stage.name, required: true, maxlength: 45, validate: value => state.stages.some((item, itemIndex) => itemIndex !== index && item.name.toLocaleLowerCase('pt-BR') === value.toLocaleLowerCase('pt-BR')) ? 'Já existe uma etapa com esse nome.' : '' },
      { name: 'days', label: 'Tempo esperado na etapa (dias)', type: 'number', value: stage.days, min: 0, max: 365, help: '0 = sem limite. Ao ultrapassar, o cartão é sinalizado como “Etapa excedida”.' }
    ]
  });
  if (!answer || state.stages[index] !== stage) return;
  const previousName = stage.name;
  stage.name = answer.name;
  stage.days = Math.max(0, Math.min(365, Math.round(Number(answer.days) || 0)));
  state.inspections.forEach(item => { if (item.stage === previousName) item.stage = stage.name; });
  if (!(await saveState())) return;
  renderAll();
  showToast('Etapa atualizada.');
}
function csvCell(value) {
  let text = String(value ?? '');
  if (/^[=+\-@\t\r]/.test(text)) text = `'${text}`; // evita execução de fórmulas ao abrir no Excel/Sheets
  return `"${text.replace(/"/g, '""')}"`;
}
function exportCSV(inspections = state.inspections, fileName = 'vistoimobi-relatorio.csv') {
  const rows = [
    ['Código da vistoria', 'Código do contrato', 'Edifício', 'Apartamento', 'Locatário', 'Locador', 'Prestador do imóvel', 'Imóvel', 'Endereço', 'Tipo de imóvel', 'Eixo do fluxo', 'Data da vistoria', 'Etapa', 'Responsável', 'Prazo', 'Situação', 'Tipo de fiador/garantia', 'Contato advogado', 'Contato advogado telefone/e-mail', 'Ocorrência manutenção', 'Serviço manutenção', 'Prestador manutenção', 'Contato prestador', 'Previsão manutenção', 'Orçamento manutenção', 'Etiquetas', 'Ambientes', 'Itens', 'Observações gerais', 'Entrou na etapa em', 'Dias na etapa', 'Tempo esperado na etapa (dias)'],
    ...inspections.map(item => { const property = getPropertyForInspection(item); const legal = item.legalDetails || {}; const maintenance = item.maintenanceDetails || {}; return [item.id, property.contractCode, property.building, property.apartment, property.tenant, property.landlord, property.provider, item.property, item.address, item.propertyType, getAxisLabel(item.axis || 'normal'), item.visitDate || '', item.stage, item.owner, item.due, getStatus(item).label, legal.guaranteeType, legal.lawyerContact, legal.lawyerPhone, maintenance.issue, maintenance.service, maintenance.provider, maintenance.contact, maintenance.scheduledDate, maintenance.estimatedCost, (item.tags || []).join(', '), (item.rooms || []).map(room => room.name).join(', '), (item.rooms || []).reduce((sum, room) => sum + (room.items || []).length, 0), item.observations || item.note || '', stageEnteredAt(item) ? localDateString(new Date(stageEnteredAt(item))) : '', daysInStage(item), stageLimitDays(item) || '']; })
  ];
  const csv = '\ufeff' + rows.map(row => row.map(csvCell).join(';')).join('\r\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement('a');
  anchor.href = url;
  anchor.download = fileName;
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  URL.revokeObjectURL(url);
  showToast('Relatório CSV exportado.');
}
// ===== Equipe e acessos =====
const TEAM_ROLES = [
  { value: 'admin', label: 'Administrador' },
  { value: 'vistoriador', label: 'Vistoriador' },
  { value: 'revisor', label: 'Revisor' }
];
const TEAM_STATUS_LABELS = { active: 'Ativo', pending: 'Pendente', inactive: 'Desativado' };
async function callTeamAdmin(body) {
  const client = window.vistoimobi?.supabase;
  if (!client) throw new Error('Cliente Supabase indisponível.');
  const { data, error } = await client.functions.invoke('team-admin', { body });
  if (!error) {
    if (data?.ok === false) throw new Error(data.error || 'Operação recusada pelo servidor.');
    return data?.data ?? {};
  }
  let message = error.message || 'Falha ao falar com o servidor.';
  try {
    const payload = await error.context?.json?.();
    if (payload?.error) message = payload.error;
    else if (payload?.message) message = payload.message;
  } catch (parseError) { /* resposta sem corpo JSON */ }
  throw new Error(message);
}
function teamMemberLabel(member) {
  return member.full_name || member.email || 'Membro sem identificação';
}
async function renderTeam() {
  const container = document.getElementById('teamMembersPanel');
  const list = document.getElementById('teamMemberList');
  const inviteArea = document.getElementById('teamInviteArea');
  if (!container || !list) return;
  const isAdmin = Boolean(window.vistoimobi?.permissions?.can('manage_team'));
  if (!isAdmin) {
    if (inviteArea) inviteArea.classList.add('hidden');
    list.innerHTML = '<div class="hint-card"><strong>Somente administradores</strong><span>Você pode consultar os perfis disponíveis, mas não gerenciar quem entra na organização. Peça a um administrador para convidar pessoas ou alterar permissões.</span></div>';
    return;
  }
  if (inviteArea) inviteArea.classList.remove('hidden');
  list.innerHTML = '<div class="empty-state">Carregando membros…</div>';
  try {
    const members = await callTeamAdmin({ action: 'list' });
    teamMembersCache = Array.isArray(members) ? members : [];
    list.innerHTML = teamMembersCache.length ? `<div class="table-wrap"><table class="data-table"><thead><tr><th>MEMBRO</th><th>PAPEL</th><th>SITUAÇÃO</th><th></th></tr></thead><tbody>${teamMembersCache.map(member => {
      const status = TEAM_STATUS_LABELS[member.status] || member.status || '—';
      const role = TEAM_ROLES.find(item => item.value === member.role)?.label || member.role || '—';
      const roleOptions = TEAM_ROLES.map(item => `<option value="${item.value}" ${item.value === member.role ? 'selected' : ''}>${item.label}</option>`).join('');
      const toggleLabel = member.status === 'active' ? 'Desativar' : member.status === 'pending' ? 'Cancelar convite' : 'Reativar';
      const toggleAction = member.status === 'inactive' ? 'enable' : 'disable';
      return `<tr data-member-id="${escapeHTML(member.user_id || '')}"><td><strong>${escapeHTML(teamMemberLabel(member))}</strong><small>${escapeHTML(member.email || '')}</small></td><td><select class="control" data-team-role="${escapeHTML(member.user_id || '')}" aria-label="Papel de ${escapeHTML(teamMemberLabel(member))}">${roleOptions}</select></td><td><span class="status-pill ${member.status === 'active' ? 'success' : member.status === 'pending' ? 'warning' : 'neutral'}">${escapeHTML(status)}</span></td><td><div class="table-actions"><button class="button button-small ${toggleAction === 'disable' ? 'button-danger-outline' : 'button-secondary'}" type="button" data-action="team-toggle-access" data-user-id="${escapeHTML(member.user_id || '')}" data-toggle="${toggleAction}">${toggleLabel}</button></div></td></tr>`;
    }).join('')}</tbody></table></div>` : '<div class="empty-state">Nenhum membro na organização ainda. Convide alguém pelo formulário acima.</div>';
  } catch (error) {
    list.innerHTML = `<div class="hint-card"><strong>Não foi possível carregar a equipe</strong><span>${escapeHTML(error.message)}</span></div>`;
  }
  await renderPendingSignups();
}
async function inviteMember(form) {
  if (!ensureOnline()) return;
  const email = form.querySelector('#teamInviteEmail')?.value.trim() || '';
  const role = form.querySelector('#teamInviteRole')?.value || '';
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) { showToast('Informe um e-mail válido.'); return; }
  if (!TEAM_ROLES.some(item => item.value === role)) { showToast('Escolha um papel válido.'); return; }
  const button = form.querySelector('button[type="submit"]');
  if (button) button.disabled = true;
  try {
    const result = await callTeamAdmin({ action: 'invite', email, role });
    form.reset();
    await renderTeam();
    showToast(result?.message || 'Convite enviado.');
  } catch (error) {
    showToast(error.message, 6000);
  } finally {
    if (button) button.disabled = false;
  }
}
async function setMemberRole(userId, role) {
  if (!ensureOnline()) return;
  if (!TEAM_ROLES.some(item => item.value === role)) { showToast('Papel inválido.'); return; }
  try {
    const result = await callTeamAdmin({ action: 'set_role', user_id: userId, role });
    await renderTeam();
    showToast(result?.message || 'Papel atualizado.');
  } catch (error) {
    showToast(error.message, 6000);
    await renderTeam();
  }
}
async function toggleMemberAccess(userId, toggle) {
  if (!ensureOnline()) return;
  const member = teamMembersCache.find(item => item.user_id === userId);
  const pending = member?.status === 'pending';
  const enabling = toggle === 'enable';
  const question = pending
    ? 'Cancelar o convite pendente deste membro?'
    : enabling ? 'Reativar o acesso deste membro à organização?' : 'Desativar o acesso deste membro à organização?';
  const ok = await confirmDialog({ title: enabling ? 'Reativar membro' : pending ? 'Cancelar convite' : 'Desativar membro', message: question, confirmLabel: enabling ? 'Reativar' : pending ? 'Cancelar convite' : 'Desativar', danger: !enabling });
  if (!ok) return;
  try {
    const result = await callTeamAdmin({ action: toggle, user_id: userId });
    await renderTeam();
    showToast(result?.message || (enabling ? 'Membro reativado.' : 'Membro desativado.'));
  } catch (error) {
    showToast(error.message, 6000);
    await renderTeam();
  }
}
let pendingSignupsCache = [];

/**
 * Renderiza a seção de solicitações pendentes de auto-cadastro.
 * Apenas administradores veem esta seção.
 */
async function renderPendingSignups() {
  const container = document.getElementById('pendingSignupsPanel');
  const list = document.getElementById('pendingSignupsList');
  if (!container || !list) return;
  const isAdmin = Boolean(window.vistoimobi?.permissions?.can('manage_team'));
  if (!isAdmin) {
    container.classList.add('hidden');
    return;
  }
  container.classList.remove('hidden');
  list.innerHTML = '<div class="empty-state">Carregando solicitações pendentes…</div>';
  try {
    const pendings = await callTeamAdmin({ action: 'list_pending' });
    pendingSignupsCache = Array.isArray(pendings) ? pendings : [];
    if (!pendingSignupsCache.length) {
      list.innerHTML = '<div class="empty-state">Nenhuma solicitação de cadastro pendente.</div>';
      return;
    }
    list.innerHTML = `<div class="table-wrap"><table class="data-table"><thead><tr><th>SOLICITANTE</th><th>E-MAIL</th><th>SOLICITADO EM</th><th></th></tr></thead><tbody>${pendingSignupsCache.map(item => {
      const requestedAt = item.created_at ? new Date(item.created_at).toLocaleString('pt-BR') : '—';
      return `<tr data-signup-id="${escapeHTML(item.user_id || '')}"><td><strong>${escapeHTML(item.full_name || item.email || 'Sem identificação')}</strong></td><td><small>${escapeHTML(item.email || '')}</small></td><td><small>${escapeHTML(requestedAt)}</small></td><td><div class="table-actions"><button class="button button-small button-primary" type="button" data-action="team-approve" data-user-id="${escapeHTML(item.user_id || '')}">Aprovar</button><button class="button button-small button-danger-outline" type="button" data-action="team-reject" data-user-id="${escapeHTML(item.user_id || '')}">Rejeitar</button></div></td></tr>`;
    }).join('')}</tbody></table></div>`;
  } catch (error) {
    list.innerHTML = `<div class="hint-card"><strong>Não foi possível carregar solicitações</strong><span>${escapeHTML(error.message)}</span></div>`;
  }
}

/**
 * Aprova um cadastro pendente, ativando a membership do usuário.
 */
async function approveSignup(userId) {
  if (!ensureOnline()) return;
  const ok = await confirmDialog({
    title: 'Aprovar cadastro',
    message: 'Deseja aprovar esta solicitação de cadastro? O usuário poderá entrar no sistema após a aprovação.',
    confirmLabel: 'Aprovar',
    danger: false
  });
  if (!ok) return;
  try {
    const result = await callTeamAdmin({ action: 'approve', user_id: userId });
    await renderTeam();
    await renderPendingSignups();
    showToast(result?.message || 'Cadastro aprovado.');
  } catch (error) {
    showToast(error.message, 6000);
  }
}

/**
 * Rejeita um cadastro pendente, removendo a membership e o profile.
 */
async function rejectSignup(userId) {
  if (!ensureOnline()) return;
  const ok = await confirmDialog({
    title: 'Rejeitar cadastro',
    message: 'Deseja rejeitar esta solicitação de cadastro? O usuário não conseguirá entrar no sistema.',
    confirmLabel: 'Rejeitar',
    danger: true
  });
  if (!ok) return;
  try {
    const result = await callTeamAdmin({ action: 'reject', user_id: userId });
    await renderTeam();
    await renderPendingSignups();
    showToast(result?.message || 'Cadastro rejeitado.');
  } catch (error) {
    showToast(error.message, 6000);
  }
}

// ===== Dados, backup e demonstração =====
function formatDateTime(iso) {
  const date = new Date(iso);
  return Number.isNaN(date.getTime()) ? '—' : date.toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' });
}
function hasDemoData() { return state.properties.some(item => item.demo) || state.inspections.some(item => item.demo); }
function hasOperationalData() { return state.properties.length > 0 || state.inspections.length > 0; }
function backupAgeDays() {
  const at = Date.parse(state.meta?.lastBackupAt || '');
  return Number.isFinite(at) ? Math.floor((Date.now() - at) / 86400000) : null;
}
function writeSafetyCopy() {
  if (!hasOperationalData()) return true; // nada a proteger: preserva a cópia anterior em vez de sobrescrevê-la com uma base vazia
  try { localStorage.setItem(SAFETY_KEY, JSON.stringify({ savedAt: new Date().toISOString(), data: state })); return true; }
  catch (error) { console.warn('Não foi possível gravar a cópia de segurança.', error); return false; }
}
function renderDataStatus() {
  const hasData = hasOperationalData();
  const age = backupAgeDays();
  const needsBackup = hasData && (age === null || age >= BACKUP_WARN_DAYS);
  const statusText = !hasData ? 'Nenhum dado cadastrado ainda.' : age === null ? 'Nenhum backup feito. Exporte uma cópia.' : `Último backup: ${formatDateTime(state.meta.lastBackupAt)}`;
  const sidebar = document.getElementById('backupStatus');
  if (sidebar) { sidebar.textContent = statusText; sidebar.classList.toggle('warn', needsBackup); }
  const info = document.getElementById('dataBackupInfo');
  if (info) { info.textContent = statusText + (needsBackup && age !== null ? ` (há ${age} dias)` : ''); info.classList.toggle('warn', needsBackup); }
  const storage = document.getElementById('dataStorageInfo');
  if (storage && currentPage === 'data') {
    const kb = Math.round(new Blob([JSON.stringify(state)]).size / 1024);
    storage.textContent = `${state.properties.length} imóveis · ${state.inspections.length} vistorias na organização · aprox. ${kb} KB carregados.`;
  }
  const restore = document.getElementById('restoreSafetyButton');
  if (restore) restore.classList.toggle('hidden', !localStorage.getItem(SAFETY_KEY));
  const loadDemo = document.getElementById('loadDemoButton');
  if (loadDemo) { loadDemo.disabled = hasData; loadDemo.title = hasData ? 'Disponível apenas com a base vazia.' : ''; }
  const removeDemo = document.getElementById('removeDemoButton');
  if (removeDemo) removeDemo.disabled = !hasDemoData();
  const notice = document.getElementById('dataNotice');
  if (!notice) return;
  if (hasDemoData()) {
    notice.innerHTML = '<div class="data-banner demo"><div><strong>Base de demonstração carregada</strong><span>Estes registros são fictícios. Remova-os quando quiser começar a usar o sistema com dados reais; o que você cadastrou por conta própria é mantido.</span></div><button class="button button-small button-secondary" type="button" data-action="remove-demo">Remover demonstração</button></div>';
  } else if (!hasData) {
    notice.innerHTML = '<div class="data-banner welcome"><div><strong>Bem-vindo ao VistoImobi</strong><span>Comece cadastrando o primeiro imóvel, restaure um backup ou carregue dados fictícios para conhecer o sistema.</span></div><div class="data-banner-actions"><button class="button button-small button-primary" type="button" data-action="new-property">＋ Cadastrar imóvel</button><button class="button button-small button-secondary" type="button" data-action="import-backup">Importar backup</button><button class="button button-small button-secondary" type="button" data-action="load-demo">Ver demonstração</button></div></div>';
  } else if (needsBackup) {
    notice.innerHTML = `<div class="data-banner warn"><div><strong>Faça um backup dos seus dados</strong><span>${age === null ? 'Ainda não há backup.' : `O último backup tem ${age} dias.`} Os dados estão na nuvem; o arquivo exportado é a sua garantia contra exclusões acidentais.</span></div><button class="button button-small button-primary" type="button" data-action="export-backup">⇩ Exportar backup</button></div>`;
  } else {
    notice.innerHTML = '';
  }
}
async function exportBackup() {
  state.meta.lastBackupAt = new Date().toISOString();
  await saveState();
  const payload = { app: 'VistoImobi', schemaVersion: SCHEMA_VERSION, exportedAt: state.meta.lastBackupAt, data: state };
  const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement('a');
  anchor.href = url;
  anchor.download = `vistoimobi-backup-${localDateString()}.json`;
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  renderDataStatus();
  showToast('Backup exportado. Guarde o arquivo em local seguro.');
}
async function importBackupFile(file) {
  if (!file) return;
  if (!ensureOnline()) return;
  if (file.size > BACKUP_MAX_BYTES) { showToast('Arquivo muito grande para ser um backup do VistoImobi.'); return; }
  let payload;
  try { payload = JSON.parse(await file.text()); }
  catch (error) { showToast('Arquivo inválido: não foi possível ler o JSON.'); return; }
  const data = payload && payload.app === 'VistoImobi' ? payload.data : payload;
  if (!data || typeof data !== 'object' || !Array.isArray(data.inspections) || !Array.isArray(data.properties)) {
    showToast('Este arquivo não parece ser um backup do VistoImobi.');
    return;
  }
  if (Number(payload.schemaVersion) > SCHEMA_VERSION) { showToast('Este backup foi criado por uma versão mais nova do sistema.'); return; }
  let next;
  try { next = normalizeState(clone(data)); }
  catch (error) { showToast('O conteúdo do backup está corrompido ou incompleto.'); return; }
  const session = await window.vistoimobi.auth.getSession();
  if (session?.role !== 'admin') { showToast('Somente administradores podem importar backups.'); return; }
  const message = `Importar backup com ${next.properties.length} imóveis e ${next.inspections.length} vistorias para a organização?\n\nOs registros são acrescentados aos dados atuais, preservando os IDs do arquivo; nada é apagado. A importação roda em uma única transação e repetir o mesmo arquivo não duplica registros.`;
  if (!(await confirmDialog({ title: 'Importar backup', message, confirmLabel: 'Importar' }))) return;
  const envelope = payload && payload.app === 'VistoImobi'
    ? payload
    : { app: 'VistoImobi', schemaVersion: SCHEMA_VERSION, exportedAt: new Date().toISOString(), data };
  let result;
  try { result = await window.vistoimobi.data.importBackup(envelope); }
  catch (error) { result = { success: false, message: error.message }; }
  if (!result?.success) { showToast(result?.message || 'Falha ao importar o backup.', 7000); return; }
  state = await window.vistoimobi.data.loadState();
  renderAll();
  await runNotificationScheduler();
  showToast(`Backup importado: ${result.inserted || 0} registros inseridos${result.duplicate ? ' (arquivo já importado; nada duplicado)' : ''}.`, 6000);
}
async function restoreSafetyCopy() {
  let saved;
  try { saved = JSON.parse(localStorage.getItem(SAFETY_KEY) || 'null'); } catch (error) { saved = null; }
  if (!saved?.data) { showToast('Nenhuma cópia de segurança disponível.'); return; }
  if (!(await confirmDialog({ title: 'Restaurar cópia de segurança', message: `Restaurar a cópia de ${formatDateTime(saved.savedAt)}? Os dados atuais serão substituídos.`, confirmLabel: 'Restaurar', danger: true }))) return;
  try { state = normalizeState(saved.data); } catch (error) { showToast('A cópia de segurança está corrompida.'); return; }
  localStorage.removeItem(SAFETY_KEY);
  await saveState();
  renderAll();
  showToast('Cópia de segurança restaurada.');
}
async function loadDemoData() {
  if (hasOperationalData()) { showToast('A demonstração só pode ser carregada com a base vazia.'); return; }
  const demo = clone(DEMO_DATA);
  demo.properties.forEach(item => { item.demo = true; });
  demo.inspections.forEach(item => { item.demo = true; });
  state = normalizeState({ ...clone(state), properties: demo.properties, inspections: demo.inspections });
  await saveState();
  renderAll();
  await runNotificationScheduler();
  showToast('Dados de demonstração carregados.');
}
async function removeDemoData() {
  if (!hasDemoData()) return;
  if (!(await confirmDialog({ title: 'Remover demonstração', message: 'Remover somente os registros de demonstração? O que você cadastrou por conta própria será mantido.', confirmLabel: 'Remover demonstração', danger: true }))) return;
  writeSafetyCopy();
  state.inspections = state.inspections.filter(item => !item.demo);
  const inUse = new Set(state.inspections.map(item => item.propertyId));
  state.properties = state.properties.filter(item => !item.demo || inUse.has(item.id));
  state.properties.forEach(item => { delete item.demo; });
  const remaining = new Set(state.inspections.map(item => item.id));
  state.notifications = state.notifications.filter(item => remaining.has(item.inspectionId));
  await saveState();
  renderAll();
  showToast('Dados de demonstração removidos.');
}
async function clearAllData() {
  if (!hasOperationalData() && !state.notifications.length) { showToast('Não há dados para apagar.'); return; }
  const answer = await showDialog({
    title: 'Apagar todos os dados', confirmLabel: 'Apagar definitivamente', danger: true,
    message: `Apagar ${state.properties.length} imóveis, ${state.inspections.length} vistorias e todos os avisos da organização na nuvem?\nIsso vale para toda a equipe. Etapas, etiquetas e configurações de prazo serão mantidas.`,
    fields: [{ name: 'confirm', label: 'Para confirmar, digite APAGAR', required: true, mustEqual: 'APAGAR', placeholder: 'APAGAR' }]
  });
  if (!answer) return;
  writeSafetyCopy();
  state.properties = [];
  state.inspections = [];
  state.archivedEntries = [];
  state.notifications = [];
  await saveState();
  renderAll();
  showToast('Dados apagados da organização. Você ainda pode restaurar a cópia de segurança em “Dados e backup”.');
}
function renderDataPage() {
  legacyBackupDownloaded = false; // cada entrada na página exige um novo download antes de importar
  renderLegacyPanel();
  renderDataStatus();
}
function readLegacyLocal() {
  // O app pré-nuvem gravava o estado em vistoimobi_data_v1; backups manuais ficavam em vistoimobi_backup_v1.
  for (const key of [STORAGE_KEY, LEGACY_BACKUP_KEY]) {
    let raw = null;
    try { raw = localStorage.getItem(key); } catch (error) { raw = null; }
    if (!raw) continue;
    try {
      const legacy = parseLegacyBackup(raw);
      const { counts } = legacy;
      // Estado padrão recém-inicializado (só etapas de fábrica) não é dado a migrar.
      if (!counts.properties && !counts.inspections && !counts.tags && !counts.archivedEntries) continue;
      return { ...legacy, key, raw };
    } catch (error) { return { error: error.message, key, raw }; }
  }
  return null;
}
function renderLegacyPanel() {
  const info = document.getElementById('legacyInfo');
  const download = document.getElementById('legacyDownloadButton');
  const importButton = document.getElementById('legacyImportButton');
  const clear = document.getElementById('legacyClearButton');
  const result = document.getElementById('legacyResult');
  if (!info || !download || !importButton || !clear) return;
  const legacy = readLegacyLocal();
  if (result) result.textContent = legacyImportResult?.message || '';
  if (!legacy) {
    info.textContent = 'Nenhum dado local encontrado neste navegador.';
    download.disabled = true;
    importButton.disabled = true;
    clear.classList.add('hidden');
    return;
  }
  if (legacy.error) {
    info.textContent = 'Há dados locais, mas não são um backup válido: ' + legacy.error;
    download.disabled = false;
    importButton.disabled = true;
    clear.classList.add('hidden');
    return;
  }
  const { counts } = legacy;
  info.textContent = `${counts.properties} imóveis · ${counts.inspections} vistorias · ${counts.stages} etapas · ${counts.tags} etiquetas neste navegador.`;
  download.disabled = false;
  importButton.disabled = !legacyBackupDownloaded;
  importButton.title = legacyBackupDownloaded ? '' : 'Baixe a cópia de segurança antes de importar.';
  clear.classList.toggle('hidden', !legacyImportResult?.ok);
}
function downloadLegacyBackup() {
  const legacy = readLegacyLocal();
  if (!legacy || legacy.error) { showToast('Não há dados locais para baixar.'); return; }
  const envelope = { app: 'VistoImobi', schemaVersion: SCHEMA_VERSION, exportedAt: new Date().toISOString(), data: legacy.data };
  const url = URL.createObjectURL(new Blob([JSON.stringify(envelope, null, 2)], { type: 'application/json' }));
  const anchor = document.createElement('a');
  anchor.href = url;
  anchor.download = `vistoimobi-dados-locais-${localDateString()}.json`;
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  legacyBackupDownloaded = true;
  renderLegacyPanel();
  showToast('Cópia baixada. Agora você pode importar para a nuvem.');
}
async function importLegacyData() {
  if (!ensureOnline()) return;
  const legacy = readLegacyLocal();
  if (!legacy || legacy.error) { showToast('Não há dados locais válidos para importar.'); return; }
  if (!legacyBackupDownloaded) { showToast('Baixe a cópia dos dados locais antes de importar.'); return; }
  const session = await window.vistoimobi.auth.getSession();
  if (session?.role !== 'admin') { showToast('Somente administradores podem importar dados.'); return; }
  const { counts } = legacy;
  const ok = await confirmDialog({
    title: 'Importar dados deste navegador', confirmLabel: 'Importar para a nuvem',
    message: `Importar ${counts.properties} imóveis e ${counts.inspections} vistorias para a organização na nuvem?\nA importação ocorre em uma única transação: se algo falhar, nada é gravado. Repetir a mesma importação não duplica registros.`
  });
  if (!ok) return;
  legacyImportResult = { ok: false, message: 'Importando…' };
  renderLegacyPanel();
  const payload = { app: 'VistoImobi', schemaVersion: SCHEMA_VERSION, exportedAt: new Date().toISOString(), data: legacy.data };
  let result;
  try { result = await window.vistoimobi.data.importBackup(payload); }
  catch (error) { result = { success: false, message: error.message }; }
  if (!result?.success) {
    legacyImportResult = { ok: false, message: `Falhou: ${result?.message || 'erro desconhecido'}. Nada foi apagado deste navegador.` };
    renderLegacyPanel();
    showToast(legacyImportResult.message, 7000);
    return;
  }
  try { localStorage.setItem(LEGACY_IMPORTED_KEY, '1'); } catch (error) { /* apenas um marcador, sem dados */ }
  legacyImportResult = {
    ok: true,
    message: `Importação concluída${result.duplicate ? ' (backup já importado; nada duplicado)' : ''}: ${result.inserted || 0} registros inseridos. Os dados locais continuam aqui até você apagá-los.`
  };
  state = await window.vistoimobi.data.loadState();
  renderAll();
  renderLegacyPanel();
  showToast('Dados importados para a nuvem.');
}
async function clearLegacyData() {
  if (!readLegacyLocal()) { showToast('Não há dados locais para apagar.'); return; }
  if (!legacyImportResult?.ok) { showToast('Importe para a nuvem antes de apagar os dados locais.'); return; }
  const ok = await confirmDialog({
    title: 'Apagar dados locais', confirmLabel: 'Apagar dados locais', danger: true,
    message: 'Apagar os dados antigos deste navegador? Eles já foram importados para a nuvem e a cópia baixada continua no seu computador.'
  });
  if (!ok) return;
  try {
    localStorage.removeItem(LEGACY_BACKUP_KEY);
    localStorage.removeItem(STORAGE_KEY);
    localStorage.removeItem(SAFETY_KEY);
  } catch (error) { showToast('Não foi possível apagar os dados locais.'); return; }
  legacyImportResult = { ok: true, message: 'Dados locais apagados. A nuvem continua com os registros importados.' };
  renderLegacyPanel();
  showToast('Dados locais apagados.');
}
let globalSearchActive = false;
function handleGlobalSearch(value) {
  const query = String(value || '').trim();
  const listSearch = document.getElementById('listSearch');
  if (!query) {
    // Campo vazio: remove o filtro que a busca global aplicou, sem tirar a pessoa da tela atual.
    if (globalSearchActive) {
      globalSearchActive = false;
      listSearch.value = '';
      if (currentPage === 'inspections') renderInspectionTable();
    }
    return;
  }
  globalSearchActive = true;
  listSearch.value = query;
  if (currentPage !== 'inspections') goToPage('inspections'); else renderInspectionTable();
}

// Ações da interface: delegação de eventos para manter o HTML limpo.
document.addEventListener('click', event => {
  const actionElement = event.target.closest('[data-action]');
  if (!actionElement) {
    if (event.target.id === 'dialogModal') closeDialog(null);
    else if (event.target.classList.contains('modal-backdrop')) requestCloseModals();
    return;
  }
  const action = actionElement.dataset.action;
  switch (action) {
    case 'toggle-theme': applyTheme(document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark'); break;
    case 'toggle-section': {
      const open = actionElement.getAttribute('aria-expanded') !== 'true';
      actionElement.setAttribute('aria-expanded', String(open));
      if (actionElement.dataset.target === 'kanbanBoard') { showAllModules = open; renderKanban(); }
      else document.getElementById(actionElement.dataset.target).classList.toggle('hidden', !open);
      break;
    }
    case 'toggle-filter-panel': {
      const targetId = actionElement.dataset.target;
      const panel = document.getElementById(targetId);
      if (panel) setFilterPanelExpanded(targetId, panel.classList.contains('hidden'));
      break;
    }
    case 'toggle-properties-list': {
      const panel = document.getElementById('propertyListContent');
      if (panel) setPropertiesListExpanded(panel.classList.contains('hidden'));
      break;
    }
    case 'new-inspection': openInspectionModal(); break;
    case 'edit-inspection': openInspectionModal(actionElement.dataset.id); break;
    case 'new-property': openPropertyModal(); break;
    case 'edit-property': openPropertyModal(actionElement.dataset.id); break;
    case 'kanban-view-board': setKanbanView('board'); break;
    case 'kanban-view-table': setKanbanView('table'); break;
    case 'sort-kanban': { const key = actionElement.dataset.sort; if (kanbanSort.key === key) kanbanSort.direction = kanbanSort.direction === 'asc' ? 'desc' : 'asc'; else { kanbanSort.key = key; kanbanSort.direction = 'asc'; } renderKanban(); break; }
    case 'clear-kanban-filters': { ['kanAxis','kanBuilding','kanTag'].forEach(id => document.getElementById(id).value = ''); document.getElementById('kanContract').value = ''; renderKanban(); break; }
    case 'close-modal': requestCloseModals(); break;
    case 'go-inspections': goToPage('inspections'); break;
    case 'export-csv': exportCSV(); break;
    case 'export-backup': exportBackup(); break;
    case 'import-backup': document.getElementById('backupFileInput').click(); break;
    case 'restore-safety': restoreSafetyCopy(); break;
    case 'legacy-download': downloadLegacyBackup(); break;
    case 'legacy-import': importLegacyData(); break;
    case 'legacy-clear': clearLegacyData(); break;
    case 'team-toggle-access': toggleMemberAccess(actionElement.dataset.userId, actionElement.dataset.toggle); break;
    case 'team-approve': approveSignup(actionElement.dataset.userId); break;
    case 'team-reject': rejectSignup(actionElement.dataset.userId); break;
    case 'load-demo': loadDemoData(); break;
    case 'remove-demo': removeDemoData(); break;
    case 'clear-all-data': clearAllData(); break;
    case 'go-data': goToPage('data'); break;
    case 'export-report-csv': exportReportCSV(); break;
    case 'clear-report-filters': clearReportFilters(); break;
    case 'sort-report': { const key = actionElement.dataset.sort; if (reportSort.key === key) reportSort.direction = reportSort.direction === 'asc' ? 'desc' : 'asc'; else { reportSort.key = key; reportSort.direction = 'asc'; } renderReports(); break; }
    case 'save-notification-config': saveNotificationConfig(); break;
    case 'request-browser-notifications': requestBrowserNotifications(); break;
    case 'save-inspection-notification': saveInspectionNotificationSettings(actionElement); break;
    case 'mark-notification-read': markNotificationRead(actionElement.dataset.id); break;
    case 'mark-all-notifications-read': markAllNotificationsRead(); break;
    case 'remove-tag': removeTag(Number(actionElement.dataset.index)); break;
    case 'edit-tag': startTagEdit(Number(actionElement.dataset.index)); break;
    case 'cancel-tag-edit': resetTagForm(); break;
    case 'clear-dashboard-search': { ['dashboardSearch','dashboardSearchAxis','dashboardSearchStatus'].forEach(id => document.getElementById(id).value = ''); renderDashboardSearch(); break; }
    case 'remove-stage': removeStage(Number(actionElement.dataset.index)); break;
    case 'remove-stage-days': removeStageDays(Number(actionElement.dataset.index)); break;
    case 'edit-stage': editStage(Number(actionElement.dataset.index)); break;
    case 'route-juridico': moveAxis(actionElement.dataset.id, 'juridico'); break;
    case 'route-manutencao': moveAxis(actionElement.dataset.id, 'manutencao'); break;
    case 'return-from-juridico': moveAxis(actionElement.dataset.id, 'normal'); break;
    case 'return-from-manutencao': moveAxis(actionElement.dataset.id, 'normal'); break;
    case 'new-inspection-for-property': openInspectionModal(null, actionElement.dataset.id); break;
    case 'add-room': addRoom(); break;
    case 'add-room-item': addRoomItem(Number(actionElement.dataset.roomIndex)); break;
    case 'remove-room': removeRoom(Number(actionElement.dataset.roomIndex)); break;
    default: break;
  }
});
document.addEventListener('change', event => {
  const target = event.target;
  const actionElement = target.closest('[data-action="move-stage"]');
  if (actionElement) moveStage(actionElement.dataset.id, actionElement.value);
  if (target.matches('[data-team-role]')) setMemberRole(target.dataset.teamRole, target.value);
  if (target.id === 'fAxis') {
    renderStageSelect(defaultStageForAxis(target.value), target.value);
  }
  if (target.id === 'fProperty') updatePropertySummary();
  if (target.id === 'fVisitDate' && !editingInspectionId) {
    document.getElementById('fDue').value = dateOffsetFrom(target.value, configuredDaysForType('Saída'));
  }
  if (target.matches('[data-field="condition"]')) {
    const room = inspectionDraft?.rooms?.[Number(target.dataset.roomIndex)];
    const item = room?.items?.[Number(target.dataset.itemIndex)];
    if (item) item.condition = target.value;
    const checked = inspectionDraft.rooms.reduce((sum, row) => sum + row.items.filter(entry => entry.condition && entry.condition !== 'Não verificado').length, 0);
    const total = inspectionDraft.rooms.reduce((sum, row) => sum + row.items.length, 0);
    document.getElementById('checklistProgress').textContent = `${checked} de ${total} itens avaliados`;
  }
});
document.addEventListener('input', event => {
  const target = event.target;
  if (target.matches('[data-field="note"]')) {
    const room = inspectionDraft?.rooms?.[Number(target.dataset.roomIndex)];
    const item = room?.items?.[Number(target.dataset.itemIndex)];
    if (item) item.note = target.value;
  }
});
document.querySelectorAll('.nav-item').forEach(button => button.addEventListener('click', () => goToPage(button.dataset.page)));
['inspectionForm', 'propertyForm', 'tagForm', 'dialogForm'].forEach(id => { document.getElementById(id).noValidate = true; });
['fVisitDate', 'fDue', 'fMaintenanceDate'].forEach(id => { const input = document.getElementById(id); input.min = '2000-01-01'; input.max = '2100-12-31'; });
document.getElementById('dialogForm').addEventListener('submit', submitDialog);
document.getElementById('dialogCancel').addEventListener('click', () => closeDialog(null));
document.getElementById('dialogClose').addEventListener('click', () => closeDialog(null));
document.addEventListener('input', event => { if (event.target.getAttribute?.('aria-invalid') === 'true') clearFieldError(event.target); });
document.addEventListener('change', event => { if (event.target.getAttribute?.('aria-invalid') === 'true') clearFieldError(event.target); });
document.getElementById('backupFileInput').addEventListener('change', event => { importBackupFile(event.target.files[0]); event.target.value = ''; });
document.getElementById('inspectionForm').addEventListener('submit', saveInspection);
document.getElementById('propertyForm').addEventListener('submit', saveProperty);
document.getElementById('tagForm').addEventListener('submit', addTag);
['dashboardSearch'].forEach(id => document.getElementById(id).addEventListener('input', debounce(renderDashboardSearch, 200)));
['dashboardSearchAxis','dashboardSearchStatus'].forEach(id => document.getElementById(id).addEventListener('change', renderDashboardSearch));
document.addEventListener('submit', event => {
  if (event.target.id === 'stageForm') addStage(event);
  if (event.target.id === 'teamInviteForm') { event.preventDefault(); inviteMember(event.target); }
});
['kanAxis', 'kanBuilding', 'kanTag'].forEach(id => document.getElementById(id).addEventListener('change', renderKanban));
document.getElementById('kanContract').addEventListener('input', debounce(renderKanban, 200));
document.getElementById('listSearch').addEventListener('input', debounce(renderInspectionTable, 200));
['propertySearch'].forEach(id => document.getElementById(id).addEventListener('input', debounce(renderProperties, 200)));
['reportAxis','reportStage','reportStatus','reportBuilding'].forEach(id => document.getElementById(id).addEventListener('change', renderReports));
['reportSearch','reportContract'].forEach(id => document.getElementById(id).addEventListener('input', debounce(renderReports, 200)));
const debouncedGlobalSearch = debounce(value => handleGlobalSearch(value), 250);
document.getElementById('globalSearch').addEventListener('input', event => debouncedGlobalSearch(event.target.value));
document.getElementById('globalSearch').addEventListener('keydown', event => {
  if (event.key === 'Enter') { event.preventDefault(); handleGlobalSearch(event.target.value); }
  if (event.key === 'Escape') { event.target.value = ''; handleGlobalSearch(''); event.target.blur(); }
});
document.addEventListener('keydown', event => {
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
    event.preventDefault();
    document.getElementById('globalSearch').focus();
  }
  if (event.key === 'Escape') { if (isDialogOpen()) closeDialog(null); else requestCloseModals(); }
  if (event.key === 'Tab') trapFocus(event);
});
// Sincronização entre abas e dispositivos vem do realtime do Supabase (js/bootstrap.js),
// não mais do evento "storage": os dados da organização não ficam no localStorage.
window.addEventListener('online', updateConnectionStatus);
window.addEventListener('offline', updateConnectionStatus);

// Cache da interface para permitir reabertura offline após a primeira visita em hospedagem compatível.
if ('serviceWorker' in navigator && /^https?:$/.test(location.protocol)) {
  const hadController = Boolean(navigator.serviceWorker.controller);
  // Uma nova versão do app assumiu o controle: avisa para recarregar e usar o código atualizado.
  navigator.serviceWorker.addEventListener('controllerchange', () => {
    if (hadController) showToast('Nova versão do VistoImobi disponível. Recarregue a página para atualizar.', 8000);
  });
  window.addEventListener('load', () => navigator.serviceWorker.register('./sw.js').catch(error => console.warn('Service Worker indisponível:', error)));
}
// Atalhos do app instalado (?page=kanban, ?action=new-inspection).
function handleLaunchParams() {
  const params = new URLSearchParams(location.search);
  const page = params.get('page');
  const action = params.get('action');
  if (!page && !action) return;
  if (page && page in PAGE_RENDERERS) goToPage(page);
  if (action === 'new-inspection') openInspectionModal();
  history.replaceState(null, '', location.pathname + location.hash);
}

initializeTheme();
updateConnectionStatus();
renderAll();
handleLaunchParams();
runNotificationScheduler();
window.setInterval(runNotificationScheduler, 60 * 1000);
window.addEventListener('focus', runNotificationScheduler);
document.addEventListener('visibilitychange', () => { if (!document.hidden) runNotificationScheduler(); });
