# Zayka Client Provisioning System

Automated, industry-grade onboarding for new restaurant clients on the Zayka platform.  
Turns a 3-hour manual process into a **sub-10-minute automated run**.

---

## What It Does

| Step | Action | Time |
|------|--------|------|
| 1 | Validates all inputs and environment | < 1s |
| 2 | Verifies Firebase CLI authentication | < 2s |
| 3 | Checks registry for duplicates (prevents double-onboarding) | < 2s |
| 4 | Creates the Firebase project | ~30s |
| 5 | Enables Firestore + Auth APIs | ~60s |
| 6 | Deploys security rules + indexes | ~2 min |
| 7 | Seeds all 12 Firestore collections | ~10s |
| 8 | Creates super-admin Firebase Auth user | < 5s |
| 9 | Registers client in master registry | < 5s |
| 10 | Generates JSON audit report | < 1s |

**Total: ~5 minutes** vs 3+ hours manual.

---

## Prerequisites

### 1. Node.js ≥ 18
```bash
node --version   # must be v18+
```

### 2. Firebase CLI (authenticated)
```bash
npm install -g firebase-tools
firebase login
firebase projects:list   # verify you can see your projects
```

### 3. Install dependencies
```bash
cd scripts/onboarding
npm install
```

### 4. Set up your Registry Project

You need **one permanent Firebase project** that acts as your master client database.
Create it once in the Firebase console (e.g. `zayka-registry-prod`), then:

1. Go to **Project Settings → Service Accounts → Generate new private key**
2. Save the JSON file somewhere safe (NOT inside this repo)
3. Note the project ID

### 5. Configure environment variables
```bash
cp .env.example .env
# Edit .env with your real values
nano .env
```

Required variables:
```bash
ZAYKA_DEV_ADMIN_UID          # Your platform owner Firebase UID
ZAYKA_REGISTRY_SA_KEY_PATH   # Path to registry service account JSON
ZAYKA_REGISTRY_PROJECT_ID    # Registry project ID (e.g. zayka-registry-prod)
```

Optional:
```bash
ZAYKA_PROVISIONER_NAME       # Your name (written into audit fields)
ZAYKA_CLIENT_SA_KEY_PATH     # Client project SA key (alternative to ADC)
ZAYKA_FIRESTORE_REGION       # me-central1 for Qatar/UAE (default)
```

### 6. Load environment variables
```bash
# Option A — using dotenv (recommended)
node -r dotenv/config provision_client.js --help

# Option B — export manually
export $(cat .env | grep -v '#' | xargs)
node provision_client.js --help
```

> **Tip:** Add `alias zayka-provision='node -r dotenv/config /path/to/provision_client.js'`  
> to your shell profile for a cleaner command.

---

## Usage

### Dry Run First (Always)

Always run with `--dry-run` before the real run. No changes are made.

```bash
node provision_client.js \
  --name "Al Rayyan Restaurant" \
  --project-id zayka-alrayyan-prod \
  --admin-email owner@alrayyan.com \
  --admin-name "Ahmad Al Rayyan" \
  --branch-name "Main Branch - Doha" \
  --branch-city Doha \
  --branch-country QA \
  --tier elite \
  --subscription-days 365 \
  --dry-run
```

### Full Onboarding Run

```bash
node provision_client.js \
  --name "Al Rayyan Restaurant" \
  --project-id zayka-alrayyan-prod \
  --admin-email owner@alrayyan.com \
  --admin-name "Ahmad Al Rayyan" \
  --branch-name "Main Branch - Doha" \
  --branch-phone "+974-5555-1234" \
  --branch-address "Al Sadd Street, Building 10" \
  --branch-city Doha \
  --branch-country QA \
  --tier elite \
  --subscription-days 365
```

### All Flags

