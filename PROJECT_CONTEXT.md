# ShunLink Monorepo — Project Context Guide

> Quick architectural & developer reference for making safe, consistent changes across the ShunLink repository (`/Users/arpitrameshsatpute/Code/Work/Shunlink`).
> Last verified against disk: **2026-12-03**. Never commit real credentials or secrets here; only env **keys** are listed.

---

## 1. High-Level Workspace Topology

| Directory | App Name | Purpose | Stack & DB | Default Local Port |
| --- | --- | --- | --- | --- |
| `tms/` | `tms-aggregator` | Primary Transporter Management System (Ops/Sales/Finance admin dashboard, Client Portal, Vendor Portal, Driver Web, GL Accounting, Juspay Payouts & Checkout, HERE Tracking, WhatsApp Quoting) | Next.js 14.2.35, React 18, NextAuth v4, Prisma 5 (`postgresql`, port `5433`), Redis + BullMQ (`6379`) | `:3000` |
| `Bidding/` | `shun-link-broker-os` | Public marketing website, `/ops` placement console, `/tms` enterprise console, `/mail` webmail, `/api/bidding-admin/**` proxy, and HTTP rewrite proxy for `/bidding/*` | Next.js 16.2.6, React 19, Drizzle ORM + Cloudflare D1/R2 (`wrangler` `getPlatformProxy`, `.wrangler/state`) | `:3001` |
| `Bidding/bidding/` | `shunlink-bidding` | Standalone Spot Freight Bidding Marketplace (`basePath: "/bidding"`): Shipper & Vendor portals, KYC onboarding, reverse auctions, admin quote curation, and async TMS handoff outbox | Next.js 15.3.3, React 19, Auth.js v5 (`next-auth@5`), Prisma 6 (`postgresql` `shunlink_bidding`, port `5434`), Pusher, Decimal.js | `:3002` (proxied at `:3001/bidding`) |
| `SarathiByShunlink/` | Driver mobile app | Bare React Native `0.88` CLI driver app (migrated from Expo `ShunlikSarathi/`) | React Native 0.88 CLI, targets TMS API (`https://test.shunlink.in` default) | Metro |
| `ShunlikSarathi/` | Legacy driver mobile | Original Expo / Expo Router driver app (has its own `AGENTS.md`) | Expo / React Native | Expo |

### Local Full-Stack Boot (`start.sh` / `stat.sh`)
- **`./start.sh`** (or `./stat.sh`):
  1. Starts Docker services (`tms/docker-compose.yml` Postgres `:5433` + Redis `:6379`, and `Bidding/bidding/docker-compose.yml` Postgres `:5434`). Use `--no-docker` if already running.
  2. Default (`--dev`): clears `.next/BUILD_ID` before dev (prevents Next dev vendor-chunk errors), runs `npm run dev:with-bidding` in `Bidding/` (starts `Bidding/bidding` on `:3002`, waits for `/bidding`, then starts `Bidding/` on `:3001` with `BIDDING_DEV_URL=http://127.0.0.1:3002`), and starts `tms/` (`npm run dev` on `:3000`).
  3. `--prod` (plus optional `--skip-build` / `--force-build`): builds apps as needed and boots `next start`.

### Cross-App Communication Rules (Strict Database Isolation)
- **`tms`, `Bidding/`, and `Bidding/bidding/` NEVER share a database.** Each app owns its own schema and connects strictly over HTTP REST APIs protected by shared bearer/header secrets and HMAC actor attestation.
- **Routing / Proxy Boundary:**
  - `Bidding/next.config.ts` (`rewrites`) and `Bidding/middleware.ts` proxy `/bidding` and `/bidding/:path*` → `BIDDING_DEV_URL ?? BIDDING_SERVICE_URL ?? "http://localhost:3002"`.
  - **Nginx / reverse-proxy rule:** Always match `location = /bidding` and `location /bidding/` (with trailing slash) — never `location /bidding` without trailing slash, or TMS's `/bidding-management` route will be hijacked.
  - Because `Bidding/bidding` defaults to `NEXT_PUBLIC_BASE_PATH="/bidding"`, every internal route inside `Bidding/bidding/app/` lives at root (`/client/...`, `/vendor/...`) and is served externally under `/bidding/...`. Always build links and asset URLs with `linkPath()` / `withBasePath()` (`Bidding/bidding/src/lib/env.ts`).

