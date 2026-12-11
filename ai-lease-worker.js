// The lease preparation worksheet runs in the browser. Older clients may still
// reach this separate Worker. Do not read their payload or contact a provider.
export default {
  fetch() {
    return Response.json(
      { error: 'External lease drafting is unavailable. Open the current app to prepare a lease worksheet.' },
      { status: 503, headers: { 'Cache-Control': 'no-store' } }
    );
  }
};
