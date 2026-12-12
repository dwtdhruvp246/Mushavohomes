(function (root) {
  'use strict';

  // Back off in this browser only. Supabase Auth enforces the network limits.
  // Only short-lived timestamps are shared across tabs, never a login identifier.
  const key = 'mushavo.login-retry.v1';
  const minute = 60000;
  const retry = 'Too many sign-in attempts. Please wait a minute and try again.';
  let memory = {};
  let storageAvailable = true;
  let inFlight = false;

  function save(state) {
    memory = state;
    if (!storageAvailable) return;
    try {
      if (state.until || state.failures?.length) root.localStorage.setItem(key, JSON.stringify(state));
      else root.localStorage.removeItem(key);
    } catch { storageAvailable = false; }
  }

  function read(now) {
    let state = memory;
    if (storageAvailable) try {
      const stored = root.localStorage.getItem(key);
      state = stored ? JSON.parse(stored) : {};
    } catch { storageAvailable = false; }
    if (Number.isFinite(state?.until) && state.until > now && state.until <= now + minute) {
      return { until: state.until };
    }
    const failures = Array.isArray(state?.failures)
      ? state.failures.filter(t => Number.isFinite(t) && t <= now && t > now - 5 * minute).slice(-5)
      : [];
    return { failures };
  }

  const failed = (message, status) => ({ data: { user: null, session: null }, error: { message, status } });

  async function signIn(auth, credentials) {
    if (inFlight) return failed('A sign-in request is already in progress.', 409);
    if (read(Date.now()).until) return failed(retry, 429);
    inFlight = true;
    try {
      const result = await auth.signInWithPassword(credentials);
      const error = result.error;
      if (!error) {
        save({});
        return result;
      }
      const now = Date.now();
      const state = read(now);
      const limited = error.status === 429 || error.code === 'over_request_rate_limit';
      const incorrect = error.code === 'invalid_credentials' || /^invalid login credentials\.?$/i.test(error.message);
      if (incorrect && state.failures) state.failures.push(now);
      if (state.until || limited || state.failures?.length >= 5) {
        if (!state.until) save({ until: now + minute });
        return failed(retry, 429);
      }
      if (incorrect) {
        save(state);
        return failed('Incorrect email or password.', 400);
      }
      return result;
    } catch {
      return failed('Could not connect to sign in. Please try again.', 503);
    } finally {
      inFlight = false;
    }
  }

  root.MushavoLogin = Object.freeze({ signIn });
})(window);
