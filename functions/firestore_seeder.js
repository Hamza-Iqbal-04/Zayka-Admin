'use strict';

/**
 * Firestore Seeder
 * ================
 * Seeds all required Firestore collections for a new Zayka client.
 * Uses the Firebase Admin SDK with the target project's Application Default
 * Credentials (or an explicit service account key).
 *
 * Collections seeded (in dependency order):
 *   1.  config/app_features       — tier flags + subscription date
 *   2.  config/wallet_settings    — customer wallet defaults
 *   3.  Branch/{branchId}         — first branch document
 *   4.  staff/{adminEmail}        — super-admin staff doc
 *   5.  orderCounters/{branchId}  — per-branch order number counter (seed=0)
 *   6.  aggregators/              — placeholder aggregator config
 *   7.  timingTemplates/          — default opening hours template
 *   8.  config/pos_settings       — POS global defaults
 *   9.  config/notification_settings — notification preferences
 *  10.  config/app_config         — basic app identity doc
 */

const crypto  = require('crypto');
const admin   = require('firebase-admin');
const { getPreset, validatePreset, applyIndustryOverrides } = require('./feature_presets');

// Sentinel for FieldValue.serverTimestamp()
const SERVER_TS = () => admin.firestore.FieldValue.serverTimestamp();
const ARRAY_UNION = (...items) => admin.firestore.FieldValue.arrayUnion(...items);

// ─── Days of week for default timing template ─────────────────────────────────
const DAYS_OF_WEEK = [
  'monday','tuesday','wednesday','thursday','friday','saturday','sunday',
];

class FirestoreSeeder {
  constructor({ log, dryRun = false }) {
    this._log      = log;
    this._dryRun   = dryRun;
    this._db       = null;
    this._auth     = null;
    this._app      = null;
    this._docCount = 0;
    this._colCount = new Set();
  }

  /** Initialise dynamically with pre-configured Firebase Admin app, db and auth instances. */
  initWithDynamicApp({ app, db, auth }) {
    this._app = app;
    this._db = db;
    this._auth = auth;
    this._db.settings({ preferRest: true, ignoreUndefinedProperties: true });
    this._log.success('FirestoreSeeder initialized dynamically');
  }

  /** Initialise Admin SDK targeting the new client's project. */
  async init(projectId) {
    this._log.step(`Initialising Firebase Admin SDK for project: ${projectId}`);

    const saKeyPath = process.env.ZAYKA_CLIENT_SA_KEY_PATH;

    // Unique app name to avoid collision if called multiple times
    const appName = `provision-${projectId}-${Date.now()}`;

    let credential;
    if (saKeyPath && require('fs').existsSync(saKeyPath)) {
      this._log.verbose(`Using service account key: ${saKeyPath}`);
      const serviceAccount = JSON.parse(require('fs').readFileSync(saKeyPath, 'utf8'));
      credential = admin.credential.cert(serviceAccount);
    } else {
      this._log.verbose('Using Application Default Credentials (ADC)');
      credential = admin.credential.applicationDefault();
    }

    try {
      this._app = admin.initializeApp(
        { credential, projectId },
        appName
      );
      this._db   = admin.firestore(this._app);
      this._auth = admin.auth(this._app);

      // Set Firestore settings — prefer REST for provisioning (no Keep-Alive issues)
      this._db.settings({ preferRest: true, ignoreUndefinedProperties: true });

      this._log.success('Firebase Admin SDK initialised');
    } catch (err) {
      throw new Error(
        `Failed to initialise Firebase Admin SDK for "${projectId}":\n${err.message}\n\n` +
        'Make sure:\n' +
        '  • ZAYKA_CLIENT_SA_KEY_PATH points to a valid service account key for this project, OR\n' +
        '  • Application Default Credentials are configured (gcloud auth application-default login)'
      );
    }
  }

  /** Generate a Firestore-style random document ID. */
  generateId() {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    const bytes = crypto.randomBytes(20);
    return Array.from(bytes)
      .map(b => chars[b % chars.length])
      .join('');
  }

