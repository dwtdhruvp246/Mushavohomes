(() => {
  'use strict';

  const termsVersion = 'ZW-monthly-2026-12-11';
  const terms = [
    'The agreement continues month to month. Each invoice is paid manually in advance. The agreed recurring price continues unless you accept new terms. We give advance notice of proposed changes.',
    'Cancel immediately or at the end of the paid period without a cancellation fee. The date we receive your instruction sets the effective date for an immediate stop.',
    'For either choice, a request received through the 14th UTC calendar day after acceptance of a new paid agreement receives a full refund, including setup. A regular invoice does not restart this window.',
    'After the guarantee, immediate cancellation refunds recurring fees actually paid, including recurring add-ons, for full unused UTC days after receipt. Unstarted setup is fully refundable. Only separately agreed, completed setup milestones are payable.',
    'Duplicate payments are refunded in full. We refund the verified payer in the original currency within 14 calendar days of receiving cancellation or identifying a duplicate, or sooner where required. These terms cover Mushavo platform fees. Stronger statutory rights apply.'
  ];
  const buttonClass = 'rounded-lg border border-emerald-200 bg-white px-3 py-2 text-sm font-semibold text-emerald-800 hover:bg-emerald-50';
  const inputClass = 'mt-1 block w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm';
  let current = null;
  let fieldNumber = 0;

  function el(tag, text = '', className = '') {
    const node = document.createElement(tag);
    if (text) node.textContent = text;
    if (className) node.className = className;
    return node;
  }

  function button(label, action) {
    const node = el('button', label, buttonClass);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  }

  function panel(label) {
    const details = el('details', '', 'rounded-lg border border-slate-200 bg-white p-4');
    details.append(el('summary', label, 'cursor-pointer break-words font-semibold text-slate-900'));
    return details;
  }

  function field(form, title, options = {}) {
    const label = el('label', '', 'block text-sm font-medium text-slate-700');
    const caption = el('span', title);
    caption.id = 'monthly-billing-label-' + ++fieldNumber;
    label.append(caption);
    const input = el(options.tag || 'input', '', inputClass);
    input.setAttribute('aria-labelledby', caption.id);
    if (input.tagName === 'INPUT') input.type = options.type || 'text';
    if (options.type === 'number') { input.min = '0.01'; input.step = '0.01'; }
    if (options.min !== undefined) input.min = options.min;
    if (options.maxLength) input.maxLength = options.maxLength;
    input.required = options.required !== false;
    if (options.value !== undefined) input.value = options.value;
    label.append(input);
    form.append(label);
    return input;
  }

  function select(form, title, choices) {
    const input = field(form, title, { tag: 'select' });
    input.add(new Option('Choose…', ''));
    for (const [value, label] of choices) input.add(new Option(label, value));
    return input;
  }

  function addActionForm(parent, label, populate) {
    const box = panel(label);
    const form = el('form', '', 'mt-3 space-y-3');
    const action = populate(form);
    const submit = el('button', label, buttonClass);
    submit.type = 'submit';
    form.append(submit);
    form.addEventListener('submit', event => {
      event.preventDefault();
      if (form.reportValidity()) action();
    });
    box.append(form);
    parent.append(box);
    return form;
  }

  function confirmField(form, text) {
    const label = el('label', '', 'flex items-start gap-2 text-sm text-slate-700');
    const input = el('input');
    input.type = 'checkbox';
    input.required = true;
    label.append(input, document.createTextNode(text));
    form.append(label);
  }

  function money(amount, currency) {
    return currency + ' ' + Number(amount || 0).toFixed(2);
  }

  function detailRows(parent, pairs) {
    const list = el('dl', '', 'my-3 space-y-1 text-sm');
    for (const [key, value] of pairs) {
      if (value === undefined || value === null || value === '') continue;
      const row = el('div', '', 'break-words');
      row.append(el('dt', key, 'font-medium text-slate-700'), el('dd', String(value), 'whitespace-pre-line text-slate-900'));
      list.append(row);
    }
    parent.append(list);
  }

  function quoteFields(quote, state) {
    const offer = quote.offer || {};
    const milestones = quote.setup_milestones || [];
    const total = Number(quote.recurring_amount) + milestones.reduce((sum, row) => sum + Number(row.amount), 0);
    return [
      ['Reference', quote.id], ['Customer', offer.customer_display || state.accountName], ['Customer account', quote.account_id], ['Seller', offer.seller_name],
      ['Seller address', offer.seller_address], ['Seller email', offer.seller_email],
      ['Plan', quote.plan], ['Service and limits', offer.service_description], ['Recurring add-ons', offer.add_ons],
      ['Service period (UTC)', quote.period_start + ' through ' + quote.period_end], ['Recurring monthly fee', money(quote.recurring_amount, quote.currency)],
      ...milestones.map((milestone, index) => ['Setup ' + (index + 1), milestone.label + ' — ' + money(milestone.amount, quote.currency)]),
      ['Total including tax and fees', money(total, quote.currency)], ['Taxes and fees', offer.tax_summary],
      ['Payment instructions', quote.currency !== 'USD' && !quote.paid_at ? 'Do not pay this document. Request a new USD quote from Mushavo.' : offer.payment_instructions], ['Terms version', quote.terms_version],
      ['Issued', quote.issued_at], ['Accepted', quote.accepted_at], ['Declined', quote.declined_at], ['Correction or reason', quote.decline_reason], ['Paid', quote.paid_at]
    ];
  }

  function quotedTerms(quote) {
    return Array.isArray(quote.offer?.terms_text) ? quote.offer.terms_text
      : quote.terms_version === termsVersion ? terms : [];
  }

  function downloadQuote(quote, state) {
    const content = ['Mushavo Homes — ' + (quote.kind === 'invoice' ? 'Monthly invoice' : 'Monthly quote'),
      ...quoteFields(quote, state).filter(([,value]) => value != null && value !== '').map(([key,value]) => key + '\n' + value),
      ...quotedTerms(quote), new URL('contact.html?request=cancellation#contactForm', document.baseURI).href].join('\n\n');
    const url = URL.createObjectURL(new Blob([content], { type: 'text/plain;charset=utf-8' }));
    const link = el('a');
    link.href = url;
    link.download = 'Mushavo-' + quote.id + '.txt';
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  function uuidFor(state, rpc, args) {
    const fingerprint = JSON.stringify([rpc, args]);
    if (!state.keys.has(fingerprint)) state.keys.set(fingerprint, crypto.randomUUID());
    return state.keys.get(fingerprint);
  }

  function notice(state, message, error = false) {
    state.status.setAttribute('role', error ? 'alert' : 'status');
    state.status.className = error ? 'my-2 text-sm text-red-700' : 'my-2 text-sm text-emerald-800';
    state.status.textContent = message;
  }

  function busy(state, value) {
    state.busy = value;
    state.list.inert = value;
    state.reload.disabled = value;
    state.list.setAttribute('aria-busy', String(value));
  }

  async function refresh(state, message = '') {
    if (state !== current) return;
    busy(state, true);
    try {
      const result = state.admin
        ? await state.client.rpc('billing_admin_overview', { p_account_id: state.accountId })
        : await state.client.rpc('billing_my_overview');
      if (state !== current) return;
      if (result.error) throw result.error;
      if (!result.data || !Array.isArray(result.data.quotes)) throw new Error('Billing records could not be loaded.');
      state.data = result.data;
      render(state);
      notice(state, message);
    } catch (e) {
      if (state !== current) return;
      state.list.replaceChildren();
      notice(state, [message, 'Could not load billing records.', e.message].filter(Boolean).join(' '), true);
    } finally {
      if (state === current) busy(state, false);
    }
  }

  async function mutate(state, rpc, args, success, useKey = false) {
    if (current !== state || state.busy) return;
    busy(state, true);
    notice(state, 'Saving…');
    try {
      // Viewing records, declining and checking scheduled access remain available.
      if (rpc !== 'billing_decline_quote' && rpc !== 'billing_activate_due_entitlements') {
        const verified = await state.confirmRecentSignIn?.();
        if (current !== state || !state.dialog.open) return;
        if (!verified) {
          busy(state, false);
          notice(state, 'Nothing was saved. Confirm your password to continue.', true);
          return;
        }
      }
      const payload = useKey ? { ...args, p_request_id: uuidFor(state, rpc, args) } : args;
      const result = await state.client.rpc(rpc, payload);
      if (result.error) throw result.error;
      if (['billing_record_payment', 'billing_record_duplicate', 'billing_record_refund'].includes(rpc)) {
        window.dispatchEvent(new CustomEvent('mushavo-billing-cash-changed'));
      }
      await refresh(state, success);
    } catch (e) {
      if (state === current) {
        notice(state, e.message || 'Could not confirm the change. Refresh the records before retrying.', true);
        busy(state, false);
      }
    }
  }

  function quoteForm(parent, state) {
    if (!state.mayQuote) return;
    if (!state.plans.length) {
      parent.append(el('p', 'No active monthly USD price is available for this account type in Zimbabwe.', 'text-sm text-slate-600'));
      return;
    }
    addActionForm(parent, 'Issue monthly quote', form => {
      form.append(el('p', 'Choose a pricing tier that includes all promised capacity, including paid add-ons. Configure the tier first if limits need to change. Itemise any additional services in the quote.', 'text-sm text-slate-600'));
      const plan = select(form, 'Monthly plan', state.plans.map(planOption => [planOption.plan_key, planOption.plan_name]));
      const recurring = field(form, 'Monthly total including recurring add-ons and tax', { type: 'number' });
      const currency = el('p', '', 'text-sm text-slate-600');
      form.append(currency);
      const date = field(form, 'First service date (UTC)', { type: 'date', min: new Date().toISOString().slice(0, 10) });
      const service = field(form, 'Service and limits', { tag: 'textarea' });
      const addOns = field(form, 'Included recurring add-ons and prices (optional)', { tag: 'textarea', required: false });
      plan.addEventListener('change', () => {
        const row = state.plans.find(planOption => planOption.plan_key === plan.value);
        currency.textContent = row ? 'Invoice currency: ' + row.currency_code : '';
        recurring.value = row ? row.monthly_amount : '';
        service.value = row ? [row.description, row.limits_summary].filter(Boolean).join('\n') : '';
      });
      const setup = el('div', '', 'space-y-2');
      const milestones = new Map();
      form.append(setup, button('Add agreed setup milestone', () => {
        const row = el('div', '', 'rounded-lg bg-slate-50 p-3');
        const name = field(row, 'Setup deliverable');
        const amount = field(row, 'One-off price including tax', { type: 'number' });
        row.append(button('Remove milestone', () => { milestones.delete(row); row.remove(); }));
        milestones.set(row, { name, amount });
        setup.append(row);
      }));
      const seller = field(form, 'Legal seller name');
      const address = field(form, 'Seller address for notices', { tag: 'textarea' });
      const email = field(form, 'Seller contact email', { type: 'email' });
      const tax = field(form, 'Taxes and fees included');
      const instructions = field(form, 'Manual payment instructions', { tag: 'textarea' });
      return () => {
        const row = state.plans.find(planOption => planOption.plan_key === plan.value);
        if (!row || row.currency_code !== 'USD') return;
        mutate(state, 'billing_issue_quote', {
          p_account_id: state.accountId, p_plan: plan.value, p_currency: 'USD',
          p_recurring_amount: Number(recurring.value), p_setup_milestones: Array.from(milestones.values(),
            milestone => ({ label: milestone.name.value.trim(), amount: Number(milestone.amount.value) })),
          p_terms_version: termsVersion, p_offer: { start_date: date.value, service_description: service.value.trim(),
            terms_text: terms.slice(), customer_display: state.accountName,
            seller_name: seller.value.trim(), seller_address: address.value.trim(), seller_email: email.value.trim(),
            tax_summary: tax.value.trim(), payment_instructions: instructions.value.trim(), add_ons: addOns.value.trim() }
        }, 'Quote issued. The payer can review it in My Account.', true);
      };
    });
  }

  function renderQuote(parent, state, quote, agreements) {
    const expired = !!quote.period_end && quote.period_end < new Date().toISOString().slice(0, 10);
    const status = quote.paid_at ? 'paid' : quote.declined_at ? 'declined' : quote.accepted_at ? 'accepted' : expired ? 'expired' : 'awaiting acceptance';
    const box = panel((quote.kind === 'invoice' ? 'Invoice' : 'Quote') + ' · ' + quote.plan + ' · ' + quote.period_start + ' · ' + status);
    detailRows(box, quoteFields(quote, state));
    const conditions = panel('Monthly cancellation and refund terms');
    quotedTerms(quote).forEach(line => conditions.append(el('p', line, 'mt-2 text-sm')));
    box.append(conditions, button('Download billing document', () => downloadQuote(quote, state)));
    const cancelled = agreements.some(agreement => agreement.id === quote.agreement_id && agreement.cancelled_at);
    if (!state.admin && !quote.accepted_at && !quote.declined_at && !cancelled && !expired && quote.terms_version === termsVersion) {
      if (quote.currency === 'USD') {
        addActionForm(box, 'Accept ' + (quote.kind === 'invoice' ? 'invoice' : 'quote'), form => {
          confirmField(form, 'I accept this amount, service period and monthly terms. I will pay manually in USD.');
          return () => mutate(state, 'billing_accept_quote', { p_quote_id: quote.id }, 'Acceptance recorded.');
        });
      }
      addActionForm(box, 'Decline or request a correction', form => {
        const reason = field(form, 'Reason or correction (optional)', { tag: 'textarea', required: false, maxLength: 500 });
        return () => mutate(state, 'billing_decline_quote', { p_quote_id: quote.id, p_reason: reason.value.trim() || 'Declined' }, 'Your response was recorded.');
      });
    }
    if (quote.currency !== 'USD' && !quote.declined_at && !quote.paid_at && !cancelled) {
      box.append(el('p', 'Do not pay this document. Request a new USD quote from Mushavo.', 'text-sm font-semibold text-slate-700'));
    }
    if (state.admin && quote.currency === 'USD' && quote.accepted_at && !quote.declined_at && !quote.paid_at) {
      addActionForm(box, 'Record verified payment', form => {
        if (cancelled) form.append(el('p', 'This agreement was cancelled. Recording cleared funds opens a full refund and leaves access closed.', 'text-sm text-slate-700'));
        const reference = field(form, 'Payment transaction reference');
        const received = field(form, 'Funds received at (UTC, defaults to now)', { type: 'datetime-local', required: false });
        received.step = '1';
        confirmField(form, 'I verified the full quoted amount and currency were received from this payer.');
        return () => mutate(state, 'billing_record_payment', {
          p_quote_id: quote.id, p_reference: reference.value.trim(),
          ...(received.value && { p_received_at: new Date(received.value + 'Z').toISOString() })
        }, 'Payment recorded.', true);
      });
    }
    if (state.admin && quote.paid_at && !cancelled) {
      (quote.setup_milestones || []).forEach((milestone, index) => {
        if ((quote.completed_milestones || []).includes(index)) return;
        addActionForm(box, 'Complete setup: ' + milestone.label, form => {
          confirmField(form, 'This agreed milestone has been delivered.');
          return () => mutate(state, 'billing_complete_setup', { p_quote_id: quote.id, p_milestone: index }, 'Completed milestone recorded.');
        });
      });
    }
    parent.append(box);
  }

  function renderAgreement(parent, state, agreement) {
    const box = panel('Monthly agreement · ' + String(agreement.accepted_at || '').slice(0, 10) + ' · ' + agreement.status);
    detailRows(box, [['Agreement', agreement.id], ['Accepted', agreement.accepted_at], ['Cancellation recorded', agreement.cancelled_at], ['Cancellation choice',
      agreement.cancellation_mode === 'immediate' ? 'Immediate' : agreement.cancellation_mode === 'period_end' ? 'End of paid period' : ''],
      ['Effective end (UTC)', agreement.effective_end]]);
    if (state.admin && !agreement.cancelled_at && agreement.status === 'open') {
      const quotes = state.data.quotes.filter(quote => quote.agreement_id === agreement.id);
      const today = new Date().toISOString().slice(0, 10);
      const outstanding = quotes.some(quote => !quote.declined_at && !quote.paid_at && quote.period_end >= today);
      if (quotes.length && !outstanding && quotes.every(quote => quote.currency === 'USD')) {
        addActionForm(box, 'Issue next monthly invoice', form => {
          confirmField(form, 'Issue the next monthly invoice at the agreed recurring price.');
          return () => mutate(state, 'billing_issue_invoice', { p_agreement_id: agreement.id }, 'Next invoice issued.', true);
        });
      }
      addActionForm(box, 'Log a support cancellation', form => {
        const mode = select(form, 'Payer’s original instruction', [['immediate', 'Stop immediately'], ['period_end', 'End of the paid period']]);
        const received = field(form, 'Original receipt date and time (UTC)', { type: 'datetime-local' });
        received.step = '1';
        received.max = new Date().toISOString().slice(0, 19);
        const reference = field(form, 'Original message or case reference', { maxLength: 200 });
        confirmField(form, 'I verified the original support notice, its timestamp and the payer’s instruction.');
        return () => mutate(state, 'billing_log_cancellation_notice', {
          p_agreement_id: agreement.id, p_mode: mode.value,
          p_received_at: new Date(received.value + 'Z').toISOString(), p_reference: reference.value.trim()
        }, 'Support notice recorded. Verify the cancellation to apply it.', true);
      });
      const requests = (state.data.requests || []).filter(request => !agreement.accepted_at || Date.parse(request.created_at) >= Date.parse(agreement.accepted_at));
      if (requests.length) {
        addActionForm(box, 'Verify cancellation', form => {
          const request = select(form, 'Cancellation request', requests.map(requestRow => [requestRow.id, requestRow.created_at + ' · ' + requestRow.email + ' · ' + requestRow.id]));
          const detail = el('p', '', 'whitespace-pre-line break-words text-sm');
          form.append(detail);
          const mode = select(form, 'Verified effective date', [['immediate','Immediately, from receipt'],['period_end','End of the paid period']]);
          request.addEventListener('change', () => {
            const requestRow = requests.find(item => item.id === request.value);
            detail.textContent = requestRow?.message || '';
            mode.value = requestRow?.cancellation_choice || '';
            mode.disabled = !!requestRow?.cancellation_choice;
          });
          confirmField(form, 'I verified the payer independently and matched this request to this agreement.');
          return () => mutate(state, 'billing_verify_cancellation', { p_agreement_id: agreement.id, p_request_id: request.value, p_mode: mode.value }, 'Cancellation recorded.');
        });
      }
    }
    parent.append(box);
  }

  function renderPayment(parent, state, payment) {
    const box = panel((payment.duplicate_of ? 'Duplicate receipt' : 'Payment') + ' · ' + money(payment.amount, payment.currency));
    detailRows(box, [['Receipt',payment.id],['Invoice or quote',payment.quote_id],['Reference',payment.reference],['Funds received', payment.received_at], ['Verified', payment.verified_at],['Original receipt',payment.duplicate_of]]);
    if (state.admin && payment.currency === 'USD' && !payment.duplicate_of) {
      addActionForm(box, 'Record duplicate payment', form => {
        const reference = field(form, 'Separate payment transaction reference');
        confirmField(form, 'I verified a second transfer of the same amount from the same payer.');
        return () => mutate(state, 'billing_record_duplicate', { p_payment_id:payment.id, p_reference:reference.value.trim() }, 'Duplicate receipt recorded for refund.', true);
      });
    }
    parent.append(box);
  }

  function renderRefund(parent, state, refund) {
    const box = panel('Refund · ' + money(refund.amount, refund.currency) + ' · ' + (refund.returned_at ? 'returned' : 'due ' + refund.due_on));
    detailRows(box, [['Refund',refund.id],['Original payment',refund.payment_id],['Reason',refund.reason],['Due by',refund.due_on],['Returned',refund.returned_at],['Transfer reference',refund.reference]]);
    if (state.admin && !refund.returned_at) {
      addActionForm(box, 'Record completed refund transfer', form => {
        const reference = field(form, 'Refund transfer reference');
        const returned = field(form, 'Funds returned at (UTC, defaults to now)', { type: 'datetime-local', required: false });
        returned.step = '1';
        confirmField(form, 'I verified repayment to the original payer in the original currency.');
        return () => mutate(state, 'billing_record_refund', {
          p_refund_id: refund.id, p_reference: reference.value.trim(),
          ...(returned.value && { p_returned_at: new Date(returned.value + 'Z').toISOString() })
        }, 'Refund transfer recorded.');
      });
    }
    parent.append(box);
  }

  function render(state) {
    const content = document.createDocumentFragment();
    if (state.admin) quoteForm(content, state);
    else {
      const cancel = el('a','Request plan cancellation',buttonClass);
      cancel.href = 'contact.html?request=cancellation#contactForm';
      content.append(cancel);
    }
    const { quotes, agreements = [], payments = [], refunds = [] } = state.data;
    for (const quote of quotes) renderQuote(content, state, quote, agreements);
    for (const agreement of agreements) renderAgreement(content, state, agreement);
    for (const payment of payments) renderPayment(content, state, payment);
    for (const refund of refunds) renderRefund(content, state, refund);
    const scheduled = state.data.scheduled_access || [];
    if (state.admin && scheduled.length) {
      const pending = panel('Scheduled paid access');
      for (const entry of scheduled) {
        detailRows(pending, [['Quote', entry.quote_id], ['Start (UTC)', entry.start_day],
          ['Activated', entry.finished_at], ['Last reviewed', entry.last_review_at]]);
      }
      if (scheduled.some(entry => !entry.finished_at && entry.start_day <= new Date().toISOString().slice(0, 10))) {
        pending.append(button('Check due access', () => mutate(state, 'billing_activate_due_entitlements',
          { p_account_id: state.accountId }, 'Checked scheduled access. Review any outstanding entries.')));
      }
      content.append(pending);
    }
    if (!quotes.length && !agreements.length && !payments.length && !refunds.length) {
      content.append(el('p','There are no monthly billing records for this account.', 'text-sm text-slate-600'));
    }
    state.list.replaceChildren(content);
  }

  function close() {
    if (!current) return;
    const dialog = current.dialog;
    current = null;
    dialog.close();
  }

  function open(options) {
    if (!options.accountId || !options.actorId) return;
    close();
    const dialog = el('dialog','','m-auto w-full max-w-2xl rounded-xl border border-slate-200 bg-white p-5 shadow-soft');
    dialog.style.maxHeight = '85vh';
    dialog.style.overflowY = 'auto';
    dialog.style.maxWidth = 'min(42rem, calc(100% - 2rem))';
    dialog.setAttribute('aria-labelledby','monthly-billing-title');
    const header = el('div','','mb-4 flex items-start justify-between gap-3');
    const heading = el('h2','Monthly billing','text-xl font-bold text-slate-900');
    heading.id = 'monthly-billing-title';
    const dismiss = button('Close', () => dialog.close());
    header.append(heading,dismiss);
    const list = el('div','','mt-3 space-y-3');
    const status = el('p','Loading billing records…','my-2 text-sm');
    status.setAttribute('aria-live','polite');
    const plans = (options.plans || []).filter(plan => plan.currency_code === 'USD');
    const state = { ...options, plans, dialog, list, status, keys: new Map(), busy: false };
    state.reload = button('Refresh billing records', () => refresh(state));
    dialog.append(header,el('p',options.accountName,'mb-3 break-words font-medium'),
      el('p','Pay Mushavo platform fees in USD. Your property and client currencies are separate.', 'mb-3 text-sm text-slate-600'),
      state.reload,status,list);
    dialog.addEventListener('close', () => {
      if (current === state) current = null;
      dialog.remove();
    },{ once:true });
    current = state;
    document.body.append(dialog);
    dialog.showModal();
    refresh(state);
  }

  window.MushavoMonthlyBilling = { open, close };
})();
