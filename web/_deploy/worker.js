// hlas.dev: static site from the web/ folder. Besides serving files it
// sends www.hlas.dev to the canonical apex and serves the installers in
// /download/ as attachments. Videos answer Range requests. The installers are copied into web/download/ at
// deploy time and are not in git.
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.hostname.startsWith('www.')) {
      url.hostname = url.hostname.slice(4);
      return Response.redirect(url.toString(), 301);
    }
    const res = await env.ASSETS.fetch(request);
    if (url.pathname.startsWith('/download/') && res.ok) {
      const name = url.pathname.split('/').pop();
      const headers = new Headers(res.headers);
      headers.set('Content-Disposition', `attachment; filename="${name}"`);
      headers.set('Cache-Control', 'public, max-age=300');
      if (name.endsWith('.dmg')) headers.set('Content-Type', 'application/x-apple-diskimage');
      if (name.endsWith('.exe')) headers.set('Content-Type', 'application/vnd.microsoft.portable-executable');
      if (name.endsWith('.deb')) headers.set('Content-Type', 'application/vnd.debian.binary-package');
      if (name.endsWith('.AppImage')) headers.set('Content-Type', 'application/octet-stream');
      return new Response(res.body, { status: res.status, headers });
    }
    if (url.pathname.endsWith('.mp4') && res.status === 200) return byteRange(request, res);
    return res;
  },
};

// Static assets ignore Range requests, and Safari plays a video only from a server
// that answers them. The clips are under 1 MB, so slicing the whole file is fine.
async function byteRange(request, res) {
  const headers = new Headers(res.headers);
  headers.set('Accept-Ranges', 'bytes');
  const m = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get('Range') || '');
  if (!m || (!m[1] && !m[2]) || request.method !== 'GET') return new Response(res.body, { status: 200, headers });
  const body = await res.arrayBuffer();
  const size = body.byteLength;
  const start = m[1] ? Number(m[1]) : Math.max(0, size - Number(m[2]));
  const end = m[1] && m[2] ? Math.min(Number(m[2]), size - 1) : size - 1;
  if (start >= size || start > end) {
    return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${size}` } });
  }
  headers.set('Content-Range', `bytes ${start}-${end}/${size}`);
  headers.set('Content-Length', String(end - start + 1));
  return new Response(body.slice(start, end + 1), { status: 206, headers });
}