  /** Create the Firebase Auth user for the super-admin.
   *
   * Returns { uid, passwordResetLink }.
   *   - uid              — the Firebase Auth UID of the created/existing user
   *   - passwordResetLink — a Firebase-generated one-time password reset link.
   *                         Share this link securely with the client admin.
   *                         It expires after 1 hour by default.
   *                         Never logs or returns the actual password.
   */
  async createAdminUser({ email, displayName, phone, projectId }) {
    this._log.step(`Creating Firebase Auth user: ${email}`);

    if (this._dryRun) {
      this._log.dryRun(`Would create Auth user: ${email} in project ${projectId}`);
      return { uid: 'DRY_RUN_UID_PLACEHOLDER', passwordResetLink: null };
    }

    // Check if user already exists — safe to re-run provisioning
    try {
      const existing = await this._auth.getUserByEmail(email);
      this._log.warn(`Auth user ${email} already exists (uid: ${existing.uid}) — skipping creation, generating new reset link`);
      // Generate a fresh reset link for the existing user
      const resetLink = await this._generateResetLink(email);
      return { uid: existing.uid, passwordResetLink: resetLink };
    } catch (err) {
      if (err.code !== 'auth/user-not-found') {
        throw new Error(`Failed to check for existing Auth user: ${err.message}`);
      }
    }

    // Generate a secure temporary password — used only to satisfy Firebase Auth
    // createUser() requirement. It is never logged or returned.
    const tempPassword = this._generateTempPassword();

    const createPayload = {
      email,
      displayName,
      password: tempPassword,
      emailVerified: false,
    };
    if (phone) {
      // Ensure E.164 format
      const normalised = phone.replace(/[\s\-().]/g, '');
      if (normalised.startsWith('+')) createPayload.phoneNumber = normalised;
    }

    try {
      const user = await this._auth.createUser(createPayload);
      this._log.success(`Auth user created: ${email} (uid: ${user.uid})`);
      // ✅ Password reset link replaces the plaintext password.
      // The password itself is discarded immediately after user creation.
      const resetLink = await this._generateResetLink(email);
      this._log.info('Password reset link generated. Share it securely with the client admin.');
      return { uid: user.uid, passwordResetLink: resetLink };
    } catch (err) {
      throw new Error(
        `Failed to create Firebase Auth user "${email}":\n${err.message}\n\n` +
        'Check that Firebase Authentication is enabled for this project in the Firebase console.'
      );
    }
  }

  /** Generates a Firebase Admin password reset link for the given email. */
  async _generateResetLink(email) {
    try {
      const link = await this._auth.generatePasswordResetLink(email);
      return link;
    } catch (err) {
      // Non-fatal: link generation failure should not block provisioning
      this._log.warn(`Could not generate password reset link for ${email}: ${err.message}`);
      return null;
    }
  }

