(() => {
  'use strict';

  const build = document.querySelector('meta[name="mushavo-build"]')?.content;
  const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
  if (!uuid.test(build) || window.MushavoUpdateMonitor) return;
  window.MushavoUpdateMonitor = true;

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

  function requestWorker(worker, type = 'MUSHAVO_PWA_STATUS', version) {
    return new Promise((resolve, reject) => {
      const channel = new MessageChannel();
      const timeout = setTimeout(() => {
        channel.port1.close();
        reject(new Error('Worker did not respond'));
      }, 3000);
      channel.port1.onmessage = event => {
        clearTimeout(timeout);
        channel.port1.close();
        resolve(event.data);
      };
      worker.postMessage({ type, version }, [channel.port2]);
    });
  }

  function waitForState(worker, state) {
    return new Promise((resolve, reject) => {
      // Installation must succeed. After an installed, matching worker confirms
      // skipWaiting, the browser can still defer takeover for in-flight requests.
      // The previous worker also fetches navigations network-only, and the new
      // HTML selects the new assets, so a slow takeover needn't strand this tab.
      const activating = state === 'activated';
      const timeout = setTimeout(() => finish(activating && worker.state !== 'redundant'), activating ? 2500 : 10000);
      function finish(ok) {
        clearTimeout(timeout);
        worker.removeEventListener('statechange', check);
        if (ok) resolve();
        else reject(new Error('Worker unavailable'));
      }
      function check() {
        if (worker.state === 'redundant') finish(false);
        else if (worker.state === state || worker.state === 'activated') finish(true);
      }
      worker.addEventListener('statechange', check);
      check();
    });
  }

  async function activate(version) {
    let registration;
    try {
      registration = await navigator.serviceWorker?.getRegistration('/');
    } catch (error) {
      // Private browsing and storage restrictions can disable this API.
      if (error.name === 'SecurityError') return;
      throw error;
    }
    if (!registration?.active) return; // Network-only pages and first install.
    // Check the active and waiting builds first. A peer may have already
    // downloaded or activated this release while this tab was still open.
    const current = registration.active;
    let active;
    try {
      active = await requestWorker(current);
    } catch (error) {
      if (current === registration.active) throw error;
      active = await requestWorker(registration.active);
    }
    // A pre-feature worker may still control pages that reload on takeover.
    // Let it retire naturally. It already fetches HTML and scripts online.
    if (!active.manualUpdates) return;
    // WebKit can leave a sibling tab's state at "activating" after takeover.
    // An active worker that replies with this build already handles navigation.
    if (active.buildVersion === version) return;

    let worker = registration.waiting;
    if (!worker || (await requestWorker(worker)).buildVersion !== version) {
      let timeout;
      try {
        await Promise.race([
          registration.update(),
          new Promise((_, reject) => { timeout = setTimeout(() => reject(new Error('Update timed out')), 10000); })
        ]);
      } finally {
        clearTimeout(timeout);
      }
      if (registration.installing) await waitForState(registration.installing, 'installed');
      worker = registration.waiting || registration.active;
      if (!worker || (await requestWorker(worker)).buildVersion !== version) {
        throw new Error('Release changed while preparing the update');
      }
    }
    if (worker.state === 'installed') {
      const receipt = await requestWorker(worker, 'MUSHAVO_ACTIVATE_UPDATE', version);
      if (!receipt.ok || receipt.buildVersion !== version) throw new Error('Activation refused');
      await waitForState(worker, 'activated');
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
      if (version !== build) {
        // Two tabs can request the same update before either sees a takeover.
        if (navigator.locks) await navigator.locks.request('mushavo-pwa-update', () => activate(version));
        else await activate(version);
      }
      if (blocked() || editCount !== confirmedAt) {
        status.textContent = editCount !== confirmedAt ? 'Your work changed. Review it before refreshing.' : busy;
        return;
      }
      if (navigator.onLine === false) throw new Error('Offline');
      document.dispatchEvent(new Event('mushavo:refreshing'));
      // No URL rewriting, cache purge, token changes or controllerchange reload.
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
    document.dispatchEvent(new Event('mushavo:update-ready'));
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
