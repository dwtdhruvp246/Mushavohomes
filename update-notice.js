(() => {
  'use strict';

  const build = document.querySelector('meta[name="mushavo-build"]')?.content;
  const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
  if (!uuid.test(build) || window.MushavoUpdateMonitor) return;
  window.MushavoUpdateMonitor = true;

  // A normal visit can arrive before the browser activates the retirement
  // script. Remove only our old root registration, never another site's worker.
  async function retireLegacyWorker() {
    const registration = await navigator.serviceWorker?.getRegistration('/');
    if (registration?.scope !== location.origin + '/') return;
    const workers = [registration.active, registration.waiting, registration.installing].filter(Boolean);
    if (workers.length && workers.every(worker => worker.scriptURL === location.origin + '/sw.js')) {
      await registration.unregister();
    }
  }

  async function removeLegacyShells() {
    if (!window.caches) return;
    const names = await caches.keys();
    await Promise.all(names.filter(name => name.startsWith('mushavo-pwa-shell-')).map(name => caches.delete(name)));
  }

  // Storage can be restricted independently. Neither task should block a
  // version check, reload a page or clear logins and account preferences.
  void Promise.allSettled([retireLegacyWorker(), removeLegacyShells()]);

  const interval = 15000;
  let timer, probe, notice;
  let refreshing = false;
  let editCount = 0;

  // Record only which controls changed, never their values. A failed submit
  // must not clear the warning. Alpine also keeps drafts in hidden panels.
  const edited = new WeakSet();
  const controls = 'input, textarea, select, [contenteditable]';
  const dashboards = '#super-admin-shell, #landlord-staff-shell, #tenant-shell';
  function markEdit({ target }) {
    if (!target.matches?.(controls) || target.closest('[data-mushavo-language-control], #filters')) return;
    edited.add(target);
    // Alpine can unmount a form on navigation while retaining its draft in
    // memory. Keep a conservative warning for that signed-in shell too.
    const dashboard = target.closest(dashboards);
    if (dashboard && (target.form || target.type === 'file')) edited.add(dashboard);
    editCount++;
  }
  document.addEventListener('input', markEdit, true);
  document.addEventListener('change', markEdit, true);
  document.addEventListener('reset', event => {
    queueMicrotask(() => {
      if (!event.defaultPrevented) for (const field of event.target.elements) edited.delete(field);
    });
  }, true);

  function blocked() {
    const signup = document.querySelector('main[x-data]');
    return (signup && window.Alpine?.$data(signup)?.authLoading)
      || document.querySelector('#submitButton:disabled, #leadSubmitButton:disabled, dialog [aria-busy="true"]')
      || !document.dispatchEvent(new Event('mushavo:before-refresh', { cancelable: true }));
  }

  async function publishedVersion(controller = new AbortController()) {
    if (navigator.onLine === false) return null;
    const timeout = setTimeout(() => controller.abort(), 8000);
    try {
      const response = await fetch('/version.json', {
        cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer',
        redirect: 'error', signal: controller.signal
      });
      if (response.status !== 200 || !/^application\/json\b/i.test(response.headers.get('Content-Type'))) return null;
      const result = await response.json();
      return typeof result?.version === 'string' && uuid.test(result.version) ? result.version : null;
    } catch {
      return null;
    } finally {
      clearTimeout(timeout);
    }
  }

  async function refresh(button, status) {
    if (refreshing) return;
    const busy = 'Please wait for the current action to finish, then try again.';
    status.textContent = '';
    if (blocked()) { status.textContent = busy; return; }
    const dirty = Array.from(document.querySelectorAll(controls + ', ' + dashboards)).some(field => edited.has(field));
    if (dirty && !window.confirm('You may have unsaved changes. Refreshing will discard them. Refresh anyway?')) return;

    const confirmedAt = editCount;
    let navigating = false;
    refreshing = button.disabled = true;
    try {
      const version = await publishedVersion();
      if (!version) throw new Error('Release unavailable');
      if (blocked() || editCount !== confirmedAt) {
        status.textContent = editCount !== confirmedAt ? 'Your work changed. Review it before refreshing.' : busy;
        return;
      }
      if (navigator.onLine === false) throw new Error('Offline');
      document.dispatchEvent(new Event('mushavo:refreshing'));
      window.location.reload();
      navigating = true;
    } catch {
      status.textContent = 'Could not load the update. Check your connection and try again.';
    } finally {
      if (!navigating) refreshing = button.disabled = false;
    }
  }

  function showNotice() {
    if (notice) return;
    notice = document.createElement('aside');
    notice.id = 'mushavo-update';
    notice.setAttribute('data-i18n-ignore', '');
    notice.setAttribute('aria-labelledby', 'mushavo-update-title');
    notice.lang = 'en';
    notice.innerHTML = `
      <div role="status" aria-atomic="true">
        <h2 id="mushavo-update-title"><svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20.5 10a8.6 8.6 0 0 0-14.7-4L3 9m0-6v6h6m-5.5 5a8.6 8.6 0 0 0 14.7 4l2.8-3m0 6v-6h-6"/></svg>A new version is ready</h2>
        <p>Refresh the page to use the latest version. This notice will remain until you refresh.</p>
      </div>
      <button type="button">Refresh page</button>
      <p role="status"></p>`;
    const button = notice.querySelector('button');
    button.addEventListener('click', () => refresh(button, notice.lastElementChild));

    // Native modal dialogs make the rest of the document inert regardless of
    // z-index. Move the same card inside the dialog, outside any form.
    function place() {
      const dialogs = document.querySelectorAll('dialog[open]');
      const host = dialogs[dialogs.length - 1] || document.body;
      if (notice.parentNode !== host) host.append(notice);
    }
    document.documentElement.classList.add('mh-update-visible');
    place();
    const observer = new MutationObserver(records => {
      if (!notice.isConnected || records.some(record => record.target.tagName === 'DIALOG'
        || Array.from(record.addedNodes).some(node => node.matches?.('dialog[open]')))) place();
    });
    observer.observe(document.body, { subtree: true, childList: true, attributeFilter: ['open'] });
    const reserveSpace = () => document.documentElement.style.setProperty('--mh-update-height', notice.offsetHeight + 'px');
    reserveSpace();
    if ('ResizeObserver' in window) new ResizeObserver(reserveSpace).observe(notice);
  }

  async function check() {
    if (probe || refreshing || document.hidden || navigator.onLine === false) return;
    const current = probe = new AbortController();
    const version = await publishedVersion(current);
    if (probe !== current) return;
    probe = null;
    if (version && version !== build) showNotice();
  }

  function pause() {
    clearInterval(timer);
    // A response from the old network or a hidden tab may already be stale.
    probe?.abort();
    probe = null;
  }

  function schedule() {
    pause();
    if (document.hidden || navigator.onLine === false) return;
    check();
    timer = setInterval(check, interval);
  }
  document.addEventListener('visibilitychange', schedule);
  window.addEventListener('online', schedule);
  window.addEventListener('offline', schedule);
  window.addEventListener('pagehide', pause);
  window.addEventListener('pageshow', event => { if (event.persisted) schedule(); });
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', schedule, { once: true });
  else schedule();
})();
