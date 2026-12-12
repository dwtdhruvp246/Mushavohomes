const fs = require("node:fs");
const path = require("node:path");
const { createHash, randomUUID } = require("node:crypto");
const { pages, cacheRules, pageRenderer } = require("./release-pages.cjs");

const projectRoot = path.resolve(__dirname, "..");
const outputDirectory = path.join(projectRoot, "dist");

const publicFiles = require("./public-files.json");
const deploymentVersion = randomUUID();
const render = pageRenderer(projectRoot, deploymentVersion);

fs.rmSync(outputDirectory, { recursive: true, force: true });
fs.mkdirSync(outputDirectory, { recursive: true });

for (const relativePath of publicFiles) {
  const sourcePath = path.join(projectRoot, relativePath);

  if (!fs.existsSync(sourcePath)) {
    throw new Error(`Required public file is missing: ${relativePath}`);
  }

  const destinationPath = path.join(outputDirectory, relativePath);
  fs.mkdirSync(path.dirname(destinationPath), { recursive: true });
  if (pages.includes(relativePath)) {
    fs.writeFileSync(destinationPath, render(relativePath, fs.readFileSync(sourcePath, "utf8")));
  } else {
    fs.copyFileSync(sourcePath, destinationPath);
  }
}

// Hash only the site's bare inline script blocks. The standard Alpine build
// still needs dynamic expressions. Offline retry is the sole event attribute.
function scriptHash(source) {
  // The HTML parser normalizes CRLF and CR before the browser checks CSP.
  const digest = createHash("sha256").update(source.replace(/\r\n?/g, "\n")).digest("base64");
  return `'sha256-${digest}'`;
}

const scriptHashes = new Set();
for (const file of pages) {
  const html = fs.readFileSync(path.join(outputDirectory, file), "utf8");
  for (const [, source] of html.matchAll(/<script>([\s\S]*?)<\/script>/gi)) {
    scriptHashes.add(scriptHash(source));
  }
}

const template = fs.readFileSync(path.join(projectRoot, "_headers"), "utf8")
  .replace("__MUSHAVO_SCRIPT_HASHES__", [...scriptHashes].join(" "))
  .replace("__MUSHAVO_RELOAD_HASH__", scriptHash("window.location.reload()"));
const policy = template.match(/^  Content-Security-Policy: (.+)$/m)?.[1];
if (!policy) throw new Error("Missing enforced content security policy.");
const headers = template.replace("__MUSHAVO_ENFORCED_POLICY__", policy) + "\n" + cacheRules;
if (headers.includes("__MUSHAVO_") || headers.split(/\r?\n/).some((line) => line.length > 2000)) {
  throw new Error("Invalid Cloudflare _headers template or line over 2,000 characters.");
}
fs.writeFileSync(path.join(outputDirectory, "_headers"), headers);

const serviceWorkerPath = path.join(outputDirectory, "sw.js");
const serviceWorkerMarker = "__MUSHAVO_BUILD_VERSION__";
const serviceWorkerSource = fs.readFileSync(serviceWorkerPath, "utf8");

if (!serviceWorkerSource.includes(serviceWorkerMarker)) {
  throw new Error("Service worker build-version marker is missing.");
}

fs.writeFileSync(
  serviceWorkerPath,
  serviceWorkerSource.replaceAll(serviceWorkerMarker, deploymentVersion)
);

// Only emit the public marker once all pages, headers and worker are ready.
fs.writeFileSync(path.join(outputDirectory, "version.json"), JSON.stringify({ version: deploymentVersion }));
console.log(`Prepared ${publicFiles.length + 1} public files in dist/ for ${deploymentVersion}.`);
