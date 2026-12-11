# Mushavo Homes

The public web app serves its JavaScript libraries, styles, fonts and invitation QR codes from its own origin. Run `npm ci --ignore-scripts` with Node.js 22 or later and then `npm run build` to regenerate the locked browser assets and prepare `dist/`. Keep regenerated `assets/` files with changes to dependencies or Tailwind classes. `node scripts/build-static.cjs` also packages the checked-in public assets without installing dependencies.

Third-party licenses ship in [the browser distribution](assets/third-party-notices.txt).

Run `npm test` for the Node and database regressions. For the browser journeys, run `npx playwright install chromium`, `npm run build` and `npm run test:browser`. The [account-access rehearsal](docs/ACCOUNT_ACCESS.md) also exercises the native PostgREST HTTP boundary.
