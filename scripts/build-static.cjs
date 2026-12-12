const fs = require("node:fs");
const path = require("node:path");
const { randomUUID, createHash } = require("node:crypto");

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
  "update-notice.js",
  "update-notice.css",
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
const deploymentVersion = randomUUID();
const serviceWorkerSource = fs.readFileSync(serviceWorkerPath, "utf8");

if (!serviceWorkerSource.includes(serviceWorkerMarker)) {
  throw new Error("Service worker build-version marker is missing.");
}

fs.writeFileSync(
  serviceWorkerPath,
  serviceWorkerSource.replaceAll(serviceWorkerMarker, deploymentVersion)
);

// All pages, including standalone policies and diagnostics, share the same
// release identity. Only changed scripts and styles need a new cache key.
const fingerprints = new Map();
for (const file of publicFiles.filter(file => /\.(js|css)$/.test(file))) {
  const bytes = fs.readFileSync(path.join(outputDirectory, file));
  fingerprints.set(file, createHash("sha256").update(bytes).digest("hex").slice(0, 16));
}

const headers = ["/version.json", "/sw.js", "/"];
for (const page of publicFiles.filter(file => file.endsWith(".html"))) {
  const target = path.join(outputDirectory, page);
  const source = fs.readFileSync(target, "utf8");
  if (!source.includes("</head>")) throw new Error(`Missing head in ${page}`);
  // Keep the offline fallback self-contained, so it can check on reconnect.
  const runtime = page === "offline.html"
    ? `<style>${fs.readFileSync(path.join(outputDirectory, "update-notice.css"), "utf8")}</style>
  <script>${fs.readFileSync(path.join(outputDirectory, "update-notice.js"), "utf8")}</script>`
    : '<link rel="stylesheet" href="/update-notice.css">\n  <script defer src="/update-notice.js"></script>';
  const html = source.replace("</head>", () =>
    `  <meta name="mushavo-build" content="${deploymentVersion}">\n  ${runtime}\n</head>`
  ).replace(/\b(?:src|href)="\/?([^":?#]+\.(?:js|css))"/g, (attr, file) =>
    fingerprints.has(file) ? attr.slice(0, -1) + `?v=${fingerprints.get(file)}"` : attr
  );
  fs.writeFileSync(target, html);
  headers.push("/" + page, "/" + path.basename(page, ".html"));
}

fs.writeFileSync(path.join(outputDirectory, "_headers"),
  headers.map(route => `${route}\n  Cache-Control: no-store\n`).join("\n"));
// Wrangler publishes dist as a unit. Never expose a version for a failed build.
fs.writeFileSync(path.join(outputDirectory, "version.json"), JSON.stringify({ version: deploymentVersion }));
console.log(`Prepared dist/ for ${deploymentVersion}.`);
