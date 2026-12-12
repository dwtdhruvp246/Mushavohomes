// Each private download is authorized by Storage. No reusable server URL is exposed.
(() => {
  'use strict';

  const images = ['jpg', 'png', 'webp'];
  const buckets = new Map([
    ['lease-documents', [20, ['pdf']]],
    ['tenant-documents', [10, [...images, 'pdf']]],
    ['payment-proofs', [10, [...images, 'pdf']]],
    ['maintenance-photos', [10, images]],
    ['inspection-files', [50, [...images, 'gif', 'pdf', 'mp4', 'webm']]]
  ]);
  let active;

  function storagePath(input, origin, bucket) {
    if (typeof input !== 'string' || !buckets.has(bucket) || /[\\\x00-\x1f]/.test(input)) return '';
    // Older rows sometimes hold Supabase URLs. Reuse only the object path.
    // Never follow a stored URL or forward a saved token to a server.
    let key = input;
    if (/^https:\/\//i.test(input)) {
      const url = new URL(input);
      const prefix = url.pathname.match(/^\/storage\/v1\/object\/(?:authenticated\/|public\/|sign\/)?/);
      if (url.origin !== new URL(origin).origin || url.username || url.password || !prefix) return '';
      const remainder = url.pathname.slice(prefix[0].length);
      if (!remainder.startsWith(bucket + '/')) return '';
      key = decodeURIComponent(remainder.slice(bucket.length + 1));
    }
    return /^[a-zA-Z0-9_-]+\/[a-zA-Z0-9_-]+\/[a-zA-Z0-9_. -]+$/.test(key)
      && !/\/\.{1,2}$/.test(key) ? key : '';
  }

  // Match the bucket's supported formats. The filename and declared type
  // alone are insufficient. Never render uploaded HTML, SVG or a PDF as a page.
  async function fileType(bucket, file) {
    const unsupported = 'This file is not in a supported format. Please request a new copy.';
    if (!buckets.has(bucket)) throw new Error(unsupported);
    const [maxMB, allowed] = buckets.get(bucket);
    if (!file.size || file.size > maxMB * 1024 * 1024) throw new Error(unsupported);
    const bytes = new Uint8Array(await file.slice(0, 12).arrayBuffer());
    const head = String.fromCharCode(...bytes);
    const formats = [
      ['pdf', 'application/pdf', head.startsWith('%PDF-')],
      ['jpg', 'image/jpeg', head.startsWith('\xff\xd8\xff')],
      ['png', 'image/png', head.startsWith('\x89PNG\r\n\x1a\n')],
      ['webp', 'image/webp', head.startsWith('RIFF') && head.slice(8) === 'WEBP'],
      ['gif', 'image/gif', /^GIF8[79]a/.test(head)],
      ['mp4', 'video/mp4', head.slice(4, 8) === 'ftyp'],
      ['webm', 'video/webm', head.startsWith('\x1a\x45\xdf\xa3')]
    ];
    const type = file.type.split(';')[0].trim();
    const format = formats.find(([ext, mime, match]) => match && allowed.includes(ext)
      && (!type || type === mime || type === 'application/octet-stream'));
    if (!format) throw new Error(unsupported);
    return { extension: format[0], contentType: format[1] };
  }

  function downloadName(input, ext) {
    const base = String(input || '').split(/[\\/]/).pop().replace(/\.[a-z0-9]{1,8}$/i, '')
      .replace(/[^a-zA-Z0-9_ -]/g, '-').trim().slice(0, 90);
    return (base || 'private-file') + '.' + ext;
  }

  function close() {
    const request = active;
    if (!request) return;
    active = null;
    clearTimeout(request.timer);
    request.controller.abort();
    if (request.url) URL.revokeObjectURL(request.url);
    if (request.dialog.open) request.dialog.close();
    request.dialog.remove();
  }

  function element(tag, text, className) {
    const node = document.createElement(tag);
    node.className = className;
    node.textContent = text;
    return node;
  }

  async function open(app, client, origin, bucket, input, name) {
    close();
    const id = app.user?.id;
    if (!id || app.profile?.id !== id || document.hidden) return;
    const landlord = app.currentLandlordId();
    const shell = app.currentShell;
    const page = app.currentPage;
    const dialog = element('dialog', '', 'm-auto max-h-[85vh] w-[calc(100%-2rem)] max-w-md space-y-4 overflow-auto rounded-xl border border-slate-200 bg-white p-5 text-sm text-slate-700 shadow-xl backdrop:bg-slate-900/40');
    const request = active = { dialog, controller: new AbortController() };
    const dismiss = () => { if (active === request) close(); };
    const valid = () => {
      if (active !== request) return false;
      if (dialog.open && !document.hidden && id === app.user?.id && id === app.profile?.id
          && landlord === app.currentLandlordId() && shell === app.currentShell && page === app.currentPage) return true;
      dismiss();
      return false;
    };

    const title = element('h2', 'Private file', 'text-lg font-bold text-slate-900');
    title.id = 'private-download-title';
    dialog.setAttribute('aria-labelledby', title.id);
    const status = element('p', 'Checking file access…', 'break-words');
    status.setAttribute('role', 'status');
    const actions = element('div', '', 'flex flex-wrap justify-end gap-2');
    const cancel = element('button', 'Close', 'rounded-lg border border-slate-300 px-3 py-2 font-semibold');
    cancel.type = 'button';
    cancel.addEventListener('click', dismiss);
    actions.append(cancel);
    dialog.append(title, status, actions);
    dialog.addEventListener('close', dismiss, { once: true });
    document.body.append(dialog);
    dialog.showModal();
    request.timer = setTimeout(dismiss, 60000);

    try {
      const path = storagePath(input, origin, bucket);
      if (!path) {
        status.textContent = 'This file needs a secure upload. Contact the person who shared it.';
        return;
      }
      const { data: auth, error: authError } = await client.auth.getSession();
      if (!valid()) return;
      if (authError || auth?.session?.user?.id !== id) throw new Error();
      const { data, error } = await client.storage.from(bucket).download(path, {}, {
        cache: 'no-store', signal: request.controller.signal
      });
      if (!valid()) return;
      if (error || !data) throw new Error();
      const format = await fileType(bucket, data).catch(() => null);
      if (!valid()) return;
      if (!format) {
        status.textContent = 'This file is not in a supported format. Please request a new copy.';
        return;
      }
      // An account can be paused or signed out while a large file transfers.
      const access = await client.rpc('my_account_access_state');
      if (!valid()) return;
      if (access.data === 'session_expired' || window.MushavoSessionSecurity.expiredResponse(access)) {
        dismiss();
        return window.MushavoSessionSecurity.expired();
      }
      if (['suspended', 'archived', 'expired', 'pending', 'onboarding'].includes(access.data)) {
        dismiss();
        return window.MushavoSessionSecurity.restricted();
      }
      if (access.error || access.data !== 'active') throw new Error();
      const link = element('a', 'Download file', 'rounded-lg bg-emerald-700 px-3 py-2 font-semibold text-white hover:bg-emerald-800');
      link.download = downloadName(name, format.extension);
      link.href = request.url = URL.createObjectURL(data.slice(0, data.size, 'application/octet-stream'));
      const expires = Date.now() + 30000;
      link.addEventListener('click', event => {
        if (!valid() || Date.now() >= expires) {
          event.preventDefault();
          dismiss();
          return;
        }
        // Allow the browser to take the bytes before releasing this local URL.
        link.remove();
        status.textContent = 'Download requested.';
        setTimeout(dismiss, 1000);
      });
      actions.prepend(link);
      status.textContent = 'Your file is ready. Download it within 30 seconds or close this window.';
      clearTimeout(request.timer);
      request.timer = setTimeout(dismiss, 30000);
    } catch {
      if (valid()) status.textContent = 'Could not download this file. Check your connection and access, then try again.';
    }
  }

  document.addEventListener('visibilitychange', () => { if (document.hidden) close(); });
  window.addEventListener('pagehide', close);
  window.addEventListener('offline', close);
  window.MushavoPrivateDownloads = Object.freeze({ open, close, fileType });
})();