| Flag | Required | Default | Description |
|------|----------|---------|-------------|
| `--name` | ✅ | — | Business name |
| `--project-id` | ✅ | — | Firebase project ID (globally unique, 6–30 chars) |
| `--admin-email` | ✅ | — | Owner's email (becomes super-admin login) |
| `--admin-name` | ✅ | — | Owner's full name |
| `--branch-name` | | Main Branch | First branch name |
| `--branch-phone` | | — | Branch contact phone |
| `--branch-address` | | — | Branch street address |
| `--branch-city` | | — | Branch city |
| `--branch-country` | | QA | ISO 2-letter country code |
| `--tier` | | elite | `basic` / `intermediate` / `elite` |
| `--subscription-days` | | 365 | Days until subscription expires |
| `--currency` | | QAR | ISO 3-letter currency code |
| `--admin-phone` | | — | Admin phone (for Auth profile) |
| `--recaptcha-key` | | — | reCAPTCHA v3 site key for Firebase App Check (Web) |
| `--dry-run` | | false | Simulate — no changes made |
| `--verbose` | | false | Extra debug output |
| `--help` | | — | Show help |

---

## Feature Tiers

| Feature | Basic | Intermediate | Elite |
|---------|:-----:|:------------:|:-----:|
| POS Terminal | ✅ | ✅ | ✅ |
| Kitchen Display | ✅ | ✅ | ✅ |
| Delivery Orders | ✅ | ✅ | ✅ |
| Order History | ✅ | ✅ | ✅ |
| Stock Management | ✅ | ✅ | ✅ |
| Expenses | ✅ | ✅ | ✅ |
| Sales Report | ✅ | ✅ | ✅ |
| Staff Directory | ✅ | ✅ | ✅ |
| Sendit Integration | ✅ | ✅ | ✅ |
| QR Ordering | ❌ | ✅ | ✅ |
| Floor Management | ❌ | ❌ | ✅ |
| Table Reservations | ❌ | ✅ | ✅ |
| Waste Tracking | ❌ | ✅ | ✅ |
| Stocktake | ❌ | ✅ | ✅ |
| Central Kitchen | ❌ | ❌ | ✅ |
| Purchase Orders | ❌ | ✅ | ✅ |
| Suppliers | ❌ | ✅ | ✅ |
| Payroll | ❌ | ✅ | ✅ |
| Customer Wallet | ❌ | ✅ | ✅ |
| Promotions & Coupons | ❌ | ✅ | ✅ |
| Finance Reports | ❌ | ✅ | ✅ |
| Operations Reports | ❌ | ❌ | ✅ |
| Attendance & Leave | ❌ | ✅ | ✅ |
| AI Features | ❌ | ❌ | ✅ |

> Tiers can be upgraded at any time in the app by the dev-admin using the Feature Flags screen.

---

## What Gets Seeded

Every new client project receives these Firestore documents:

```
config/
  app_features         ← tier flags + subscription end date
  wallet_settings      ← customer loyalty wallet defaults
  pos_settings         ← receipt footer, tax rate, currency
  notification_settings ← low-stock thresholds, alert preferences
  app_config           ← business name, timezone, branding

Branch/{branchId}      ← first branch (isDefault: true)
staff/{adminEmail}     ← super-admin staff document
orderCounters/{branchId} ← per-branch order number counter (starts at 0)
timingTemplates/{id}   ← default Mon–Sun 08:00–23:00 template
aggregators/{id}       ← placeholder aggregator config doc
menu_categories/{id}   ← "Uncategorised" default category
expense_summaries/...  ← current-month expense summary init
```

---

## Registry Structure

Your registry project (`ZAYKA_REGISTRY_PROJECT_ID`) stores:

```
clients/{clientId}
  ├── clientId, projectId, businessName
  ├── adminEmail, adminName, adminUid
  ├── tier, subscriptionDays, subscriptionExpires
  ├── status: 'active' | 'trial' | 'suspended' | 'cancelled'
  ├── branchId, branchName, branchCity, branchCountry
  ├── onboardedAt, onboardedBy
  └── notes, tags, internalNotes

project_index/{projectId}   ← O(1) lookup by project ID
email_index/{emailHash}     ← O(1) lookup by admin email (SHA-256 hashed)
```

---

## Audit Reports

Every successful run saves a JSON report to `scripts/onboarding/reports/`:

```
reports/
  zayka-alrayyan-prod_1719320000000.json
```

Report contains:
- Client identity and all IDs
- Tier and subscription expiry
- Direct Firebase console URLs
- Seed statistics (documents written, collections seeded)
- Actionable next steps for the ops team