---

## 2. TMS (`tms/`) — Deep Context

### Core Commands
Run inside `tms/`:
- Dev / Build / Start: `npm run dev` (runs `scripts/check-whatsapp-tunnel.mjs && next dev`), `npm run build` (`prisma generate && next build`), `npm run start`
- Quality: `npm run typecheck` (`tsc --noEmit`), `npm run lint`, `npm test` (`vitest run`, node env, `105` test files under `src/lib/`)
- Database: `npm run db:generate`, `npm run db:migrate`, `npm run db:migrate:deploy`, `npm run db:seed`, `npm run db:sync-permissions` (`tsx scripts/sync-permissions.ts`), `npm run accounting:init` (`tsx scripts/init-accounting.ts`)
- BullMQ Workers: `npm run worker:email` (`scripts/email-worker.ts`), `npm run worker:payment` (`scripts/payment-worker.ts`), `npm run worker:sla` (`scripts/sla-escalation-worker.ts`)
- Ops Utilities: `npm run finance:reconcile`, `npm run bidding:smoke`, `npm run whatsapp:check`, `npm run whatsapp:simulate`

### Key Schema Domains (`tms/prisma/schema.prisma`)
Note: `tms/ARCHITECTURE.md` describes an older v1.0 layout; **`tms/prisma/schema.prisma` and `tms/src/**` are authoritative.**
- **Indent is the operational source of truth:**
  - Pre-indent demand: `Requirement` → `Indent` (`source: ADMIN | REQUIREMENT | IMPORT | BIDDING`, `allocationMode: BIDDING | MANUAL`, optional `biddingLoadRequirementId` / `biddingBidId` / `biddingBidAcceptanceId` / `biddingHandoffKey`, traced by `BiddingIntegrationHandoff`).
  - Indent children: `IndentConsignment`, `IndentEwayBill`, `IndentLoadingLocation`, `IndentUnloadingLocation`, `IndentCargo`, `IndentClientFreight`, `IndentLine`, `VendorQuote` (`PORTAL | WHATSAPP`), `IndentAllocation`, `IndentPayment`, release scoping (`IndentReleaseCity`, `IndentReleaseZone`, `IndentVendorRelease`), `WhatsAppQuoteSession` (`/quote/[token]`), `WhatsAppInboundEvent`.
- **Execution & Tracking:** `Trip` (`lrNumber`, client/vendor rates, margin, loading/unloading charges, `trackingMode: GPS | CELL`, origin/dest/current coordinates, `expectedEndAt`), `IndentPod` (`PENDING_VERIFICATION | VERIFIED | BAD_POD` + SLA + `previousPodId`), `TrackingPing`, `CellTower`, `ImportantEvent`, `SlaTask` (`ADVANCE_REQUEST | BAD_POD | INVOICE | BALANCE_PAYMENT`).
- **Partners & Fleet:** `Client` (+ `ClientAddress`, `ClientCommercial`, `biddingCompanyId`, `biddingApplicationId`, Surepass GST verification), `Vendor` (+ `VendorAddress`, `VendorCommercial`, `VendorDeliveryZone`, `biddingCompanyId`, `biddingApplicationId`, Surepass GST verification), `Vehicle` (+ `VehicleCompliance`, `VehicleTelematics`), `Driver` (`dlNumber @unique`, phone non-unique, `deviceType: SMARTPHONE | FEATURE_PHONE`, Surepass DL verification, HMAC-SHA256 `otpCode`).
- **Finance & Accounting:** `ClientInvoice` / `ClientInvoiceLine`, `InvoiceTask`, `ClientPayment`, `InboundPaymentOrder` / `InboundPaymentRefund` / `InboundPaymentOutbox` (Juspay Hypercheckout), `VendorPayment`, `TripCharge`, `VendorTripPayable` / `VendorTripPayableAdjustment`, `VendorBalancePaymentTask` / `VendorBalancePayment`, `AdvanceRequest`, `OutboundPayment` / `PaymentAttempt` / `VendorBeneficiary` / `PaymentApproval` / `PaymentWebhookEvent` / `PaymentOutbox`, General Ledger (`ChartOfAccount`, `AccountingPeriod`, `JournalEntry`, `JournalLine`), `FinancialNote` (`DEBIT_NOTE | CREDIT_NOTE`), bank/gateway reconciliation imports.

