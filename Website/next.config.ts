import type { NextConfig } from "next";

// `pnpm build:site` exports static files for https://apps.danielm.cc/granular/ (see ../scripts/deploy-site.sh).
const basePath = process.env.NEXT_PUBLIC_BASE_PATH;

const nextConfig: NextConfig = {
  ...(basePath
    ? {
        output: "export",
        assetPrefix: basePath,
        trailingSlash: true,
      }
    : {}),
};

export default nextConfig;
