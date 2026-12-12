const fs = require("node:fs");
const path = require("node:path");

const projectRoot = path.resolve(__dirname, "..");
const outputDirectory = path.join(projectRoot, "dist");

const publicFiles = [
  "index.html",
  "about.html",
  "pricing.html",
  "terms.html",
  "privacy.html",
  "contact.html",
  "available-units.html",
  "client.html",
  "landlord-signup.html",
  "tenant-signup.html",
  "pwa-diagnostics.html",
  "i18n.js",
  "signup-markets.js",
  "listing-photos.js",
  "monthly-billing.js",
  "login-security.js",
  "password-security.js",
  "session-security.js",
  "private-downloads.js",
  "assets/site.css",
  "assets/supabase.js",
  "assets/alpine.js",
  "assets/jspdf.js",
  "assets/qrcode.js",
  "assets/third-party-notices.txt",
  "assets/fonts/inter.css",
  "assets/fonts/inter-cyrillic-ext-wght-normal.woff2",
  "assets/fonts/inter-cyrillic-wght-normal.woff2",
  "assets/fonts/inter-greek-ext-wght-normal.woff2",
  "assets/fonts/inter-greek-wght-normal.woff2",
  "assets/fonts/inter-latin-ext-wght-normal.woff2",
  "assets/fonts/inter-latin-wght-normal.woff2",
  "assets/fonts/inter-vietnamese-wght-normal.woff2",
  "mushavo-logo.png",
  "manifest.webmanifest",
  "pwa-register.js",
  "sw.js",
  "offline.html",
  "icons/pwa-192.png",
  "icons/pwa-512.png",
  "icons/pwa-maskable-192.png",
  "icons/pwa-maskable-512.png",
  "icons/apple-touch-icon.png",
];

fs.rmSync(outputDirectory, { recursive: true, force: true });
fs.mkdirSync(outputDirectory, { recursive: true });

for (const relativePath of publicFiles) {
  const sourcePath = path.join(projectRoot, relativePath);

  if (!fs.existsSync(sourcePath)) {
    throw new Error(`Required public file is missing: ${relativePath}`);
  }

  const destinationPath = path.join(outputDirectory, relativePath);
  fs.mkdirSync(path.dirname(destinationPath), { recursive: true });
  fs.copyFileSync(sourcePath, destinationPath);
}

const serviceWorkerPath = path.join(outputDirectory, "sw.js");
const serviceWorkerMarker = "__MUSHAVO_BUILD_VERSION__";
const deploymentVersion = (
  process.env.CF_PAGES_COMMIT_SHA ||
  process.env.GITHUB_SHA ||
  process.env.CF_DEPLOYMENT_ID ||
  new Date().toISOString()
).replace(/[^a-zA-Z0-9._-]/g, "-");
const serviceWorkerSource = fs.readFileSync(serviceWorkerPath, "utf8");

if (!serviceWorkerSource.includes(serviceWorkerMarker)) {
  throw new Error("Service worker build-version marker is missing.");
}

fs.writeFileSync(
  serviceWorkerPath,
  serviceWorkerSource.replaceAll(serviceWorkerMarker, deploymentVersion)
);

console.log(
  `Prepared ${publicFiles.length} public files in dist/ for ${deploymentVersion}.`
);