### Auth, Roles & 3-Layer RBAC
- **Auth (`tms/src/lib/auth.ts`):** NextAuth v4 JWT sessions. Supports email/phone + bcrypt password (with login portal validation + rate limit `8 attempts / 5 min`) OR Driver OTP login (`dlNumber` + `verifyDriverOtpSecure`), plus Superadmin portal impersonation (`PortalAccessSession`, `token.portalAccess`).
- **9 Roles (`tms/src/lib/teams.ts`):**
  - Internal (`INTERNAL_ROLES`): `SUPER_ADMIN`, `ADMIN`, `SALES`, `OPERATIONS`, `FINANCE`, `VENDOR_TEAM` (mapped to `TeamCode`).
  - Portal (`PORTAL_ROLES`): `CLIENT` (`/portal/client`), `VENDOR` (`/portal/vendor`), `DRIVER` (`/driver`).
- **3 Enforcement Layers:**
  1. `tms/src/middleware.ts`: Redirects guests to `/welcome`, gates `/superadmin` to `realRole === "SUPER_ADMIN"`, enforces `apiAllowed(role, method, pathname)` on APIs and isolates portal routes. Public exemptions include `/api/auth`, `/api/health`, `/api/webhooks`, `/api/integration/bidding`, `/api/drivers/otp`, `/api/drivers/register`, `/login`, `/signup`, `/welcome`, `/quote`.
  2. Server layouts (`tms/src/app/(dashboard)/layout.tsx` via `enforceDashboardRouteAccess()` in `src/lib/page-auth.ts` + `src/lib/route-access*.ts` + `src/lib/nav-permissions.ts`; Client/Vendor portal layouts check `OnboardingCase` status and can restrict UI via `.client-portal-view-only`).
  3. Permission Engine (`tms/src/lib/permissions.ts`, `tms/src/lib/services/permission.service.ts`): **78 granular `PERMISSION_KEYS`**. Users have `accessMode: INHERIT_ROLE` (`DEFAULT_ROLE_PERMISSIONS[role]` + `RolePermission` + `UserPermission` overrides) or `CUSTOM_ROLES` (`UserAccessRole` bundles + `UserPermission` overrides; bypasses team nav gates). `SUPER_ADMIN` gets all keys unless impersonating.

### Major Route Groups (`tms/src/app/`)
- Public/Auth: `/welcome`, `/login` (`/client`, `/vendor`, `/employee`, `/driver`), `/signup`, `/quote/[token]`, `/capture`, `/onboard/*`
- Internal Dashboard (`(dashboard)/`): `/`, `/indents/**`, `/placement`, `/onboarding`, `/onboarding-requests/**`, `/requirements/**`, `/trips/**`, `/pods`, `/clients/**`, `/vendors/**`, `/vehicles/**`, `/drivers/**`, `/invoices/**`, `/receivables`, `/payables`, `/client-payments`, `/payments`, `/advance-payments/**`, `/balance-payments`, `/outbound-payments`, `/finance/trips/[tripId]`, `/financial-notes/**`, `/accounting/**`, `/bidding-management/**`, `/reports`, `/notifications`, `/users`, `/access-roles`, `/permissions`, `/audit`, `/settings/**`, `/superadmin/portal-access`
- Portals: `/portal/client/**`, `/portal/vendor/**`, `/driver/**`