  /** Seed all Firestore collections. Returns a summary object. */
  async seedAll({
    projectId,
    clientName,
    branchId,
    branchName,
    branchPhone,
    branchAddress,
    branchCity,
    branchCountry,
    currency,
    adminEmail,
    adminName,
    adminUid,
    tier,
    industry = 'food',
    enableRiders = true,
    subscriptionDays,
    devAdminUid,
    // ✅ Platform identity is now passed from onboarding.js (read from Firestore registry_config/platform)
    // No longer hardcoded here — changing the dev admin only requires a Firestore document update.
    devAdminEmail = 'info.ingridtech@gmail.com',  // backward-compat default
    devAdminName  = 'IngridTech Developer',        // backward-compat default
    provisionedBy,
    recaptchaKey = '',        // ✔ Optional: reCAPTCHA v3 site key for Firebase App Check
  }) {
    this._log.info(`Seeding Firestore for: ${clientName} (${projectId})`);

    // Build subscription end date
    const now      = new Date();
    const subEnd   = new Date(now);
    subEnd.setDate(subEnd.getDate() + subscriptionDays);
    const subEndTs = admin.firestore.Timestamp.fromDate(subEnd);

    // Build feature map for this tier
    let featureMap = getPreset(tier);
    featureMap = applyIndustryOverrides(featureMap, tier, industry);
    
    // Apply enableRiders toggle (if explicitly set to false, disable delivery features)
    if (!enableRiders) {
      if (featureMap.delivery) {
        featureMap.delivery.riders = false;
        featureMap.delivery.sendit_integration = false;
      }
      if (featureMap.pos) {
        featureMap.pos.delivery_orders = false;
      }
    }

    const presetErrors = validatePreset(featureMap);
    if (presetErrors.length > 0) {
      throw new Error(`Feature preset validation failed for tier "${tier}":\n${presetErrors.join('\n')}`);
    }

    // ── Batch write wrapper (auto-commits every 490 docs, Firestore limit=500) ──
    let batch = this._db.batch();
    let batchSize = 0;

    const write = async (ref, data, { merge = false } = {}) => {
      if (this._dryRun) {
        this._log.dryRun(`[write] ${ref.path}`);
        this._docCount++;
        this._colCount.add(ref.path.split('/')[0]);
        return;
      }
      this._colCount.add(ref.path.split('/')[0]);
      if (merge) {
        batch.set(ref, data, { merge: true });
      } else {
        batch.set(ref, data);
      }
      batchSize++;
      this._docCount++;

      if (batchSize >= 490) {
        await batch.commit();
        this._log.verbose(`Batch committed (${batchSize} docs)`);
        batch = this._db.batch();
        batchSize = 0;
      }
    };

    const flush = async () => {
      if (!this._dryRun && batchSize > 0) {
        await batch.commit();
        this._log.verbose(`Final batch committed (${batchSize} docs)`);
      }
    };

    // ────────────────────────────────────────────────────────────────────────
    // 1. config/app_features — tier flags + subscription
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: config/app_features');
    await write(
      this._db.collection('config').doc('app_features'),
      {
        // Feature flags (all modules inline)
        ...featureMap,

        // Tier metadata
        activeTier:          tier,
        lastAppliedPreset:   tier,
        customTierBase:      tier,
        customTierName:      '',
        customTierDescription: '',

        // Subscription
        subscriptionEndDate: subEndTs,

        // Revision tracking
        revision:              1,
        tierTemplateRevision:  0,
        schemaVersion:         1,

        // Audit
        updatedAt:    SERVER_TS(),
        updatedBy:    provisionedBy,
        updatedByUid: devAdminUid || 'provisioning-script',
        createdAt:    SERVER_TS(),
        createdBy:    provisionedBy,
        provisionedBy,
        provisionedAt: SERVER_TS(),
        clientName,
      }
    );
    this._log.success('config/app_features seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 2. config/wallet_settings
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: config/wallet_settings');
    await write(
      this._db.collection('config').doc('wallet_settings'),
      {
        enabled:                 featureMap.finance?.wallet === true,
        currency,
        pointValueMinor:         100,
        currentRateVersion:      1,
        minRedeemPoints:         1,
        maxRedeemPercent:        50,
        maxDailyRedeemPoints:    0,
        maxRedeemPointsPerOrder: 0,
        holdTtlMinutes:          10,
        expiryEnabled:           false,
        expiryDays:              365,
        apps: {
          admin:    true,
          pos:      true,
          user_app: true,
          qr:       false,
        },
        createdAt:               SERVER_TS(),
        updatedAt:               SERVER_TS(),
        updatedBy:               provisionedBy,
      }
    );
    this._log.success('config/wallet_settings seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 3. config/pos_settings — POS global defaults
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: config/pos_settings');
    await write(
      this._db.collection('config').doc('pos_settings'),
      {
        receiptFooter:         `Thank you for dining at ${clientName}!`,
        receiptHeaderText:     clientName,
        defaultTaxRate:        0,           // VAT percentage (0 = no tax by default)
        taxLabel:              'VAT',
        currency,
        currencySymbol:        this._currencySymbol(currency),
        enableServiceCharge:   false,
        serviceChargePercent:  0,
        requireCashierPin:     false,
        autoPrintReceipt:      false,
        defaultOrderType:      'dine_in',
        forceClearPinEnabled:  false,
        createdAt:             SERVER_TS(),
        updatedAt:             SERVER_TS(),
        updatedBy:             provisionedBy,
      }
    );
    this._log.success('config/pos_settings seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 4. config/notification_settings
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: config/notification_settings');
    await write(
      this._db.collection('config').doc('notification_settings'),
      {
        newOrderSound:          true,
        orderReadySound:        true,
        lowStockAlerts:         true,
        lowStockThreshold:      10,
        expiryAlertDays:        7,
        emailOnNewOrder:        false,
        emailOnLowStock:        false,
        emailOnExpiringStock:   false,
        notificationEmail:      adminEmail,
        createdAt:              SERVER_TS(),
        updatedAt:              SERVER_TS(),
        updatedBy:              provisionedBy,
      }
    );

    // ────────────────────────────────────────────────────────────────────────
    // 5. config/app_config — basic app identity
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: config/app_config');
    await write(
      this._db.collection('config').doc('app_config'),
      {
        businessName:    clientName,
        currency,
        currencySymbol:  this._currencySymbol(currency),
        country:         branchCountry,
        timezone:        this._timezoneForCountry(branchCountry),
        primaryColor:    '#E85D1B',  // Zayka default brand orange
        logoUrl:         '',
        faviconUrl:      '',
        supportEmail:    adminEmail,
        supportPhone:    branchPhone || '',
        onboardedAt:     SERVER_TS(),
        onboardedBy:     provisionedBy,
        tier,
        industry,
        kdsLabel:        industry === 'grocery' ? 'Order Dispatch Board' :
                         (industry === 'electronics' || industry === 'toy_shop' ? 'Order Pickup Display' :
                         (industry === 'retail' ? 'Order Processing Station' : 'KDS')),
        menuLabel:       industry !== 'food' ? 'Product Catalog' : 'Menu Management',
        schemaVersion:   1,
        // ✔ reCAPTCHA v3 site key for Firebase App Check (empty = App Check disabled)
        // Set via --recaptcha-key flag during onboarding, or update manually later.
        recaptchaKey:    recaptchaKey || '',
        createdAt:       SERVER_TS(),
        updatedAt:       SERVER_TS(),
      }
    );

    // ── Seed the initial force_update document ────────────────────────────
    // Seeds buildVersion=0 so AppUpdateService.startListening() has a clean
    // baseline on first install. Without this, a fresh client would see no
    // document and might spuriously reload on the first legitimate deploy.
    this._log.step('Seeding: config/app_config/force_update (initial baseline)');
    await write(
      this._db.collection('app_config').doc('force_update'),
      {
        buildVersion:         0,
        buildId:              '0',
        triggeredBy:          provisionedBy,
        triggeredAt:          SERVER_TS(),
        publishedAt:          SERVER_TS(),
        reason:               'Initial seed — provisioned by ' + provisionedBy,
        message:              'Initial seed',
        action:               'noop',
        clearCache:           false,
        reloadActiveClients:  false,
        updateMode:           'defer_until_safe_checkpoint',
        graceSeconds:         0,
        schemaVersion:        2,
      }
    );
    this._log.success('config/* seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 6. Branch/{branchId} — first branch
    // ────────────────────────────────────────────────────────────────────────
    this._log.step(`Seeding: Branch/${branchId}`);
    const branchDoc = {
      id:              branchId,
      branchId,
      name:            branchName,
      displayName:     branchName,
      address:         branchAddress || '',
      city:            branchCity    || '',
      country:         branchCountry,
      phone:           branchPhone   || '',
      email:           adminEmail,
      currency,
      currencySymbol:  this._currencySymbol(currency),

      // Operational state
      isOpen:          false,   // Admin sets opening hours then manually opens
      isActive:        true,
      acceptingOrders: false,

      // Delivery defaults
      deliveryEnabled:      featureMap.delivery?.enabled === true,
      deliveryRadius:       5,      // km
      deliveryFee:          0,
      minOrderAmount:       0,
      estimatedDeliveryMin: 30,
      estimatedDeliveryMax: 60,

      // POS
      posEnabled:      featureMap.pos?.enabled === true,
      kdsEnabled:      featureMap.pos?.kitchen_display === true,
      qrOrderingEnabled: featureMap.pos?.qr_ordering === true,
      floorManagementEnabled: featureMap.pos?.floor_management === true,

      // Aggregators — empty by default, configured per-client
      aggregators:     [],

      // Location (empty — admin fills in Firebase console or app)
      location:        null,
      latitude:        null,
      longitude:       null,

      // Timing — set via timing management screen
      timings:         this._defaultTimings(),
      useTimingTemplate: false,
      timingTemplateId: null,

      // Seeding metadata
      createdAt:       SERVER_TS(),
      updatedAt:       SERVER_TS(),
      createdBy:       provisionedBy,
      isDefault:       true,   // First branch is always the default
      branchIndex:     0,
    };
    await write(this._db.collection('Branch').doc(branchId), branchDoc);
    this._log.success(`Branch/${branchId} seeded`);

    // ────────────────────────────────────────────────────────────────────────
    // 7. staff/{adminEmail} — super-admin staff document
    // ────────────────────────────────────────────────────────────────────────
    this._log.step(`Seeding: staff/${adminEmail}`);
    const staffDoc = {
      // Identity
      name:              adminName,
      email:             adminEmail,
      emailLowercase:    adminEmail.toLowerCase(),
      phone:             branchPhone || '',
      uid:               adminUid,
      authUid:           adminUid,
      userId:            adminUid,

      // Role & permissions
      role:              'super_admin',
      staffType:         'admin',
      permissions:       { all: true },

      // Branch access — super_admin gets all branches
      branchIds:         [branchId],
      primaryBranchId:   branchId,

      // Status
      isActive:          true,
      isAvailable:       true,
      status:            'active',

      // Profile
      profileImageUrl:   '',
      profileImageMeta:  null,

      // HR (defaults)
      salary:            0,
      salaryType:        'monthly',
      joiningDate:       SERVER_TS(),
      employmentType:    'full_time',

      // Seeding metadata
      createdAt:         SERVER_TS(),
      updatedAt:         SERVER_TS(),
      createdBy:         provisionedBy,
      onboardedBy:       provisionedBy,
    };
    await write(this._db.collection('staff').doc(adminEmail), staffDoc);
    this._log.success(`staff/${adminEmail} seeded`);

    // ── Seed developer admin user (identity from caller, not hardcoded) ─────────────────────────────────────────
    // devAdminEmail / devAdminName / devAdminUid come from registry_config/platform in mddprod.
    // To rotate the dev admin: update that Firestore doc — no code change needed.
    this._log.step(`Seeding developer admin staff doc: staff/${devAdminEmail}`);
    const devStaffDoc = {
      name:              devAdminName,
      email:             devAdminEmail,
      emailLowercase:    devAdminEmail.toLowerCase(),
      uid:               devAdminUid,
      authUid:           devAdminUid,
      userId:            devAdminUid,
      phone:             '',
      role:              'dev_admin',
      staffType:         'admin',
      status:            'active',
      branchIds:         [branchId],
      primaryBranchId:   branchId,
      isGlobal:          true,
      salary:            0,
      salaryType:        'monthly',
      joiningDate:       SERVER_TS(),
      employmentType:    'full_time',
      createdAt:         SERVER_TS(),
      updatedAt:         SERVER_TS(),
      createdBy:         provisionedBy,
      onboardedBy:       provisionedBy,
    };
    await write(this._db.collection('staff').doc(devAdminEmail), devStaffDoc);
    this._log.success(`staff/${devAdminEmail} seeded`);

    // ────────────────────────────────────────────────────────────────────────
    // 8. orderCounters/{branchId} — per-branch order number counter
    // ────────────────────────────────────────────────────────────────────────
    this._log.step(`Seeding: orderCounters/${branchId}`);
    await write(
      this._db.collection('orderCounters').doc(branchId),
      {
        branchId,
        counter:        0,
        dailyCounter:   0,
        lastResetDate:  null,
        createdAt:      SERVER_TS(),
        updatedAt:      SERVER_TS(),
      }
    );
    this._log.success('orderCounters seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 9. timingTemplates — default open-all-day template
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: timingTemplates');
    const timingTemplateId = this.generateId();
    await write(
      this._db.collection('timingTemplates').doc(timingTemplateId),
      {
        id:          timingTemplateId,
        name:        'Default Hours',
        description: 'Standard operating hours — customise in Settings > Timing Management',
        isDefault:   true,
        branchIds:   [branchId],
        timings:     this._defaultTimings(),
        createdAt:   SERVER_TS(),
        updatedAt:   SERVER_TS(),
        createdBy:   provisionedBy,
      }
    );
    this._log.success('timingTemplates seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 10. aggregators — placeholder (one doc per common aggregator)
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: aggregators');
    const aggregatorId = this.generateId();
    await write(
      this._db.collection('aggregators').doc(aggregatorId),
      {
        id:              aggregatorId,
        name:            'placeholder',
        provider:        'placeholder',
        isActive:        false,
        branchIds:       [branchId],
        commissionRate:  0,
        apiKey:          '',
        secretKey:       '',
        webhookUrl:      '',
        notes:           'Configure aggregator credentials in Settings > Aggregator Settings',
        createdAt:       SERVER_TS(),
        updatedAt:       SERVER_TS(),
        createdBy:       provisionedBy,
      }
    );
    this._log.success('aggregators seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 11. menu_categories — one default category to get them started
    // ────────────────────────────────────────────────────────────────────────
    this._log.step('Seeding: menu_categories');
    const catId = this.generateId();
    await write(
      this._db.collection('menu_categories').doc(catId),
      {
        id:          catId,
        name:        'Uncategorised',
        nameAr:      'غير مصنف',
        description: 'Default category — rename or delete this and add your own categories',
        isActive:    true,
        sortOrder:   0,
        imageUrl:    '',
        branchIds:   [branchId],
        createdAt:   SERVER_TS(),
        updatedAt:   SERVER_TS(),
        createdBy:   provisionedBy,
      }
    );
    this._log.success('menu_categories seeded');

    // ────────────────────────────────────────────────────────────────────────
    // 12. expense_summaries — initialise monthly summary doc for current month
    // ────────────────────────────────────────────────────────────────────────
    const monthKey = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
    await write(
      this._db.collection('expense_summaries').doc(`${branchId}_${monthKey}`),
      {
        branchId,
        monthKey,
        year:          now.getFullYear(),
        month:         now.getMonth() + 1,
        totalExpenses: 0,
        categoryTotals:{},
        expenseCount:  0,
        currency,
        createdAt:     SERVER_TS(),
        updatedAt:     SERVER_TS(),
      }
    );

    // ────────────────────────────────────────────────────────────────────────
    // Flush final batch
    // ────────────────────────────────────────────────────────────────────────
    await flush();

    this._log.success(
      `Seeding complete — ${this._docCount} documents across ` +
      `${this._colCount.size} collections`
    );

    return {
      documentsWritten:    this._docCount,
      collectionsSeeded:   this._colCount.size,
      branchId,
      timingTemplateId,
      defaultCategoryId:   catId,
      subscriptionEndDate: subEnd.toISOString().split('T')[0],
    };
  }

  // ─── Private helpers ──────────────────────────────────────────────────────

  _generateTempPassword() {
    // 16 chars: letters + digits + safe symbols, guaranteed to meet most password policies
    const upper   = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
    const lower   = 'abcdefghijkmnpqrstuvwxyz';
    const digits  = '23456789';
    const symbols = '!@#$&';
    const all     = upper + lower + digits + symbols;
    const bytes   = crypto.randomBytes(16);
    const chars   = Array.from(bytes).map(b => all[b % all.length]);
    // Ensure at least one of each required type
    chars[0] = upper[bytes[0] % upper.length];
    chars[1] = lower[bytes[1] % lower.length];
    chars[2] = digits[bytes[2] % digits.length];
    chars[3] = symbols[bytes[3] % symbols.length];
    // Shuffle
    for (let i = chars.length - 1; i > 0; i--) {
      const j = bytes[i] % (i + 1);
      [chars[i], chars[j]] = [chars[j], chars[i]];
    }
    return chars.join('');
  }

  _defaultTimings() {
    // Default: open Mon–Sun 08:00–23:00
    const timings = {};
    for (const day of DAYS_OF_WEEK) {
      timings[day] = {
        isOpen:    true,
        openTime:  '08:00',
        closeTime: '23:00',
        // Support for split timings (lunch + dinner)
        sessions: [
          { open: '08:00', close: '23:00' },
        ],
      };
    }
    return timings;
  }

  _currencySymbol(currency) {
    const symbols = {
      QAR: 'QAR ', AED: 'AED ', SAR: 'SAR ', KWD: 'KWD ', BHD: 'BHD ',
      OMR: 'OMR ', USD: '$', EUR: '€', GBP: '£', INR: '₹', EGP: 'EGP ',
    };
    return symbols[currency] || `${currency} `;
  }

  _timezoneForCountry(countryCode) {
    const tz = {
      QA: 'Asia/Qatar',      AE: 'Asia/Dubai',    SA: 'Asia/Riyadh',
      KW: 'Asia/Kuwait',     BH: 'Asia/Bahrain',  OM: 'Asia/Muscat',
      EG: 'Africa/Cairo',    IN: 'Asia/Kolkata',  US: 'America/New_York',
      GB: 'Europe/London',   FR: 'Europe/Paris',
    };
    return tz[countryCode] || 'Asia/Qatar';
  }

  /** Clean up the Admin SDK app instance. */
  async destroy() {
    if (this._app) {
      try { await this._app.delete(); } catch (_) {}
      this._app = null;
    }
  }
}

module.exports = { FirestoreSeeder };