> Reports contain UIDs and emails — they are gitignored by default.  
> Store them in your internal ops drive or document system.

---

## App Check & reCAPTCHA v3 Configuration

Firebase App Check secures the Firestore database from unauthorized clients. To enable App Check for a client web app:
1. Go to [Google reCAPTCHA Admin Console](https://www.google.com/recaptcha/admin).
2. Register a new site:
   - **Type**: reCAPTCHA v3
   - **Domains**: Add the client's Firebase Hosting subdomains (e.g., `client-id.web.app`, `client-id.firebaseapp.com`, and any custom domains).
3. Copy the **Site Key**.
4. Pass the Site Key to the provisioning script via the `--recaptcha-key` flag:
   ```bash
   node provision_client.js --project-id zayka-client-prod ... --recaptcha-key "YOUR_RECAPTCHA_SITE_KEY"
   ```
5. If you do not provide a key, App Check is skipped with a warning, and the app falls back to standard Firestore Security Rules.

---

## Edge Cases Handled

| Scenario | Behaviour |
|----------|-----------|
| Project already exists | Skips creation, continues with deployment |
| Auth user already exists | Skips creation, reuses existing UID |
| Registry duplicate (same project ID) | Hard fail before any work starts |
| Registry duplicate (same email) | Hard fail before any work starts |
| TOCTOU race in registry | Transactional double-check inside Firestore transaction |
| Firestore batch > 490 docs | Auto-commits and starts new batch |
| Index deployment slow | Warns but continues (indexes build in background) |
| Storage rules not enabled | Warns and continues (non-fatal) |
| gcloud not installed | Skips API enable, continues (Firebase auto-enables on first use) |
| Invalid tier in preset | Validates against Dart-mirrored preset schema before write |
| --dry-run | All side effects skipped, full simulation logged |
| Firebase CLI not authenticated | Hard fail with clear login instructions |
| Missing environment variables | Hard fail in validation step before any work starts |
| Invalid project ID format | Hard fail with regex check and guidance |
| subscriptionDays > 3650 | Rejected — max 10 years |

---

## Common Errors & Fixes

### `Project ID already taken globally`
Firebase project IDs are globally unique across all Google accounts.  
Try: `zayka-clientname-prod2` or add a random suffix.

### `Firebase CLI is not authenticated`
```bash
firebase login
firebase projects:list
```

### `ZAYKA_REGISTRY_SA_KEY_PATH does not exist`
Make sure you generated a service account key in the registry project and the path is correct.

### `Indexes deployment failed`
This is non-fatal. Go to Firebase Console → `{project-id}` → Firestore → Indexes  
and check that all indexes are building. They typically complete within 5–10 minutes.

### `Failed to create Firestore database`
The Firestore database may have been auto-created when the project was set up.  
This warning is safe to ignore — the seeder will write to it successfully.

---

## Security Notes

- **Service account keys** are never logged or written to reports
- **Temporary passwords** are shown once in the terminal during provisioning — copy and store them in your password manager immediately
- **Email addresses** in the registry email_index are SHA-256 hashed
- **Reports** are gitignored — store them in your internal ops document system
- **SA keys** should be rotated every 90 days

---

## Verify Preset Integrity

Run this at any time to verify the JS presets exactly match the Dart source:

```bash
npm run test-presets
```

Expected output:
```
basic:        ✓ valid
intermediate: ✓ valid
elite:        ✓ valid
```

If you add a new feature module to the Dart `AppFeatureService.featureModules`, you **must** also add it to `lib/feature_presets.js`.

---

## Directory Structure

```
scripts/onboarding/
├── provision_client.js        ← Main entry point (run this)
├── package.json
├── .env.example               ← Copy to .env and fill in values
├── .gitignore
├── README.md
├── reports/                   ← Auto-created, gitignored
└── lib/
    ├── cli_args.js            ← Argument parser
    ├── validator.js           ← Input + environment validation
    ├── logger.js              ← Structured coloured output
    ├── feature_presets.js     ← Tier presets (mirrors Dart source)
    ├── firebase_cli.js        ← Firebase CLI wrapper
    ├── firestore_seeder.js    ← Core Firestore seed logic
    ├── registry_client.js     ← Master client registry
    └── report.js              ← Audit report builder
```
