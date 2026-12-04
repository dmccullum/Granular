// The export writes hashed assets under dist/client/<base>/_next; the bucket serves dist/client at /<base>/,
// so move them to dist/client/_next.
import { cp, mkdir, rm } from "node:fs/promises";
import { join } from "node:path";

const base = (process.argv[2] ?? "").replace(/^\/+|\/+$/g, "");
if (!base) throw new Error("Usage: node scripts/prepare-site.mjs /granular");

const clientDirectory = join("dist", "client");
const prefixedAssets = join(clientDirectory, base, "_next");
const publishedAssets = join(clientDirectory, "_next");

await rm(publishedAssets, { force: true, recursive: true });
await mkdir(publishedAssets, { recursive: true });
await cp(prefixedAssets, publishedAssets, { recursive: true });
await rm(join(clientDirectory, base), { force: true, recursive: true });