### Key Integrations in TMS
- **Bidding S2S (`tms/src/app/api/integration/bidding/*`, `tms/src/lib/integration/bidding/*`, `tms/src/lib/services/bidding-integration.service.ts`):**
  - Inbound authenticated by `BIDDING_TMS_INTEGRATION_SECRET`: `POST /verify-credentials`, `POST /onboarding-sync`, `POST /onboarding-approved`, `POST /award-handoff`, plus scoped read/POD endpoints (`/vendor/trips*`, `/vendor/payments-summary`, `/client/invoices*`, `/client/payments`) matched via `biddingCompanyId`.
  - Outbound Admin Proxy (`tms/src/app/api/bidding-proxy/[...path]/route.ts`, `tms/src/lib/integration/bidding/proxy.ts`) and Onboarding Decision notify (`tms/src/lib/integration/bidding/onboarding-decision.ts`) call `BIDDING_SERVICE_URL` + `/bidding/api/...`.
- **Maps & Tracking (`tms/src/lib/maps/*`, `tms/src/lib/services/trip-map-display.service.ts`):** `MAPS_PROVIDER` (`here` | `google` | `mapbox` | `osm` | `nominatim`), HERE Routing v8 (`truck` with `car` fallback) & Geocoding, `PICKUP_REACHED_RADIUS_M = 4000`.
- **Payments (`tms/src/lib/payments/*`):** Juspay Hypercheckout (`InboundPaymentOrder`), Payouts (`OutboundPayment`), webhook verification (`/api/webhooks/payments`), BullMQ `payment-worker`.
- **Notifications (`tms/src/lib/notify.ts`, `tms/src/lib/adapters/whatsapp.ts`):** WhatsApp Cloud API (`v20.0`) sent synchronously + Resend email queued to BullMQ `email-worker` (sync fallback when Redis is unavailable).
- **KYC & E-Way Bill (`tms/src/lib/integrations/*`):** Mock/live (`INTEGRATION_MODE`) Surepass (GST/RC/DL) & Perione/Surepass E-Way Bill.

---

## 3. Bidding Root App (`Bidding/`) — Deep Context

- **Architecture:** `next.config.ts` externalizes `["wrangler", "miniflare", "workerd", "sharp"]`. D1/R2 state persists under `.wrangler/state` via `Bidding/db/cloudflare-env.ts` + Drizzle schema (`Bidding/db/schema.ts`, SQL migrations in `Bidding/drizzle/` `0000`–`0011`).
- **Routes (`Bidding/app/`):**
  - Public Marketing (`/` + `/[...slug]`, `/enquire`, `/find-freight`, `/team`, `/track/[token]`): CSS under `Bidding/app/marketing/{marketing,cinematic,shunassist}.css`, marketing helpers in `Bidding/app/marketing/{navigation,bidding-links}.ts`.
  - Internal Workspaces (behind Caddy basic auth in prod): `/ops` (`CoreApp`), `/tms` (`TransporterTmsApp` + `BiddingApprovalSection` / `BiddingAuctionDeskSection`), `/tms/bidding/auctions/[auctionId]`, `/mail` (`WebmailApp` via Resend webhook `/api/resend/webhook` + `__Host-shunlink_mail_session` cookie).
  - Admin Proxy (`/api/bidding-admin/**` via `Bidding/db/bidding-admin-proxy.ts` + `tms-employee-session.ts`): forwards requests to `Bidding/bidding` `/api/internal/tms-admin/*` (with HMAC actor attestation headers + `BIDDING_TMS_ADMIN_SECRET`) and `/api/admin/*`.
