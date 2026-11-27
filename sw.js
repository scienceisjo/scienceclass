/* 해누리 과학 시간 — 오프라인 대비 서비스 워커
   껍데기(HTML/아이콘)만 캐시합니다. 학습지·수업 페이지는 외부 링크라 인터넷이 필요해요. */
const CACHE = 'science-class-v78';
const SHELL = ['./', './index.html', './solo-prompts.js', './forest.js', './forest.css', './forest.html', './teacher.html', './guide/', './manifest.webmanifest', './icon-192.png', './icon-512.png', './haenuri-mark.webp'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL.map(u => new Request(u, { cache: 'reload' })))).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

/* 같은 출처의 GET만 처리 — 네트워크 우선, 실패하면 캐시.
   cache:'no-cache' — 브라우저 HTTP 캐시(GitHub Pages 10분)를 그대로 쓰지 말고 서버에 바뀌었는지 묻는다.
   (2026-11-10: 홈 화면 앱에서 배포가 10분 넘게 안 보이던 원인) */
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin) return;
  e.respondWith(
    (e.request.mode === 'navigate' ? fetch(e.request.url, { cache: 'no-cache' }) : fetch(e.request, { cache: 'no-cache' }))
      .then(res => {
        if (!res.ok) return res;
        const copy = res.clone();
        caches.open(CACHE).then(c => c.put(e.request, copy)).catch(() => {});
        return res;
      })
      .catch(() => caches.match(e.request).then(r => r || caches.match('./index.html')))
  );
});
