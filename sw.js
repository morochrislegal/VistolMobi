// Service Worker do VistoImobi.
// Estratégia: REDE PRIMEIRO para os arquivos do app (sempre pega a versão mais nova quando há internet)
// e CACHE como reserva quando estiver offline ou a rede demorar demais.
// O cache guarda apenas o shell do app. Respostas do Supabase (outra origem) não são
// interceptadas nem guardadas: sem internet o app abre em modo somente leitura.
const CACHE_NAME = 'vistoimobi-shell-20261216';
const NETWORK_TIMEOUT_MS = 4000;
const APP_FILES = [
  './', './index.html', './styles.css', './app.js', './manifest.json',
  './vendor/supabase.min.js',
  './js/config.js', './js/errors.js', './js/supabase-client.js', './js/permissions.js',
  './js/auth.js', './js/state-mapping.js', './js/data.js', './js/bootstrap.js',
  './icons/icon.svg', './icons/icon-192.png', './icons/icon-512.png', './icons/icon-maskable-512.png',
  './icons/apple-touch-icon.png', './icons/favicon-32.png'
];

self.addEventListener('install', event => {
  // cache: 'reload' ignora o cache HTTP do navegador, garantindo que o pré-cache guarde a versão atual.
  event.waitUntil(caches.open(CACHE_NAME).then(cache => cache.addAll(APP_FILES.map(url => new Request(url, { cache: 'reload' })))));
  self.skipWaiting();
});

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(key => key.startsWith('vistoimobi-') && key !== CACHE_NAME).map(key => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

async function fetchWithTimeout(request) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), NETWORK_TIMEOUT_MS);
  try {
    // cache: 'no-cache' obriga a revalidar no servidor, ignorando cópias antigas do cache HTTP.
    return await fetch(request, { signal: controller.signal, cache: 'no-cache' });
  } finally {
    clearTimeout(timer);
  }
}

async function networkFirst(request) {
  const cache = await caches.open(CACHE_NAME);
  try {
    const response = await fetchWithTimeout(request);
    if (response && response.ok) cache.put(request, response.clone());
    return response;
  } catch (error) {
    // 1) cópia exata (ex.: app.js?v=abc123); 2) mesma página ignorando a query; 3) página inicial para navegações.
    const cached = await cache.match(request)
      || await cache.match(request, { ignoreSearch: true })
      || (request.mode === 'navigate' ? await cache.match('./index.html') : undefined);
    if (cached) return cached;
    throw error;
  }
}

self.addEventListener('fetch', event => {
  const { request } = event;
  if (request.method !== 'GET' || new URL(request.url).origin !== self.location.origin) return;
  event.respondWith(networkFirst(request));
});