- **Commands (`Bidding/`):** `npm run dev:with-bidding`, `npm run start:with-bidding`, `npm run dev`, `npm run build`, `npm test` (`scripts/run-tests.mjs` — builds & tests rendered HTML + Resend helpers), `npm run lint`, `npm run db:generate`.

---

## 4. Bidding Marketplace App (`Bidding/bidding/`) — Deep Context

### Core Commands
Run inside `Bidding/bidding/`:
- Dev / Build / Start: `npm run dev` (`--port 3002`), `npm run build`, `npm run start` (`--port 3002`)
- Quality: `npm run typecheck` (`tsc --noEmit`), `npm run lint`, `npm test` (`node --import tsx --test tests/**/*.test.ts`)
- DB & Outbox: `npm run db:generate`, `npm run db:migrate`, `npm run db:migrate:deploy`, `npm run db:seed`, `npm run outbox:process`, `npm run outbox:worker`

### Auth, Access & Onboarding (`src/lib/auth/`, `src/lib/authorization/`)
- **Edge Middleware (`Bidding/bidding/middleware.ts` → `src/lib/auth/middleware.ts`):** Uses `edgeAuthConfig` (JWT 12h sessions), repairs accidental `/bidding/bidding/...` paths, redirects `/` based on session, and guards authenticated routes.
- **Dual Credential Auth:** Checks local bcrypt `User.passwordHash`, or falls back to TMS `POST /api/integration/bidding/verify-credentials` and auto-provisions an approved local `User` + `Company` + `PlatformMembership` via `provisionLocalUserFromTms`.
- **Persona Gate & Onboarding:** `getBiddingAccess` & `enforceRouteAccess` step users through `/verify` → `/onboarding` → `/client/dashboard` or `/vendor/dashboard`. Operational client/vendor actions require `requireApprovedOnboarding` (`Company.status === "ACTIVE"` and `OnboardingApplication.status === "APPROVED"`).
- **KYC Storage:** `local` storage (`.data/kyc/`) blocked in production unless `BIDDING_ALLOW_LOCAL_KYC_STORAGE=true`; `s3` is currently a `503` stub.

### Reverse Auction & TMS Handoff Lifecycle (`src/lib/auction/`, `src/lib/integration/`)
1. **Create & Publish (`LoadRequirement`):** Shipper publishes (`DRAFT` → `PUBLISHED`) with required `clientBudgetAmount` and `timing.bidDurationHours` (min 2h); snapshots `PricingPolicyVersion` (`Decimal.js`, `ROUND_HALF_UP`, 2dp INR).
2. **Start Auction (`Auction`):** Admin/ops starts auction (`PUBLISHED` → `AUCTION_LIVE`), setting `scheduledCloseAt = min(startedAt + bidDurationHours, pickupAt - 1h)`. Unless `BIDDING_AUTO_OPENING_BID=false`, `placeAutomatedOpeningBid` posts a house-vendor opening bid below budget (default 5% discount via `BIDDING_OPENING_BID_MARGIN_RATE`) and sets `vendorsUnlockedAt`.
3. **Bidding:** External vendors must beat `currentLowestPrice` by `MIN_BID_DECREMENT_INR = 100`, cannot outbid themselves as L1, and use optimistic concurrency (`Auction.version` → `409 AUCTION_VERSION_CONFLICT` on races). Pusher broadcasts `price_drop` / `auction_closed` on `auction_${auctionId}` (`src/hooks/useAuctionRealtime.ts`).
4. **Close & Curate:** Closes manually, lazily (`tryCloseAuctionIfDue`), or via `POST /api/cron/close-auctions` (`CRON_SECRET`) → `AUCTION_CLOSED` / `CLOSED`. Admin curates 1–5 non-house `CuratedQuote` rows (`CURATED`) with `vendorPrice` and `clientPrice`.
5. **Award & Outbox Handoff:** Client picks a quote and accepts penalty terms (`awardCuratedQuote` → `AWARDED`), enqueues `TMS_CURATED_AWARD_HANDOFF_REQUESTED` (`OutboxEvent` / `TripLink`) and triggers an inline handoff to TMS `POST /api/integration/bidding/award-handoff`. Unfinished events are drained safely via PostgreSQL `FOR UPDATE SKIP LOCKED` with `outbox:worker`.

