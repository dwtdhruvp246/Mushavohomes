(() => {
  'use strict';

  const idleLimit = 15 * 60_000;
  const heartbeatInterval = 60_000;
  const activityKey = 'mushavo_admin_activity';
  const noticeKey = 'mushavo_session_notice';
  const expired = 'Your session has ended. Please sign in again.';
  const t = value => window.MushavoI18n?.t(value) || value;
  const control = 'rounded-lg border border-slate-200 bg-white px-3 py-2 text-sm font-semibold text-slate-800 hover:bg-slate-50 disabled:opacity-60';
  const primary = 'rounded-lg bg-emerald-700 px-3 py-2 text-sm font-semibold text-white hover:bg-emerald-800 disabled:opacity-60';
  let app, client, api, publicKey, authKey;
  let leaving = false, checking = false, signingIn = false;
  let devices, prompt;
  let lastActivity = 0, lastHeartbeat = 0, idleTimer, accessTimer, checkingAccess = false;

  function element(tag, text, className) {
    const node = document.createElement(tag);
    if (text) node.textContent = text;
    if (className) node.className = className;
    return node;
  }

  function button(label, action) {
    const node = element('button', label, control);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  }

  function modal(title, id) {
    const dialog = element('dialog', '', 'mx-auto my-auto w-[calc(100%-2rem)] max-w-md space-y-4 overflow-y-auto rounded-xl bg-white p-5 text-sm text-slate-700 shadow-xl backdrop:bg-slate-900/40');
    const heading = element('h2', title, 'text-lg font-bold text-slate-900');
    heading.id = id;
    dialog.setAttribute('aria-labelledby', id);
    dialog.append(heading);
    document.body.append(dialog);
    return dialog;
  }

  function current(id) {
    return !!id && !leaving && app.user?.id === id;
  }

  function expiredResponse(response) {
    return response?.status === 401 || response?.error?.code === 'PT401';
  }

  // A navigation also discards open forms, previews and in-flight Alpine updates
  // which cannot all be scrubbed by resetting the visible shell.
  async function leave(revoke, notice = '') {
    if (leaving) return;
    leaving = true;
    clearTimeout(idleTimer);
    clearInterval(accessTimer);
    const id = app.user?.id;
    devices?.close();
    prompt?.close();
    try {
      app.writeScopedState('management_landlord_id', null);
      app.resetSessionState();
    } catch { /* A component cleanup failure must not prevent logout. */ }
    document.body.replaceChildren(element('p', 'Closing your session…', 'p-6 text-sm text-slate-700'));
    if (revoke) {
      try {
        // auth-js removes this browser's credentials before calling the provider.
        const result = await app.withTimeout(client.auth.signOut({ scope: 'local' }), 12000, 'Sign out timed out');
        if (result.error) throw result.error;
      } catch {
        try {
          const stored = JSON.parse(localStorage.getItem(authKey));
          if (stored?.user?.id === id) localStorage.removeItem(authKey);
        } catch { /* Private browsing may disallow storage. */ }
        notice = 'Signed out here. We could not confirm the server ended this session. Sign in and review your devices.';
      }
    }
    try {
      localStorage.removeItem(activityKey);
      if (notice) sessionStorage.setItem(noticeKey, notice);
    } catch { /* Storage is optional. */ }
    window.location.replace(window.location.pathname);
  }

  function admin() {
    return !leaving && app.currentShell === 'super_admin' && !!app.user?.id;
  }

  function sharedActivity() {
    try {
      const time = Number(localStorage.getItem(activityKey));
      if (time > lastActivity && time <= Date.now()) lastActivity = time;
    } catch { /* Use this tab's activity and server enforcement. */ }
  }

  function checkIdle() {
    clearTimeout(idleTimer);
    if (!admin()) return;
    sharedActivity();
    const remaining = lastActivity + idleLimit - Date.now();
    if (remaining <= 0) leave(true, 'Signed out after 15 minutes of inactivity. Please sign in again.');
    else idleTimer = setTimeout(checkIdle, remaining);
  }

  function startAdminTimer() {
    if (!admin() || lastActivity) return;
    lastActivity = Date.now();
    checkIdle();
  }

  function interact(event) {
    if (!admin() || !event.isTrusted || document.hidden) return;
    const now = Date.now();
    // Check BEFORE accepting the first input after a suspended background tab.
    if (now - lastActivity >= idleLimit) checkIdle();
    if (!admin()) return;
    if (now - lastActivity >= 1000) {
      lastActivity = now;
      try { localStorage.setItem(activityKey, String(now)); } catch { /* Per-tab timer still runs. */ }
    }
    if (now - lastHeartbeat < heartbeatInterval) return;
    lastHeartbeat = now;
    const id = app.user.id;
    Promise.resolve(client.rpc('record_admin_activity')).then(result => {
      if (current(id) && expiredResponse(result)) leave(true, expired);
    }).catch(() => { /* A failed heartbeat never extends the server deadline. */ });
  }

  async function checkAccess() {
    checkIdle();
    if (document.hidden || checkingAccess || signingIn || app.booting || !current(app.user?.id)) return;
    checkingAccess = true;
    try {
      await app.checkServerAccountAccess(app.user);
    } finally {
      checkingAccess = false;
    }
  }

  function init(model, supabase, url, key) {
    app = model;
    client = supabase;
    api = url;
    publicKey = key;
    authKey = 'sb-' + new URL(api).hostname.split('.')[0] + '-auth-token';
    // Subscribe even when a visitor starts on the sign-in screen. Keep the
    // callback synchronous so it never waits for another auth operation.
    client.auth.onAuthStateChange((event, session) => {
      if (leaving || !app.user?.id) return;
      if (event === 'SIGNED_OUT') leave(false, expired);
      else if (session?.user) {
        if (session.user.id !== app.user.id) leave(signingIn, expired);
        else app.user = session.user;
      }
    });
    window.addEventListener('storage', event => {
      if (leaving || !app.user?.id) return;
      if (event.key === activityKey) sharedActivity();
      if (event.key === null || event.key === authKey) {
        if (!event.newValue) leave(false, expired);
        else {
          try {
            if (JSON.parse(event.newValue).user?.id !== app.user.id) leave(false, expired);
          } catch { leave(true, expired); }
        }
      }
    });
    for (const name of ['pointerdown', 'keydown', 'wheel', 'touchstart']) {
      document.addEventListener(name, interact, { capture: true, passive: true });
    }
    // Keep this independent of realtime subscriptions. Paused accounts and
    // unfinished registrations can have a valid session without a channel.
    accessTimer = setInterval(checkAccess, 30_000);
    document.addEventListener('visibilitychange', checkAccess);
    window.addEventListener('focus', checkAccess);
    // Never display a frozen private page restored through browser history.
    window.addEventListener('pagehide', event => {
      if (event.persisted && app.user?.id) document.body.hidden = true;
    });
    window.addEventListener('pageshow', event => {
      if (event.persisted && app.user?.id) window.location.reload();
    });
    try {
      const notice = sessionStorage.getItem(noticeKey);
      sessionStorage.removeItem(noticeKey);
      return notice || '';
    } catch { return ''; }
  }

  async function recent(id) {
    const result = await app.withTimeout(client.rpc('has_recent_sign_in'), 12000, 'Unable to verify sign-in');
    if (!current(id)) return false;
    if (expiredResponse(result)) leave(true, expired);
    if (result.error || typeof result.data !== 'boolean') throw new Error('Unable to verify sign-in');
    return result.data;
  }

  async function confirmRecentSignIn() {
    const id = app.user?.id;
    if (checking || signingIn || !current(id)) return false;
    checking = true;
    try {
      if (await recent(id)) return current(id);
      if (!current(id)) return false;
      const accepted = await requestPassword(id);
      return accepted && current(id);
    } catch {
      if (current(id)) window.alert(t('We could not verify your sign-in. Reconnect and try again.'));
      return false;
    } finally {
      checking = false;
    }
  }

  function requestPassword(id) {
    const dialog = prompt = modal('Confirm your identity', 'session-identity-title');
    const form = element('form', '', 'space-y-4');
    const label = element('label', 'Current password', 'block font-medium text-slate-800');
    const input = element('input', '', 'mt-2 block w-full rounded-lg border border-slate-300 px-3 py-2');
    input.type = 'password';
    input.autocomplete = 'current-password';
    input.required = true;
    input.autofocus = true;
    label.append(input);
    const status = element('p', '', 'text-sm text-red-700');
    status.setAttribute('role', 'alert');
    const actions = element('div', '', 'flex flex-wrap justify-end gap-2');
    const submit = element('button', 'Confirm', primary);
    submit.type = 'submit';
    actions.append(button('Cancel', () => dialog.close()), submit);
    form.append(label, status, actions);
    dialog.append(element('p', 'To continue, enter your password again. Your changes will stay on this page.'), form);
    dialog.showModal();

    return new Promise(resolve => {
      dialog.addEventListener('close', () => {
        input.value = '';
        dialog.remove();
        prompt = null;
        resolve(dialog.returnValue === 'verified');
      }, { once: true });
      form.addEventListener('submit', async event => {
        event.preventDefault();
        if (submit.disabled || !current(id)) return;
        submit.disabled = true;
        status.textContent = '';
        try {
          const previous = (await client.auth.getSession()).data?.session;
          if (!dialog.open || !current(id)) return;
          if (previous?.user?.id !== id || !previous.user.email || !previous.access_token) {
            leave(true, expired);
            return;
          }
          signingIn = true;
          const request = window.MushavoLogin.signIn(client.auth, { email: previous.user.email, password: input.value });
          input.value = '';
          const { data, error } = await request;
          if (error) {
            status.textContent = error.message || 'Could not verify your password. Try again.';
            return;
          }
          if (!current(id) || data?.user?.id !== id || data?.session?.user?.id !== id || !data.session.access_token) {
            leave(true, expired);
            return;
          }
          // Revoke just the superseded session using its own user token. Calling
          // signOut on the shared client here would remove the new session.
          if (previous.access_token !== data.session.access_token) {
            const response = await fetch(api + '/auth/v1/logout?scope=local', {
              method: 'POST',
              headers: { apikey: publicKey, Authorization: 'Bearer ' + previous.access_token },
              redirect: 'error',
              signal: AbortSignal.timeout(12000)
            });
            if (!response.ok) {
              status.textContent = 'We could not end the previous session. Cancel and review your signed-in devices.';
              return;
            }
          }
          if (dialog.open && await recent(id) && current(id)) dialog.close('verified');
          else status.textContent = 'We could not confirm a recent password sign-in. Try again.';
        } catch {
          status.textContent = 'We could not verify your sign-in. Reconnect and try again.';
        } finally {
          signingIn = false;
          submit.disabled = false;
          input.value = '';
          input.focus();
        }
      });
    });
  }

  function showDevices() {
    const id = app.user?.id;
    if (!current(id) || devices) return;
    const dialog = devices = modal('Signed-in devices', 'session-device-title');
    const status = element('p');
    status.setAttribute('role', 'status');
    const list = element('ul', '', 'space-y-2');
    const actions = element('div', '', 'flex flex-wrap justify-end gap-2');
    const others = button('Sign out other devices', () => load(true));
    const refresh = button('Refresh', () => load(false));
    actions.append(refresh, others, button('Close', () => dialog.close()));
    dialog.append(element('p', 'Each sign-in is listed separately. Activity is approximate and shown in your local time.'), list, status, actions);
    dialog.addEventListener('close', () => { dialog.remove(); devices = null; }, { once: true });
    dialog.showModal();
    load(false);

    async function load(signOutOthers) {
      others.disabled = refresh.disabled = true;
      status.textContent = signOutOthers ? 'Signing out other devices…' : 'Checking sessions…';
      try {
        if (signOutOthers) {
          const { error } = await client.auth.signOut({ scope: 'others' });
          if (error) throw error;
        }
        const result = await app.withTimeout(client.rpc('my_active_sessions'), 12000, 'Device check timed out');
        if (!dialog.open || !current(id)) return;
        if (expiredResponse(result)) return leave(true, expired);
        const rows = result.data;
        if (result.error || !Array.isArray(rows) || !rows.some(row => row.is_current)) throw new Error();
        list.replaceChildren();
        for (const row of rows) {
          const card = element('li', '', 'break-words rounded-lg border border-slate-200 p-3');
          const title = (row.device_label || t('Browser')) + (row.is_current ? ' · ' + t('This device') : '');
          const when = new Date(row.last_active_at || row.created_at);
          card.append(element('strong', title, 'block text-slate-900'));
          if (Number.isFinite(when.getTime())) card.append(element('span', t('Last active') + ' ' + when.toLocaleString()));
          list.append(card);
        }
        others.disabled = !rows.some(row => !row.is_current);
        status.textContent = !signOutOthers ? '' : others.disabled
          ? 'Other devices signed out.' : 'Some sessions are still active. Refresh and try again.';
      } catch {
        list.replaceChildren();
        status.textContent = signOutOthers ? 'Could not confirm sign-out. Refresh and try again.' : 'Could not load your devices. Refresh and try again.';
      } finally {
        refresh.disabled = false;
      }
    }
  }

  window.MushavoSessionSecurity = Object.freeze({
    init, startAdminTimer, confirmRecentSignIn, showDevices, expiredResponse,
    logout: () => leave(true), expired: () => leave(true, expired), restricted: () => leave(false)
  });
})();
