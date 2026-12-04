# Granular Website

The public landing page for [Granular](https://github.com/dmccullum/Granular), a native macOS app for adding a film-like finish to still images.

## Local development

Requires Node.js 22.13 or newer.

```bash
pnpm install
pnpm dev
```

The site is available at the local address printed by the development server.

## Build

```bash
pnpm build
```

The page is built with React and vinext. Its motion effects respect the system’s Reduce Motion preference.

## Deploy

```bash
../Scripts/deploy-site.sh
```

Runs `pnpm build:site` (a static export with base path `/granular`) and uploads `dist/client` to the R2 bucket `danielm-apps` under `granular/`, served at https://apps.danielm.cc/granular/. Needs a logged-in `wrangler` (or `npx`).
