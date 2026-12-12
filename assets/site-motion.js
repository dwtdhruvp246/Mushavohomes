(() => {
  'use strict';

  const header = document.querySelector('body > header');
  const nav = document.querySelector('[data-mh-nav]');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');

  if (nav) {
    const toggle = nav.querySelector('#menuButton');
    const menu = nav.querySelector('#mobileMenu');
    const desktop = matchMedia('(min-width: 64rem)');
    function expand(open) {
      toggle.setAttribute('aria-expanded', String(open));
      menu.classList.toggle('hidden', !open);
    }
    expand(false);
    toggle.addEventListener('click', () => expand(toggle.getAttribute('aria-expanded') !== 'true'));
    desktop.addEventListener('change', () => expand(false));
    nav.addEventListener('keydown', event => {
      if (event.key === 'Escape' && toggle.getAttribute('aria-expanded') === 'true') {
        expand(false);
        toggle.focus();
      }
    });
    function dismiss(event) {
      if (!nav.contains(event.target) && toggle.getAttribute('aria-expanded') === 'true') expand(false);
    }
    document.addEventListener('pointerdown', dismiss);
    document.addEventListener('focusin', dismiss);
  }

  const back = document.createElement('button');
  back.type = 'button';
  back.id = 'mh-back-top';
  back.hidden = true;
  back.title = 'Back to top';
  back.setAttribute('aria-label', back.title);
  back.innerHTML = `<svg aria-hidden="true" width="44" height="44" viewBox="0 0 44 44" fill="none" stroke-linecap="round">
    <circle cx="22" cy="22" r="20" pathLength="1" stroke-width="2" stroke="#99f6e4" stroke-dasharray="1" transform="rotate(-90 22 22)"/>
    <path d="M22 30V14M15 21l7-7 7 7" stroke="currentColor" stroke-width="2.3" stroke-linejoin="round"/>
  </svg>`;
  document.body.append(back);
  back.addEventListener('click', () => {
    // Restore the keyboard starting point before the button leaves the tab order.
    header.tabIndex = -1;
    header.focus({ preventScroll: true });
    window.scrollTo({ top: 0, behavior: reduced.matches ? 'instant' : 'smooth' });
  });

  // The install prompt can stay open for the whole visit, including on iOS.
  // Keep the return control and the last footer links above its actual height.
  if ('ResizeObserver' in window) {
    const root = document.documentElement;
    let prompt;
    const size = new ResizeObserver(() => {
      if (prompt) root.style.setProperty('--mh-install-space', Math.ceil(innerHeight - prompt.getBoundingClientRect().top) + 'px');
    });
    function watchPrompt() {
      const next = document.querySelector('body > aside[role="region"]');
      if (next === prompt) return;
      size.disconnect();
      prompt = next;
      if (prompt) size.observe(prompt);
      else root.style.removeProperty('--mh-install-space');
    }
    new MutationObserver(watchPrompt).observe(document.body, { childList: true });
    watchPrompt();
  }

  const progress = back.querySelector('circle');
  let pending = false;
  function updateScroll() {
    pending = false;
    const y = window.scrollY;
    const distance = document.documentElement.scrollHeight - innerHeight;
    nav?.classList.toggle('mh-scrolled', y > 80);
    const hide = y <= Math.min(480, innerHeight * 0.65);
    if (back.hidden !== hide) back.hidden = hide;
    if (!hide) progress.style.strokeDashoffset = 1 - Math.min(1, y / Math.max(1, distance));
  }
  function requestUpdate() {
    if (!pending) {
      pending = true;
      requestAnimationFrame(updateScroll);
    }
  }
  addEventListener('scroll', requestUpdate, { passive: true });
  addEventListener('resize', requestUpdate);
  addEventListener('pageshow', requestUpdate);
  if ('ResizeObserver' in window) new ResizeObserver(requestUpdate).observe(document.body);
  updateScroll();

  // Animate on entry only. No content depends on a successful observer callback.
  if (!reduced.matches && 'IntersectionObserver' in window) {
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        entry.target.classList.add('mh-revealed');
      }
    });
    for (const block of document.querySelectorAll('[data-reveal]')) {
      if (block.getBoundingClientRect().top >= innerHeight) observer.observe(block);
    }
  }

  // Each target owns its own frame. The rest of the page has no pointermove work.
  const fine = matchMedia('(hover: hover) and (pointer: fine) and (prefers-reduced-motion: no-preference)');
  for (const target of document.querySelectorAll('[data-magnet], [data-tilt], [data-spotlight]')) {
    let frame, x, y;
    function paint() {
      frame = 0;
      const rect = target.getBoundingClientRect();
      const u = Math.max(0, Math.min(1, (x - rect.left) / rect.width));
      const v = Math.max(0, Math.min(1, (y - rect.top) / rect.height));
      target.style.setProperty('--mh-x', u.toFixed(3));
      target.style.setProperty('--mh-y', v.toFixed(3));
      target.classList.add('mh-tracking');
    }
    function move(event) {
      if (event.pointerType === 'touch') return;
      x = event.clientX;
      y = event.clientY;
      if (!frame) frame = requestAnimationFrame(paint);
    }
    function reset() {
      cancelAnimationFrame(frame);
      frame = 0;
      target.classList.remove('mh-tracking');
    }
    function configure() {
      if (fine.matches) target.addEventListener('pointermove', move, { passive: true });
      else {
        target.removeEventListener('pointermove', move);
        reset();
      }
    }
    target.addEventListener('pointerleave', reset);
    target.addEventListener('pointercancel', reset);
    window.addEventListener('blur', reset);
    fine.addEventListener('change', configure);
    configure();
  }
})();