---

## 5. UI Theme, Responsive & Component Conventions (Must Preserve)

### Design Tokens & Visual Identity
- **TMS (`tms/src/app/globals.css`, `tailwind.config.js`):** Light-mode-only theme (`#F8F7F4` / `40 20% 97%` warm off-white canvas, `#000000` black sidebars & primary buttons, `#F5D33C` ShunLink yellow accents & active sidebar pills). Fonts: `Source_Sans_3` (body), `Plus_Jakarta_Sans` (headings), `Caveat` (`font-script`).
- **Bidding Portal (`Bidding/bidding/app/globals.css`, `components.json`):** `:root` dark midnight (`#07080c`), while authenticated workspaces apply `.persona-client` / `.persona-vendor` light canvas (`#ffffff` / `#F4F7FB`) with ShunLink yellow (`#F5D33C` / `#FACC15`), dark ink (`#141414` / `#0F172A`), and `#0B132B` deep-navy shell banners/sidebars (`BiddingAppShell`, `AppSidebar`, `ClientPageShell`, `VendorPageShell`). `ShipperHero` (`shipper-top-bar.tsx`) blends the truck banner seamlessly with a multi-stop `#0B132B` horizontal gradient from the sidebar, a top chrome vignette, and a feathered bottom `#F4F7FB` mist gradient into which `ClientPageShell` / `VendorPageShell` float (`-mt-6 lg:-mt-8` when `!heroFooter`). Uses Tailwind v4, shadcn (`new-york`), `GeistSans` / `GeistMono`, and `motion/react`.
  - **Auth Screens (`Bidding/bidding/src/components/auth/auth-shell.tsx`, `auth-login-background.tsx`):** Full-bleed looping WebM video background ([login-background.webm](file:///Users/arpitrameshsatpute/Code/Work/Shunlink/Bidding/bidding/public/auth/login-background.webm), registered in `src/lib/client-assets.ts`), right-aligned glass form card, desktop `lg:` hides duplicate HTML `BrandMark`/`ShunLink Website` (preserving them on `< lg` mobile/tablet where `object-cover` crops the video edges) with `lg:mt-20` spacing above `PersonaSwitch`.
- **Marketing Site (`Bidding/app/marketing/*.css`):** Deep navy (`#04182f`), blue (`#0878d1`), cyan (`#4bb9ff`).

### Cross-Cutting UI Rules & Patterns
- **Route Arrows (`City → City`):**
  - **Bidding:** Always use `<RouteSummaryInline summary={...} />` (`Bidding/bidding/src/components/bidding/route-visual.tsx`) rather than raw `→` text or dashed spans. Renders a proportional `<ArrowRight className="size-[0.95em] shrink-0 text-black" />` by default (pass `arrowClassName="text-white"` on dark `#0B132B` hero headers like `vendor-requirement-detail.tsx`). **Important:** never pass `block` in `className` to `RouteSummaryInline`, as `tailwind-merge` strips `flex` and breaks alignment.
  - **TMS:** Use `<RouteInline route={...} />` (`tms/src/components/route-inline.tsx`) for route labels, headers, portal cards/tables, and `DataTable` (`key === "route"` is wired automatically in `tms/src/components/data-table.tsx`). Do **not** pass React elements into `<option>`, `title={...}`, CSV export, or search strings.
- **Responsive Layouts:**
  - Always use dynamic viewport height (`h-dvh`, `min-h-dvh`) rather than `100vh`/`h-screen` on app shells (`tms/src/components/app-shell.tsx`, portal layouts, `Bidding/bidding/src/components/auth/auth-shell.tsx`) so mobile browser chrome doesn't clip content.
  - Guard horizontal overflow inside grid/flex columns (`min-w-0` + `overflow-x-hidden` on `<main>`, `shrink-0` on `MobileNav` triggers).

---

## 6. Environment Variable Keys Reference (Keys Only — Never Commit Values)

### `tms/.env` (`tms/.env.staging.example`, `tms/env.maps.example`)
- **Core:** `DATABASE_URL`, `DIRECT_URL`, `REDIS_URL`, `NEXTAUTH_URL`, `PUBLIC_BASE_URL`, `NEXTAUTH_SECRET`, `NEXT_PUBLIC_APP_URL`, `APP_URL`, `CHROME_PATH`
- **Comms & Workers:** `RESEND_API_KEY`, `MAIL_FROM`, `EMAIL_WORKER_CONCURRENCY`, `PAYMENT_WORKER_CONCURRENCY`, `NOTIFY_PROVIDER`, `WHATSAPP_TOKEN`, `WHATSAPP_PHONE_ID`, `WHATSAPP_VERIFY_TOKEN`, `WHATSAPP_APP_SECRET`, `WHATSAPP_BID_TEMPLATE_NAME`, `WHATSAPP_BID_TEMPLATE_LANGUAGE`, `WHATSAPP_BID_TEMPLATE_URL_MODE`
- **Storage & KYC:** `STORAGE_DRIVER`, `INTEGRATION_MODE`, `INTEGRATION_PROVIDER`, `SUREPASS_MODE`, `SUREPASS_BASE_URL`, `SUREPASS_API_KEY`, `SUREPASS_GST_ENDPOINT`, `SUREPASS_RC_ENDPOINT`, `SUREPASS_DL_ENDPOINT`, `SUREPASS_EWAY_FETCH_ENDPOINT`, `SUREPASS_EWAY_GENERATE_ENDPOINT`, `SUREPASS_TIMEOUT_MS`, `EWAY_API_BASE_URL`, `EWAY_API_STYLE`, `EWAY_CLIENT_ID`, `EWAY_CLIENT_SECRET`, `EWAY_EMAIL`, `EWAY_GSTIN`, `EWAY_IP_ADDRESS`, `EWAY_GET_PATH`
- **Maps:** `MAPS_PROVIDER`, `NEXT_PUBLIC_MAPS_PROVIDER`, `HERE_API_KEY`, `NEXT_PUBLIC_HERE_API_KEY`, `HERE_ROUTING_TRANSPORT_MODE`, `GOOGLE_MAPS_API_KEY`, `NEXT_PUBLIC_GOOGLE_MAPS_API_KEY`, `MAPBOX_ACCESS_TOKEN`, `NEXT_PUBLIC_MAPBOX_ACCESS_TOKEN`, `NEXT_PUBLIC_MAP_TILE_URL`
- **Payments:** `PAYMENT_GATEWAY_PROVIDER`, `PAYMENT_WEBHOOK_SECRET`, `PAYMENT_WEBHOOK_SECRET_<PROVIDER>`, `JUSPAY_API_KEY`, `JUSPAY_MERCHANT_ID`, `JUSPAY_PAYMENT_PAGE_CLIENT_ID`, `JUSPAY_API_BASE`, `JUSPAY_MAX_CHECKOUT_RUPEES`, `JUSPAY_WEBHOOK_USERNAME`, `JUSPAY_WEBHOOK_PASSWORD`, `JUSPAY_PAYOUT_WEBHOOK_USERNAME`, `JUSPAY_PAYOUT_WEBHOOK_PASSWORD`
- **Bidding Bridge:** `BIDDING_SERVICE_URL`, `NEXT_PUBLIC_BIDDING_SERVICE_URL`, `BIDDING_TMS_ADMIN_SECRET`, `BIDDING_TMS_INTEGRATION_SECRET`, `NEXT_PUBLIC_BIDDING_ADMIN_UI_ENABLED`, `BIDDING_ADMIN_UI_ENABLED`, `NEXT_PUBLIC_BIDDING_PUSHER_KEY`, `NEXT_PUBLIC_BIDDING_PUSHER_CLUSTER`

### `Bidding/.env` & `Bidding/bidding/.env` (`Bidding/bidding/.env.example`)
- **Root (`Bidding/`):** `TMS_INTEGRATION_BASE_URL`, `BIDDING_TMS_INTEGRATION_SECRET`, `BIDDING_TMS_ADMIN_SECRET`, `BIDDING_PUBLIC_ORIGIN`, `BIDDING_DEV_URL`, `BIDDING_SERVICE_URL`, `RESEND_API_KEY`, `RESEND_WEBHOOK_SECRET`, `WEBMAIL_HRITESH_HASH`, `WEBMAIL_GAURAV_HASH`, `WEBMAIL_SUUNIL_HASH`, `WEBMAIL_FOUNDER_HASH`, `NEXT_PUBLIC_PUSHER_KEY`, `NEXT_PUBLIC_PUSHER_CLUSTER`, `SITE_PORT`, `BIDDING_PORT`
- **Bidding App (`Bidding/bidding/`):** `DATABASE_URL`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `BIDDING_DB_PORT`, `BIDDING_PORT`, `AUTH_SECRET`, `AUTH_URL`, `NEXT_PUBLIC_BASE_PATH`, `NEXT_PUBLIC_MAIN_SITE_URL`, `CRON_SECRET`, `BIDDING_REQUIRE_EMAIL_VERIFICATION`, `BIDDING_ALLOW_EMAIL_VERIFICATION_BYPASS`, `BIDDING_DEV_OTP_ADAPTER`, `BIDDING_STORAGE_DRIVER`, `BIDDING_STORAGE_LOCAL_PATH`, `BIDDING_ALLOW_LOCAL_KYC_STORAGE`, `TMS_INTEGRATION_BASE_URL`, `BIDDING_TMS_INTEGRATION_SECRET`, `BIDDING_TMS_ADMIN_SECRET`, `BIDDING_OUTBOX_PROCESSOR_SECRET`, `BIDDING_PUBLIC_ORIGIN`, `NEXT_PUBLIC_BIDDING_PUBLIC_ORIGIN`, `OUTBOX_MAX_RETRIES`, `OUTBOX_POLL_INTERVAL_MS`, `OUTBOX_PROCESSING_LEASE_MS`, `BIDDING_HOUSE_VENDOR_COMPANY_ID`, `BIDDING_HOUSE_VENDOR_USER_ID`, `BIDDING_AUTO_OPENING_BID`, `BIDDING_OPENING_BID_MARGIN_RATE`, `RESEND_API_KEY`, `RESEND_FROM`, `SMTP_*`, `TWILIO_*`, `PUSHER_*`, `NEXT_PUBLIC_PUSHER_*`

---

## 7. Pre-Change Verification Checklist

Before finishing any edit in this repo:
1. Run typechecks in every touched app:
   - `Bidding/bidding/node_modules/.bin/tsc -p Bidding/bidding/tsconfig.json --noEmit`
   - `Bidding/node_modules/.bin/tsc -p Bidding/tsconfig.json --noEmit`
   - `tms/node_modules/.bin/tsc -p tms/tsconfig.json --noEmit`
2. Run relevant tests:
   - `cd Bidding/bidding && npm test` (note: `tests/client-requirements/service.test.ts` requires PostgreSQL on `:5434`; pure unit suites run standalone via `node --import tsx --test tests/<suite>`)
   - `cd Bidding && npm test`
   - `cd tms && npm test` (Vitest unit suite under `src/**/*.test.ts`)
3. If editing auth/basePath/proxy code, verify both `/bidding` proxied via `Bidding/` (`:3001/bidding`) and direct `:3002/bidding`, plus TMS ↔ Bidding S2S calls (`scripts/bidding-integration-smoke.sh` in `tms/`).
