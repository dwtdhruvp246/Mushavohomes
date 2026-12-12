// Shared UX for new credentials. Supabase Auth enforces the corresponding server settings.
(function (root) {
  'use strict';

  function validateNewPassword({ password, confirmPassword }) {
    if (typeof password !== 'string' || Array.from(password).length < 15) {
      return 'Use at least 15 characters for your new password.';
    }
    // Supabase Auth checks the bcrypt limit in UTF-8 bytes. Never truncate a passphrase.
    if (new TextEncoder().encode(password).byteLength > 72) {
      return 'Use a shorter password. The limit is 72 bytes and some characters use several bytes.';
    }
    if (password !== confirmPassword) return 'Passwords do not match.';
    return '';
  }

  function isRateLimited(error) {
    return error?.status === 429 || ['over_request_rate_limit', 'over_email_send_rate_limit'].includes(error?.code);
  }

  // Show known, actionable responses only. Never surface raw provider messages or inputs.
  function errorMessage(error, fallback) {
    if (isRateLimited(error)) return 'Too many requests. Wait a few minutes and try again.';
    switch (error?.code) {
      case 'weak_password':
        return 'Choose a different, unique password of at least 15 characters.';
      case 'same_password':
        return 'Choose a new password different from your current one.';
      case 'reauthentication_needed':
      case 'session_not_found':
        return 'Sign in again before changing your password.';
      default:
        return fallback;
    }
  }

  root.MushavoPasswordSecurity = Object.freeze({ validateNewPassword, isRateLimited, errorMessage });
})(window);
