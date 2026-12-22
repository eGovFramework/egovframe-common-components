// Never persist the authenticated app, API responses, drafts or pending prompts.
self.addEventListener('install', event => event.waitUntil(self.skipWaiting()));
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
self.addEventListener('fetch', event => {
  if (event.request.mode !== 'navigate') return;
  event.respondWith(fetch(event.request, {cache:'no-store'}).catch(() => new Response(
    '<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>MARU · 연결 끊김</title><main><h1>Mac에 연결할 수 없습니다</h1><p>두 기기의 Tailscale과 Mac의 MARU 모바일 채팅을 확인하세요.</p><a href="/">다시 연결</a></main></html>',
    {headers:{'Content-Type':'text/html;charset=utf-8','Cache-Control':'no-store', 'Content-Security-Policy':"default-src 'none'"}}
  )));
});
