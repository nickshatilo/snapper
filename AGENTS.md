## Code Signing

Always use Apple identity signing. Never use ad-hoc signing. All builds must be signed with a valid Apple Developer certificate.

## Releases

- Version is defined in `project.yml` (`MARKETING_VERSION`); bump `CURRENT_PROJECT_VERSION` with it to `major*10000 + minor*100 + patch` (e.g. `1.8.1` → `10801`) — the release workflow checks they match
- Release artifacts go in `dist/{version}/` — DMG and ZIP
- GitHub releases at https://github.com/nickshatilo/snapper/releases
- Tag format: `v{major}.{minor}.{patch}` (e.g. `v1.5.0`)
- DMG naming: `Snapper-{version}.dmg` (e.g. `Snapper-1.1.0.dmg`)
- **Website**: `downloadUrl` in `website/src/pages/index.astro` uses the stable `Snapper-latest.dmg` release asset; every release must publish that alias alongside the versioned DMG

## Website

- The Astro site for snapper.tools lives in `website/`. Run `npm ci` and `npm run build` there.
- Run `npx playwright install --only-shell chromium webkit` and `npm test` after building the site.
- The site runs on Cloudflare as the `snapper-site` Worker, configured in `website/wrangler.jsonc`. [The website workflow](.github/workflows/website.yml) builds and tests site changes, deploys from `main` and uploads previews for pull requests from this repository. It uses the `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` repository secrets. Deploy by hand from `website/` with `npx wrangler deploy`.
- Keep `downloadUrl` in `website/src/pages/index.astro` pointed at the stable `Snapper-latest.dmg` asset.
