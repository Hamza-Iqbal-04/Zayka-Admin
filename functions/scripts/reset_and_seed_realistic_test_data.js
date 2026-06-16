#!/usr/bin/env node
"use strict";

const fs = require("fs");
const path = require("path");
const admin = require("firebase-admin");
const { DateTime } = require("luxon");

const ROOT_DIR = path.resolve(__dirname, "../..");
const DEFAULT_PASSWORD = "John@Test123";
const QATAR_ZONE = "Asia/Qatar";
const RAFEEQ_SEED_ENVIRONMENT = "qa";
const RAFEEQ_SEED_BASE_URL = "https://qa-api-pickanddrop.rafeeq.xyz";
const RAFEEQ_SEED_LOCATION_ID = "24086";

const Timestamp = admin.firestore.Timestamp;
const GeoPoint = admin.firestore.GeoPoint;

const COLLECTIONS_TO_RESET = [
  "Branch",
  "staff",
  "Staff",
  "shifts",
  "attendance",
  "attendance_config",
  "staff_compensation_history",
  "payroll_config",
  "payroll_config_history",
  "payroll_runs",
  "leave_requests",
  "Orders",
  "orders",
  "orderCounters",
  "daily_order_counters",
  "Counters",
  "rider_assignments",
  "pos_registers",
  "menu_categories",
  "menu_items",
  "menuItems",
  "recipes",
  "ingredients",
  "suppliers",
  "purchase_orders",
  "stock_movements",
  "ingredient_usage_history",
  "inventoryOperations",
  "stocktakes",
  "waste_entries",
  "stock_transfers",
  "branch_orders",
  "production_batches",
  "ck_alerts",
  "expenses",
  "expense_summaries",
  "settings",
  "app_config",
  "audit_trail",
  "bug_reports",
  "coupons",
  "promoSales",
  "combos",
  "marketing_campaigns",
  "app_notifications",
  "aggregators",
  "qr_sessions",
  "qr_tokens",
  "qr_service_requests",
  "Users",
  "Riders",
  "Drivers",
  "offline_attendance_operations",
  "offline_inventory_operations",
  "items",
  "tmp",
  "timingTemplates",
];

function parseArgs(argv) {
  const args = {};
  for (const arg of argv) {
    if (!arg.startsWith("--")) continue;
    const [key, ...rest] = arg.slice(2).split("=");
    args[key] = rest.length ? rest.join("=") : true;
  }
  return args;
}

function readDefaultProject() {
  try {
    const rc = JSON.parse(fs.readFileSync(path.join(ROOT_DIR, ".firebaserc"), "utf8"));
    return rc.projects && rc.projects.default ? rc.projects.default : "";
  } catch (_) {
    return "";
  }
}

function resolveFirebaseCredential(args) {
  const credentialPath = String(
    args["service-account"] ||
      args.credentials ||
      process.env.GOOGLE_APPLICATION_CREDENTIALS ||
      ""
  ).trim();
  const credentialJson = String(process.env.FIREBASE_SERVICE_ACCOUNT_JSON || "").trim();

  if (credentialPath) {
    const absolutePath = path.resolve(credentialPath);
    const serviceAccount = JSON.parse(fs.readFileSync(absolutePath, "utf8"));
    return {
      credential: admin.credential.cert(serviceAccount),
      projectId: serviceAccount.project_id || "",
      source: absolutePath,
    };
  }

  if (credentialJson) {
    const serviceAccount = JSON.parse(credentialJson);
    return {
      credential: admin.credential.cert(serviceAccount),
      projectId: serviceAccount.project_id || "",
      source: "FIREBASE_SERVICE_ACCOUNT_JSON",
    };
  }

  return { credential: null, projectId: "", source: "Application Default Credentials" };
}

function isCredentialError(error) {
  const message = `${error && error.message ? error.message : error}`;
  const stack = `${error && error.stack ? error.stack : ""}`;
  return /default credentials|application default|Could not load the default credentials|invalid_grant|permission denied|PERMISSION_DENIED/i.test(
    `${message}\n${stack}`
  );
}

function printCredentialHelp(projectId) {
  const project = projectId || "<project-id>";
  console.error("\nFirebase admin credentials are missing or not authorized.");
  console.error("No Firestore data was written. The script stopped before it could reset the first collection.");
  console.error("\nUse one of these authentication methods:");
  console.error("\n1. Service account JSON, no gcloud needed:");
  console.error("   Firebase Console -> Project settings -> Service accounts -> Generate new private key");
  console.error("   Then run:");
  console.error(
    `   node functions/scripts/reset_and_seed_realistic_test_data.js --project=${project} --service-account=/absolute/path/service-account.json --confirm-delete=WIPE_AND_SEED_${project}`
  );
  console.error("\n2. If Google Cloud SDK is installed:");
  console.error("   gcloud auth application-default login");
  console.error(`   gcloud config set project ${project}`);
  console.error("\nNote: `firebase login` alone is not enough for this Admin SDK seed script.");
}

function money(value) {
  return Math.round((Number(value) || 0) * 100) / 100;
}

function assertRafeeqSeedIsQaOnly(config) {
  const integration = config && config.apiIntegration ? config.apiIntegration : {};
  if (integration.environment !== RAFEEQ_SEED_ENVIRONMENT) {
    throw new Error("Seed Rafeeq integration must remain QA-only.");
  }
  if (integration.baseUrl !== RAFEEQ_SEED_BASE_URL) {
    throw new Error("Seed Rafeeq integration must use only the Rafeeq QA base URL.");
  }
  if (integration.defaultLocationId !== RAFEEQ_SEED_LOCATION_ID) {
    throw new Error("Seed Rafeeq integration must use the approved QA Location ID.");
  }
}

function ts(dateTime) {
  const dt = DateTime.isDateTime(dateTime) ? dateTime : DateTime.fromJSDate(dateTime);
  return Timestamp.fromDate(dt.toJSDate());
}

function qatarNow() {
  return DateTime.now().setZone(QATAR_ZONE);
}

function dateAt(daysAgo, time = "12:00") {
  const [hour, minute] = time.split(":").map((v) => parseInt(v, 10));
  return qatarNow()
    .minus({ days: daysAgo })
    .set({ hour, minute, second: 0, millisecond: 0 });
}

function dateString(dt) {
  return dt.setZone(QATAR_ZONE).toFormat("yyyy-LL-dd");
}

function docPath(collection, id) {
  return `${collection}/${id}`;
}

function safeDocId(value) {
  return String(value)
    .trim()
    .replace(/[^A-Za-z0-9@._-]+/g, "_")
    .replace(/_+/g, "_")
    .replace(/^_|_$/g, "");
}

function buildPreparationSteps(instructions) {
  return instructions.map((instruction, index) => ({
    stepNumber: index + 1,
    title: `Step ${index + 1}`,
    instruction,
    description: instruction,
    durationMinutes: index === 0 ? 5 : 8,
    isCritical: index === instructions.length - 1,
  }));
}

function averageBranchValue(values) {
  const nums = Object.values(values || {}).map((value) => Number(value) || 0);
  if (!nums.length) return 0;
  return money(nums.reduce((sum, value) => sum + value, 0) / nums.length);
}

function buildTables(prefix, count, seats) {
  const tables = {};
  for (let i = 1; i <= count; i += 1) {
    const id = `${prefix}${String(i).padStart(2, "0")}`;
    tables[id] = {
      id,
      tableId: id,
      name: `${prefix}-${i}`,
      tableName: `${prefix}-${i}`,
      capacity: seats[i % seats.length],
      status: "available",
      currentOrderId: "",
      currentBillAmount: 0,
      isOccupied: false,
      isMerged: false,
      mergedTableIds: [],
      qrToken: "",
      waiterId: "",
      reservationId: "",
      reservationCustomer: "",
      reservationCustomerPhone: "",
      reservationTime: null,
      section: i <= Math.ceil(count / 2) ? "Main Dining" : "Family Area",
      x: 80 + ((i - 1) % 4) * 120,
      y: 80 + Math.floor((i - 1) / 4) * 110,
      lastUpdated: ts(dateAt(0, "08:00")),
    };
  }
  return tables;
}

function makeIngredient(id, name, category, unit, costPerUnit, stocks, thresholds, options = {}) {
  const branchIds = Object.keys(stocks);
  const expiryBatches = {};
  if (options.isPerishable) {
    for (const branchId of branchIds) {
      const qty = stocks[branchId];
      expiryBatches[branchId] = [
        {
          quantity: money(qty * 0.55),
          expiryDate: ts(dateAt(-5).plus({ days: options.shelfLifeDays || 7 })),
          poId: "po_fresh_001",
        },
        {
          quantity: money(qty * 0.45),
          expiryDate: ts(dateAt(-2).plus({ days: options.shelfLifeDays || 7 })),
          poId: "po_fresh_002",
        },
      ];
    }
  }
  return {
    id,
    data: {
      id,
      ingredientId: id,
      itemId: id,
      branchIds,
      name,
      itemName: name,
      category,
      unit,
      costPerUnit,
      pricePerUnit: costPerUnit,
      averageCost: costPerUnit,
      currentStock: averageBranchValue(stocks),
      stock: averageBranchValue(stocks),
      minThreshold: averageBranchValue(thresholds),
      reorderLevel: averageBranchValue(thresholds),
      branchStocks: stocks,
      branchMinThresholds: thresholds,
      branchReservedStocks: Object.fromEntries(branchIds.map((branchId) => [branchId, 0])),
      branchInTransitStocks: Object.fromEntries(branchIds.map((branchId) => [branchId, 0])),
      branchParLevels: Object.fromEntries(
        branchIds.map((branchId) => [branchId, money((thresholds[branchId] || 0) * 2.5)])
      ),
      branchExpiryBatches: expiryBatches,
      supplierIds: options.supplierIds || [],
      supplierId: (options.supplierIds || [])[0] || "",
      supplierName: options.supplierName || "",
      allergenTags: options.allergenTags || [],
      isPerishable: Boolean(options.isPerishable),
      shelfLifeDays: options.shelfLifeDays || null,
      expiryDate: options.isPerishable ? ts(dateAt(-1).plus({ days: options.shelfLifeDays || 7 })) : null,
      imageUrl: "",
      barcode: options.barcode || "",
      sku: id.toUpperCase(),
      isActive: true,
      active: true,
      isGlobal: true,
      createdAt: ts(dateAt(21, "09:00")),
      updatedAt: ts(dateAt(0, "09:00")),
      lastUpdated: ts(dateAt(0, "09:00")),
      createdBy: "seed-script",
      testData: true,
    },
  };
}

function buildSeedData(password) {
  const now = qatarNow();
  const docs = [];
  const add = (collection, id, data) => docs.push({ path: docPath(collection, id), collection, id, data });
  const addPath = (pathValue, data) => {
    const segments = pathValue.split("/");
    docs.push({ path: pathValue, collection: segments[segments.length - 2] || segments[0], data });
  };

  const branchIds = ["old_airport", "mansoura"];
  const branches = [
    {
      id: "old_airport",
      name: "Zayka Old Airport",
      email: "oldairport@zayka.qa",
      phone: "+97444112233",
      city: "Doha",
      street: "Old Airport Road, near Lulu Hypermarket",
      lat: 25.2613,
      lng: 51.5588,
      estimatedTime: 24,
      deliveryFee: 8,
      isCentralKitchen: true,
      tables: buildTables("OA", 8, [2, 4, 4, 6]),
    },
    {
      id: "mansoura",
      name: "Zayka Mansoura",
      email: "mansoura@zayka.qa",
      phone: "+97444556677",
      city: "Doha",
      street: "Al Mansoura Street",
      lat: 25.2708,
      lng: 51.5351,
      estimatedTime: 28,
      deliveryFee: 7,
      isCentralKitchen: false,
      centralKitchenId: "old_airport",
      tables: buildTables("MN", 10, [2, 4, 4, 6, 8]),
    },
  ];

  branches[0].tables.OA04 = {
    ...branches[0].tables.OA04,
    status: "reserved",
    reservationId: "res_oa_tonight_family",
    reservationCustomer: "Fatima Al Mansoori",
    reservationCustomerPhone: "+97466007771",
    reservationTime: ts(dateAt(0, "20:00")),
  };
  branches[1].tables.MN03 = {
    ...branches[1].tables.MN03,
    status: "reserved",
    reservationId: "res_mn_tomorrow_birthday",
    reservationCustomer: "Rohan Dsouza",
    reservationCustomerPhone: "+97466007772",
    reservationTime: ts(dateAt(-1, "19:30")),
  };

  for (const branch of branches) {
    add("Branch", branch.id, {
      id: branch.id,
      branchIds: [branch.id],
      name: branch.name,
      branchName: branch.name,
      name_ar: "",
      email: branch.email,
      phone: branch.phone,
      estimatedTime: branch.estimatedTime,
      logoUrl: "",
      logoURL: "",
      logo: "",
      deliveryFee: branch.deliveryFee,
      freeDeliveryRange: 0,
      noDeliveryRange: 18,
      brand: "Zayka",
      isOpen: true,
      isActive: true,
      active: true,
      isCentralKitchen: branch.isCentralKitchen,
      centralKitchenEnabled: branch.isCentralKitchen,
      isDefaultCentralKitchen: branch.isCentralKitchen,
      centralKitchenId: branch.centralKitchenId || null,
      centralKitchenBranchId: branch.centralKitchenId || null,
      timezone: QATAR_ZONE,
      currency: "QAR",
      country: "Qatar",
      city: branch.city,
      street: branch.street,
      latitude: branch.lat,
      longitude: branch.lng,
      location: new GeoPoint(branch.lat, branch.lng),
      addressText: `${branch.street}, ${branch.city}, Qatar`,
      addressLine: `${branch.street}, ${branch.city}, Qatar`,
      address: {
        city: branch.city,
        street: branch.street,
        city_ar: "",
        street_ar: "",
        geolocation: new GeoPoint(branch.lat, branch.lng),
        latitude: branch.lat,
        longitude: branch.lng,
        formatted: `${branch.street}, ${branch.city}, Qatar`,
      },
      offer_carousel: [],
      bulkIngredientReservations: {},
      operatingHoursTemplateId: "default_restaurant_hours",
      Tables: branch.tables,
      createdAt: ts(dateAt(60, "08:00")),
      createdBy: "seed-script",
      updatedAt: ts(dateAt(0, "08:00")),
      lastUpdated: ts(dateAt(0, "08:00")),
      testData: true,
    });
    add("orderCounters", branch.id, { counter: 1200, updatedAt: ts(now), testData: true });
  }

  add("timingTemplates", "default_restaurant_hours", {
    name: "Default Qatar Restaurant Hours",
    timezone: QATAR_ZONE,
    weeklySchedule: {
      monday: { isOpen: true, open: "10:00", close: "23:30" },
      tuesday: { isOpen: true, open: "10:00", close: "23:30" },
      wednesday: { isOpen: true, open: "10:00", close: "23:30" },
      thursday: { isOpen: true, open: "10:00", close: "00:30" },
      friday: { isOpen: true, open: "12:30", close: "00:30" },
      saturday: { isOpen: true, open: "10:00", close: "23:30" },
      sunday: { isOpen: true, open: "10:00", close: "23:30" },
    },
    branchIds,
    updatedAt: ts(now),
    testData: true,
  });

  const allPermissions = {
    dashboard: true,
    pos: true,
    orders: true,
    kds: true,
    inventory: true,
    purchases: true,
    purchase_orders: true,
    purchase_requests: true,
    procurement: true,
    suppliers: true,
    expenses: true,
    analytics: true,
    export_reports: true,
    attendance: true,
    payroll: true,
    staff: true,
    settings: true,
    promotions: true,
    customer_outreach: true,
    central_kitchen: true,
    canManagePurchases: true,
    canMakePurchaseOrder: true,
    canApprovePurchaseRequests: true,
  };

  const staff = [
    {
      email: "john@email.com",
      name: "John Mathew",
      phone: "+97455001001",
      role: "super_admin",
      salary: 12000,
      branchIds,
      permissions: allPermissions,
      shiftStart: "09:00",
      shiftEnd: "18:00",
    },
    {
      email: "aisha.manager@zayka.qa",
      name: "Aisha Khan",
      phone: "+97455001002",
      role: "branch_admin",
      salary: 6500,
      branchIds: ["old_airport"],
      permissions: { ...allPermissions, settings: false },
      shiftStart: "10:00",
      shiftEnd: "19:00",
    },
    {
      email: "mohammed.manager@zayka.qa",
      name: "Mohammed Ali",
      phone: "+97455001003",
      role: "manager",
      salary: 6200,
      branchIds: ["mansoura"],
      permissions: { pos: true, orders: true, kds: true, inventory: true, analytics: true, attendance: true },
      shiftStart: "11:00",
      shiftEnd: "20:00",
    },
    {
      email: "chef.rahul@zayka.qa",
      name: "Rahul Sharma",
      phone: "+97455001004",
      role: "chef",
      salary: 4300,
      branchIds: branchIds,
      permissions: { kds: true, inventory: true },
      shiftStart: "10:00",
      shiftEnd: "20:00",
    },
    {
      email: "cashier.maryam@zayka.qa",
      name: "Maryam Hassan",
      phone: "+97455001005",
      role: "cashier",
      salary: 3200,
      branchIds: ["old_airport"],
      permissions: { pos: true, orders: true },
      shiftStart: "09:30",
      shiftEnd: "18:30",
    },
    {
      email: "cashier.karim@zayka.qa",
      name: "Karim Nasser",
      phone: "+97455001006",
      role: "cashier",
      salary: 3100,
      branchIds: ["mansoura"],
      permissions: { pos: true, orders: true },
      shiftStart: "12:00",
      shiftEnd: "21:00",
    },
    {
      email: "rider.samir@zayka.qa",
      name: "Samir Rahman",
      phone: "+97455001007",
      role: "driver",
      salary: 3000,
      branchIds: ["old_airport"],
      permissions: { rider: true, orders: true },
      shiftStart: "11:00",
      shiftEnd: "22:00",
      vehicle: { type: "motorbike", number: "QA-48217" },
    },
    {
      email: "rider.nabeel@zayka.qa",
      name: "Nabeel Yusuf",
      phone: "+97455001008",
      role: "driver",
      salary: 3000,
      branchIds: ["mansoura"],
      permissions: { rider: true, orders: true },
      shiftStart: "11:00",
      shiftEnd: "22:00",
      vehicle: { type: "motorbike", number: "QA-73920" },
    },
  ];

  for (const person of staff) {
    const isDriver = person.role === "driver";
    const canMakePurchaseOrder =
      person.role === "super_admin" || person.role === "branch_admin" || person.role === "manager";
    const permissions = {
      canManagePurchases: Boolean(person.permissions.purchases || person.permissions.procurement || canMakePurchaseOrder),
      canMakePurchaseOrder,
      canApprovePurchaseRequests: canMakePurchaseOrder,
      ...person.permissions,
      purchases: Boolean(person.permissions.purchases || person.permissions.procurement || canMakePurchaseOrder),
      procurement: Boolean(person.permissions.procurement || person.permissions.purchases || canMakePurchaseOrder),
      purchase_orders: canMakePurchaseOrder,
      purchase_requests: true,
    };
    add("staff", person.email, {
      id: person.email,
      uid: person.email,
      name: person.name,
      displayName: person.name,
      email: person.email,
      phone: person.phone,
      role: person.role,
      roleNormalized: String(person.role).toLowerCase(),
      qid: `29${Math.floor(100000000 + Math.random() * 899999999)}`,
      passportNumber: "",
      salary: person.salary,
      baseSalary: person.salary,
      monthlySalary: person.salary,
      allowances: {
        housing: person.role === "manager" ? 600 : 650,
        transport: 350,
      },
      deductions: {},
      roleFields: isDriver
        ? {
            licenseNumber: `DL-${safeDocId(person.name).toUpperCase()}`,
            vehicleType: person.vehicle.type,
            vehiclePlateNumber: person.vehicle.number,
          }
        : {},
      isActive: true,
      status: isDriver ? "online" : "active",
      branchIds: person.branchIds,
      permissions,
      employmentType: "full_time",
      joiningDate: ts(dateAt(45, "09:00")),
      workingDays: [1, 2, 3, 4, 6, 7],
      shiftStart: person.shiftStart,
      shiftEnd: person.shiftEnd,
      createdAt: ts(dateAt(45, "09:00")),
      created_at: ts(dateAt(45, "09:00")),
      createdBy: "seed-script",
      updatedAt: ts(now),
      lastUpdated: ts(now),
      staffType: isDriver ? "driver" : "staff",
      testData: true,
      ...(isDriver
        ? {
            assignedOrderId: "",
            currentLocation: new GeoPoint(person.branchIds[0] === "old_airport" ? 25.2613 : 25.2708, person.branchIds[0] === "old_airport" ? 51.5588 : 51.5351),
            fcmToken: "",
            isAvailable: true,
            profileImageUrl: "",
            rating: 4.7,
            ratingCount: 86,
            status: "online",
            totalDeliveries: 186,
            totalRatings: 86,
            vehicle: person.vehicle,
          }
        : {}),
    });

    for (let dow = 1; dow <= 7; dow += 1) {
      const isOff = dow === 5;
      add("shifts", `shift_${safeDocId(person.email)}_${dow}`, {
        id: `shift_${safeDocId(person.email)}_${dow}`,
        staffId: person.email,
        staffEmail: person.email,
        staffName: person.name,
        branchIds: person.branchIds,
        dayOfWeek: dow,
        startTime: person.shiftStart,
        endTime: person.shiftEnd,
        scheduledStart: person.shiftStart,
        scheduledEnd: person.shiftEnd,
        shiftType: isDriver ? "delivery" : "morning",
        employmentType: "full_time",
        isOff,
        isActive: true,
        createdAt: ts(dateAt(45, "09:00")),
        createdBy: "seed-script",
        updatedAt: ts(now),
        lastUpdated: ts(now),
        testData: true,
      });
    }

    const historicalSalary =
      person.email === "cashier.maryam@zayka.qa" ? 3000 : person.salary;
    add("staff_compensation_history", `comp_${safeDocId(person.email)}_initial`, {
      staffId: person.email,
      staffEmail: person.email,
      staffName: person.name,
      salary: historicalSalary,
      monthlySalary: historicalSalary,
      branchIds: person.branchIds,
      changedBy: "john@email.com",
      reason: "staff_created",
      effective_at: ts(dateAt(45, "09:05")),
      created_at: ts(dateAt(45, "09:05")),
      testData: true,
    });
    if (historicalSalary !== person.salary) {
      add("staff_compensation_history", `comp_${safeDocId(person.email)}_current`, {
        staffId: person.email,
        staffEmail: person.email,
        staffName: person.name,
        salary: person.salary,
        monthlySalary: person.salary,
        previousSalary: historicalSalary,
        branchIds: person.branchIds,
        changedBy: "john@email.com",
        reason: "salary_updated",
        effective_at: ts(dateAt(3, "09:05")),
        created_at: ts(dateAt(3, "09:05")),
        testData: true,
      });
    }
  }

  add("attendance_config", "default", {
    allow_unscheduled_clock_in: true,
    late_after_minutes: 10,
    very_late_after_minutes: 30,
    auto_absent_after_minutes: 180,
    overtime_trigger_minutes: 20,
    max_hours_per_day: 16,
    updatedAt: ts(now),
    testData: true,
  });

  add("payroll_config", "default", {
    working_days_per_month: 26,
    overtime_multiplier: 1.5,
    absent_deduction_enabled: true,
    partial_shift_deduction_type: "half_day",
    late_deduction_enabled: true,
    late_deduction_per_minute: 0,
    late_deduction_fraction_based: true,
    late_deduction_max_fraction: 0.5,
    max_hours_per_day: 16,
    early_leave_deduction_enabled: true,
    currency: "QAR",
    minimum_wage_floor: 1800,
    enable_minimum_wage: true,
    payroll_grace_period_minutes: 10,
    payroll_approval_mode: "auto",
    enable_overtime: true,
    housing_allowance: 650,
    transport_allowance: 350,
    weekend_days: [5],
    annual_leave_quota: 30,
    sick_leave_quota: 14,
    updated_at: ts(now),
    testData: true,
  });

  add("payroll_config_history", "payroll_config_default_april_snapshot", {
    working_days_per_month: 26,
    overtime_multiplier: 1.5,
    absent_deduction_enabled: true,
    partial_shift_deduction_type: "half_day",
    late_deduction_enabled: true,
    late_deduction_per_minute: 0,
    late_deduction_fraction_based: true,
    late_deduction_max_fraction: 0.5,
    max_hours_per_day: 16,
    early_leave_deduction_enabled: true,
    currency: "QAR",
    minimum_wage_floor: 1800,
    enable_minimum_wage: true,
    payroll_grace_period_minutes: 10,
    payroll_approval_mode: "auto",
    enable_overtime: true,
    housing_allowance: 725,
    transport_allowance: 400,
    weekend_days: [5],
    annual_leave_quota: 30,
    sick_leave_quota: 14,
    branchIds: [],
    scope: "default",
    effective_at: ts(dateAt(40, "09:00")),
    created_at: ts(dateAt(40, "09:00")),
    testData: true,
  });
  add("payroll_config_history", "payroll_config_default_current_snapshot", {
    working_days_per_month: 26,
    overtime_multiplier: 1.5,
    absent_deduction_enabled: true,
    partial_shift_deduction_type: "half_day",
    late_deduction_enabled: true,
    late_deduction_per_minute: 0,
    late_deduction_fraction_based: true,
    late_deduction_max_fraction: 0.5,
    max_hours_per_day: 16,
    early_leave_deduction_enabled: true,
    currency: "QAR",
    minimum_wage_floor: 1800,
    enable_minimum_wage: true,
    payroll_grace_period_minutes: 10,
    payroll_approval_mode: "auto",
    enable_overtime: true,
    housing_allowance: 650,
    transport_allowance: 350,
    weekend_days: [5],
    annual_leave_quota: 30,
    sick_leave_quota: 14,
    branchIds: [],
    scope: "default",
    effective_at: ts(dateAt(2, "09:00")),
    created_at: ts(dateAt(2, "09:00")),
    testData: true,
  });

  for (const branchId of branchIds) {
    add("payroll_config", branchId, {
      working_days_per_month: 26,
      overtime_multiplier: branchId === "mansoura" ? 1.4 : 1.5,
      absent_deduction_enabled: true,
      partial_shift_deduction_type: "half_day",
      late_deduction_enabled: true,
      late_deduction_per_minute: 0,
      late_deduction_fraction_based: true,
      late_deduction_max_fraction: 0.5,
      max_hours_per_day: 16,
      early_leave_deduction_enabled: true,
      currency: "QAR",
      minimum_wage_floor: 1800,
      enable_minimum_wage: true,
      payroll_grace_period_minutes: 10,
      payroll_approval_mode: "auto",
      enable_overtime: true,
      housing_allowance: branchId === "old_airport" ? 700 : 600,
      transport_allowance: 350,
      weekend_days: [5],
      annual_leave_quota: 30,
      sick_leave_quota: 14,
      updated_at: ts(now),
      testData: true,
    });

    add("payroll_config_history", `payroll_config_${branchId}_current_snapshot`, {
      working_days_per_month: 26,
      overtime_multiplier: branchId === "mansoura" ? 1.4 : 1.5,
      absent_deduction_enabled: true,
      partial_shift_deduction_type: "half_day",
      late_deduction_enabled: true,
      late_deduction_per_minute: 0,
      late_deduction_fraction_based: true,
      late_deduction_max_fraction: 0.5,
      max_hours_per_day: 16,
      early_leave_deduction_enabled: true,
      currency: "QAR",
      minimum_wage_floor: 1800,
      enable_minimum_wage: true,
      payroll_grace_period_minutes: 10,
      payroll_approval_mode: "auto",
      enable_overtime: true,
      housing_allowance: branchId === "old_airport" ? 700 : 600,
      transport_allowance: 350,
      weekend_days: [5],
      annual_leave_quota: 30,
      sick_leave_quota: 14,
      branchIds: [branchId],
      scope: "branch",
      effective_at: ts(dateAt(2, "09:05")),
      created_at: ts(dateAt(2, "09:05")),
      testData: true,
    });
  }

  const attendanceStaff = staff.filter((p) => p.role !== "super_admin");
  for (const person of attendanceStaff) {
    for (let daysAgo = 0; daysAgo < 10; daysAgo += 1) {
      const day = dateAt(daysAgo, "08:00");
      if (day.weekday === 5) continue;
      const late = (daysAgo + person.name.length) % 5 === 0 ? 14 : 0;
      const overtime = (daysAgo + person.name.length) % 4 === 0 ? 35 : 0;
      const startHour = parseInt(person.shiftStart.slice(0, 2), 10);
      const startMinute = parseInt(person.shiftStart.slice(3, 5), 10) + late;
      const clockIn = day.set({ hour: startHour, minute: startMinute, second: 0, millisecond: 0 });
      const scheduledHours = person.role === "driver" ? 11 : 9;
      const clockOut = clockIn.plus({ hours: scheduledHours, minutes: overtime - late });
      const totalHours = money(clockOut.diff(clockIn, "hours").hours);
      const status = late > 0 ? "late" : overtime > 0 ? "overtime" : "present";
      const docId = `attendance_${safeDocId(person.email)}_${dateString(day)}`;
      add("attendance", docId, {
        id: docId,
        staffId: person.email,
        staffEmail: person.email,
        staffName: person.name,
        branchIds: person.branchIds,
        date: dateString(day),
        clockIn: ts(clockIn),
        clockInTime: ts(clockIn),
        clockOut: ts(clockOut),
        clockOutTime: ts(clockOut),
        status,
        lateMinutes: late,
        earlyLeaveMinutes: 0,
        overtimeMinutes: overtime,
        totalHoursWorked: totalHours,
        scheduledStart: person.shiftStart,
        scheduledEnd: person.shiftEnd,
        scheduledStartTime: person.shiftStart,
        scheduledEndTime: person.shiftEnd,
        shiftId: `shift_${safeDocId(person.email)}_${day.weekday}`,
        scheduleSnapshot: {
          shiftId: `shift_${safeDocId(person.email)}_${day.weekday}`,
          startTime: person.shiftStart,
          endTime: person.shiftEnd,
          dayOfWeek: day.weekday,
          isOff: false,
        },
        isApproved: true,
        approvedBy: "john@email.com",
        note: "",
        notes: "",
        isAutoAbsent: false,
        regularizationStatus: "none",
        source: "seed-script",
        createdAt: ts(clockIn),
        updatedAt: ts(clockOut),
        lastUpdated: ts(clockOut),
        testData: true,
      });
    }
  }

  add("leave_requests", "leave_chef_rahul_sick_may", {
    staffId: "chef.rahul@zayka.qa",
    staffEmail: "chef.rahul@zayka.qa",
    staffName: "Rahul Sharma",
    branchIds,
    leaveType: "sick",
    status: "approved",
    startDate: ts(dateAt(6, "00:00")),
    endDate: ts(dateAt(6, "23:59")),
    totalDays: 1,
    reason: "Medical appointment",
    paid: true,
    requestedAt: ts(dateAt(8, "10:00")),
    reviewedAt: ts(dateAt(7, "12:00")),
    reviewedBy: "john@email.com",
    testData: true,
  });
  add("leave_requests", "leave_cashier_karim_pending", {
    staffId: "cashier.karim@zayka.qa",
    staffEmail: "cashier.karim@zayka.qa",
    staffName: "Karim Nasser",
    branchIds: ["mansoura"],
    leaveType: "annual",
    status: "pending",
    startDate: ts(dateAt(-6, "00:00")),
    endDate: ts(dateAt(-7, "23:59")),
    totalDays: 2,
    reason: "Family commitment",
    paid: true,
    requestedAt: ts(dateAt(1, "17:30")),
    testData: true,
  });

  const suppliers = [
    {
      id: "sup_doha_fresh",
      companyName: "Doha Fresh Vegetables WLL",
      contactPerson: "Nasser Al Kuwari",
      phone: "+97444660011",
      email: "sales@dohafresh.qa",
      categories: ["produce"],
      paymentTerms: "Net 7",
      rating: 5,
    },
    {
      id: "sup_gulf_poultry",
      companyName: "Gulf Meat & Poultry Trading",
      contactPerson: "Imran Qureshi",
      phone: "+97444660022",
      email: "orders@gulfmeat.qa",
      categories: ["meat"],
      paymentTerms: "Net 15",
      rating: 4,
    },
    {
      id: "sup_doha_seafood",
      companyName: "Doha Seafood Market Supplies",
      contactPerson: "Mariam Al Jaber",
      phone: "+97444660066",
      email: "fresh@dohaseafood.qa",
      categories: ["seafood"],
      paymentTerms: "Net 7",
      rating: 5,
    },
    {
      id: "sup_qatar_dairy",
      companyName: "Qatar Dairy Supplies",
      contactPerson: "Fatima Saleh",
      phone: "+97444660033",
      email: "accounts@qatardairy.qa",
      categories: ["dairy"],
      paymentTerms: "Net 15",
      rating: 5,
    },
    {
      id: "sup_spice_souq",
      companyName: "Spice Souq Trading",
      contactPerson: "Anil Menon",
      phone: "+97444660044",
      email: "hello@spicesouq.qa",
      categories: ["spices", "dry_goods"],
      paymentTerms: "Net 30",
      rating: 4,
    },
    {
      id: "sup_packaging_plus",
      companyName: "Packaging Plus Qatar",
      contactPerson: "Joseph Dsouza",
      phone: "+97444660055",
      email: "orders@packagingplus.qa",
      categories: ["packaging"],
      paymentTerms: "COD",
      rating: 4,
    },
  ];

  const supplierNameById = Object.fromEntries(suppliers.map((supplier) => [supplier.id, supplier.companyName]));
  const ingredients = [
    makeIngredient("ing_tomato_local", "Tomato Local", "produce", "kg", 4.5, { old_airport: 64, mansoura: 19 }, { old_airport: 18, mansoura: 8 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 7, barcode: "629100000101" }),
    makeIngredient("ing_onion_red", "Red Onion", "produce", "kg", 3.4, { old_airport: 52, mansoura: 16 }, { old_airport: 15, mansoura: 6 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 18 }),
    makeIngredient("ing_potato", "Potato", "produce", "kg", 3.2, { old_airport: 48, mansoura: 14 }, { old_airport: 12, mansoura: 5 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 21 }),
    makeIngredient("ing_cucumber", "Cucumber", "produce", "kg", 4.8, { old_airport: 20, mansoura: 7 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 6 }),
    makeIngredient("ing_coriander", "Coriander", "produce", "bunch", 1.2, { old_airport: 45, mansoura: 18 }, { old_airport: 12, mansoura: 6 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 4 }),
    makeIngredient("ing_mint", "Mint", "produce", "bunch", 1.5, { old_airport: 35, mansoura: 12 }, { old_airport: 10, mansoura: 5 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 4 }),
    makeIngredient("ing_green_chilli", "Green Chilli", "produce", "kg", 7, { old_airport: 8, mansoura: 3 }, { old_airport: 2, mansoura: 1 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 9 }),
    makeIngredient("ing_garlic", "Garlic", "produce", "kg", 8, { old_airport: 12, mansoura: 5 }, { old_airport: 3, mansoura: 2 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 30 }),
    makeIngredient("ing_ginger", "Ginger", "produce", "kg", 9, { old_airport: 10, mansoura: 4 }, { old_airport: 3, mansoura: 1.5 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 25 }),
    makeIngredient("ing_basmati_rice", "Basmati Rice", "dry_goods", "kg", 6.5, { old_airport: 180, mansoura: 65 }, { old_airport: 45, mansoura: 25 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_wheat_flour", "Wheat Flour", "dry_goods", "kg", 4.2, { old_airport: 90, mansoura: 36 }, { old_airport: 20, mansoura: 10 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["gluten"] }),
    makeIngredient("ing_sugar", "Sugar", "dry_goods", "kg", 4, { old_airport: 55, mansoura: 24 }, { old_airport: 12, mansoura: 6 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_cooking_oil", "Sunflower Oil", "dry_goods", "L", 7.5, { old_airport: 120, mansoura: 48 }, { old_airport: 25, mansoura: 12 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_ghee", "Ghee", "dairy", "kg", 24, { old_airport: 28, mansoura: 10 }, { old_airport: 7, mansoura: 4 }, { supplierIds: ["sup_qatar_dairy"], allergenTags: ["dairy"] }),
    makeIngredient("ing_milk", "Fresh Milk", "dairy", "L", 6.5, { old_airport: 75, mansoura: 28 }, { old_airport: 18, mansoura: 8 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 5, allergenTags: ["dairy"] }),
    makeIngredient("ing_yoghurt", "Plain Yoghurt", "dairy", "kg", 5.5, { old_airport: 42, mansoura: 16 }, { old_airport: 12, mansoura: 5 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 8, allergenTags: ["dairy"] }),
    makeIngredient("ing_cooking_cream", "Cooking Cream", "dairy", "L", 13, { old_airport: 24, mansoura: 9 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 10, allergenTags: ["dairy"] }),
    makeIngredient("ing_paneer", "Paneer", "dairy", "kg", 24, { old_airport: 30, mansoura: 11 }, { old_airport: 8, mansoura: 4 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 7, allergenTags: ["dairy"] }),
    makeIngredient("ing_chicken_boneless", "Chicken Boneless", "meat", "kg", 22, { old_airport: 85, mansoura: 32 }, { old_airport: 24, mansoura: 12 }, { supplierIds: ["sup_gulf_poultry"], isPerishable: true, shelfLifeDays: 3 }),
    makeIngredient("ing_lamb_cubes", "Lamb Cubes", "meat", "kg", 42, { old_airport: 44, mansoura: 16 }, { old_airport: 12, mansoura: 6 }, { supplierIds: ["sup_gulf_poultry"], isPerishable: true, shelfLifeDays: 3 }),
    makeIngredient("ing_biryani_masala", "Biryani Masala", "spices", "kg", 28, { old_airport: 12, mansoura: 4 }, { old_airport: 3, mansoura: 1.5 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_tea_powder", "Karak Tea Powder", "beverages", "kg", 42, { old_airport: 18, mansoura: 8 }, { old_airport: 4, mansoura: 2 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_cardamom", "Cardamom", "spices", "kg", 95, { old_airport: 3, mansoura: 1.2 }, { old_airport: 0.8, mansoura: 0.4 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_butter", "Unsalted Butter", "dairy", "kg", 32, { old_airport: 26, mansoura: 9 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 20, allergenTags: ["dairy"] }),
    makeIngredient("ing_cashew_nuts", "Cashew Nuts", "dry_goods", "kg", 44, { old_airport: 14, mansoura: 5 }, { old_airport: 3, mansoura: 1.5 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["nuts"] }),
    makeIngredient("ing_mixed_nuts", "Mixed Nuts", "dry_goods", "kg", 52, { old_airport: 10, mansoura: 4 }, { old_airport: 2, mansoura: 1 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["nuts"] }),
    makeIngredient("ing_eggs", "Eggs", "dairy", "dozen", 9.5, { old_airport: 36, mansoura: 14 }, { old_airport: 8, mansoura: 4 }, { supplierIds: ["sup_qatar_dairy"], isPerishable: true, shelfLifeDays: 21, allergenTags: ["eggs"] }),
    makeIngredient("ing_lemon", "Lemon", "produce", "kg", 5.5, { old_airport: 16, mansoura: 6 }, { old_airport: 4, mansoura: 2 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 12 }),
    makeIngredient("ing_capsicum", "Green Capsicum", "produce", "kg", 7.5, { old_airport: 18, mansoura: 7 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 8 }),
    makeIngredient("ing_carrot", "Carrot", "produce", "kg", 3.8, { old_airport: 25, mansoura: 10 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 14 }),
    makeIngredient("ing_green_peas", "Green Peas", "produce", "kg", 8, { old_airport: 18, mansoura: 8 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 7 }),
    makeIngredient("ing_chickpeas", "Chickpeas", "dry_goods", "kg", 6, { old_airport: 65, mansoura: 24 }, { old_airport: 14, mansoura: 6 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_black_lentils", "Black Lentils", "dry_goods", "kg", 8.5, { old_airport: 42, mansoura: 16 }, { old_airport: 10, mansoura: 4 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_kidney_beans", "Red Kidney Beans", "dry_goods", "kg", 7, { old_airport: 30, mansoura: 12 }, { old_airport: 8, mansoura: 3 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_chicken_with_bone", "Chicken With Bone", "meat", "kg", 15.5, { old_airport: 90, mansoura: 34 }, { old_airport: 25, mansoura: 12 }, { supplierIds: ["sup_gulf_poultry"], isPerishable: true, shelfLifeDays: 3 }),
    makeIngredient("ing_beef_mince", "Beef Mince", "meat", "kg", 34, { old_airport: 42, mansoura: 18 }, { old_airport: 10, mansoura: 5 }, { supplierIds: ["sup_gulf_poultry"], isPerishable: true, shelfLifeDays: 3 }),
    makeIngredient("ing_shawarma_spice", "Shawarma Spice Mix", "spices", "kg", 38, { old_airport: 9, mansoura: 4 }, { old_airport: 2, mansoura: 1 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_tahini", "Tahini", "dry_goods", "kg", 18, { old_airport: 20, mansoura: 8 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["sesame"] }),
    makeIngredient("ing_mango_pulp", "Mango Pulp", "beverages", "L", 10, { old_airport: 36, mansoura: 14 }, { old_airport: 8, mansoura: 4 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_condensed_milk", "Condensed Milk", "dairy", "kg", 13, { old_airport: 24, mansoura: 10 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_qatar_dairy"], allergenTags: ["dairy"] }),
    makeIngredient("ing_phyllo_pastry", "Phyllo Pastry", "dry_goods", "kg", 16, { old_airport: 18, mansoura: 7 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["gluten"] }),
    makeIngredient("ing_fish_fillet", "Hammour Fish Fillet", "seafood", "kg", 36, { old_airport: 24, mansoura: 9 }, { old_airport: 6, mansoura: 3 }, { supplierIds: ["sup_doha_seafood"], isPerishable: true, shelfLifeDays: 2, allergenTags: ["fish"] }),
    makeIngredient("ing_prawns", "Medium Prawns", "seafood", "kg", 48, { old_airport: 18, mansoura: 7 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_doha_seafood"], isPerishable: true, shelfLifeDays: 2, allergenTags: ["shellfish"] }),
    makeIngredient("ing_spinach", "Fresh Spinach", "produce", "kg", 9, { old_airport: 20, mansoura: 8 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_doha_fresh"], isPerishable: true, shelfLifeDays: 5 }),
    makeIngredient("ing_dates", "Qatari Dates", "dry_goods", "kg", 18, { old_airport: 22, mansoura: 9 }, { old_airport: 5, mansoura: 2 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_coffee_beans", "Arabic Coffee Beans", "beverages", "kg", 55, { old_airport: 10, mansoura: 4 }, { old_airport: 2, mansoura: 1 }, { supplierIds: ["sup_spice_souq"] }),
    makeIngredient("ing_mayo", "Mayonnaise", "dry_goods", "kg", 12, { old_airport: 16, mansoura: 6 }, { old_airport: 4, mansoura: 2 }, { supplierIds: ["sup_spice_souq"], allergenTags: ["eggs"] }),
    makeIngredient("ing_rose_syrup", "Rose Syrup", "beverages", "L", 11, { old_airport: 12, mansoura: 5 }, { old_airport: 3, mansoura: 1 }, { supplierIds: ["sup_spice_souq"] }),
  ];

  const ingredientById = {};
  for (const ingredient of ingredients) {
    ingredient.data.supplierName = supplierNameById[ingredient.data.supplierId] || "";
    ingredientById[ingredient.id] = ingredient.data;
    add("ingredients", ingredient.id, ingredient.data);
    for (const branchId of branchIds) {
      add("stock_movements", `initial_${ingredient.id}_${branchId}`, {
        id: `initial_${ingredient.id}_${branchId}`,
        branchIds: [branchId],
        itemId: ingredient.id,
        ingredientId: ingredient.id,
        ingredientName: ingredient.data.name,
        itemName: ingredient.data.name,
        movementType: "initial_stock",
        type: "initial_stock",
        itemType: "ingredient",
        quantity: ingredient.data.branchStocks[branchId] || 0,
        qty: ingredient.data.branchStocks[branchId] || 0,
        balanceBefore: 0,
        balanceAfter: ingredient.data.branchStocks[branchId] || 0,
        unitCost: ingredient.data.costPerUnit,
        costPerUnit: ingredient.data.costPerUnit,
        totalCost: money((ingredient.data.branchStocks[branchId] || 0) * ingredient.data.costPerUnit),
        totalAmount: money((ingredient.data.branchStocks[branchId] || 0) * ingredient.data.costPerUnit),
        reason: "Opening stock for realistic seed dataset",
        recordedBy: "john@email.com",
        createdAt: ts(dateAt(14, "08:00")),
        updatedAt: ts(dateAt(14, "08:00")),
        testData: true,
      });
    }
  }

  for (const supplier of suppliers) {
    const supplierIngredientIds = ingredients
      .filter((ingredient) => ingredient.data.supplierIds.includes(supplier.id))
      .map((ingredient) => ingredient.id);
    add("suppliers", supplier.id, {
      id: supplier.id,
      supplierId: supplier.id,
      name: supplier.companyName,
      companyName: supplier.companyName,
      supplierName: supplier.companyName,
      contactPerson: supplier.contactPerson,
      contactName: supplier.contactPerson,
      phone: supplier.phone,
      email: supplier.email,
      address: "Wholesale Market, Doha, Qatar",
      notes: "Seed supplier for realistic testing.",
      branchIds,
      ingredientIds: supplierIngredientIds,
      supplierCategories: supplier.categories,
      categories: supplier.categories,
      category: supplier.categories[0] || "general",
      paymentTerms: supplier.paymentTerms,
      rating: supplier.rating,
      isActive: true,
      active: true,
      status: "active",
      totalOrders: 0,
      totalSpend: 0,
      lastOrderAt: null,
      createdAt: ts(dateAt(50, "10:00")),
      createdBy: "seed-script",
      updatedAt: ts(now),
      lastUpdated: ts(now),
      testData: true,
    });
  }

  const categories = [
    ["cat_biryani", "Biryani", 10],
    ["cat_curries", "Curries", 20],
    ["cat_breads", "Breads", 30],
    ["cat_starters", "Starters", 40],
    ["cat_sides", "Sides", 50],
    ["cat_beverages", "Beverages", 60],
    ["cat_desserts", "Desserts", 70],
    ["cat_breakfast", "Breakfast", 80],
    ["cat_wraps", "Wraps", 90],
    ["cat_seafood", "Seafood", 100],
    ["cat_family_meals", "Family Meals", 110],
    ["cat_chutneys", "Chutneys & Sauces", 120],
  ];
  for (const [id, name, sortOrder] of categories) {
    add("menu_categories", id, {
      id,
      categoryId: id,
      name,
      title: name,
      displayName: name,
      name_ar: "",
      description: `${name} category`,
      imageUrl: "",
      icon: "",
      color: "",
      branchIds,
      sortOrder,
      isActive: true,
      active: true,
      visible: true,
      isVisible: true,
      createdAt: ts(dateAt(30, "09:00")),
      createdBy: "seed-script",
      updatedAt: ts(now),
      lastUpdated: ts(now),
      testData: true,
    });
  }
  const categoryNameById = Object.fromEntries(categories.map(([id, name]) => [id, name]));

  const recipeSpecs = [
    {
      id: "recipe_chicken_biryani",
      name: "Chicken Biryani",
      categoryTags: ["main", "lunch", "dinner"],
      prepTime: 32,
      servingSize: "1 plate",
      ingredients: [
        ["ing_basmati_rice", 0.18],
        ["ing_chicken_boneless", 0.22],
        ["ing_tomato_local", 0.08],
        ["ing_onion_red", 0.07],
        ["ing_yoghurt", 0.05],
        ["ing_biryani_masala", 0.012],
        ["ing_ghee", 0.02],
        ["ing_mint", 0.08],
        ["ing_coriander", 0.08],
      ],
      instructions: ["Wash and soak rice for 20 minutes.", "Cook masala with chicken until tender.", "Layer rice and chicken, then dum for 12 minutes."],
    },
    {
      id: "recipe_lamb_rogan_josh",
      name: "Lamb Rogan Josh",
      categoryTags: ["main", "dinner"],
      prepTime: 42,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_lamb_cubes", 0.24],
        ["ing_tomato_local", 0.1],
        ["ing_onion_red", 0.08],
        ["ing_yoghurt", 0.04],
        ["ing_garlic", 0.012],
        ["ing_ginger", 0.012],
        ["ing_cooking_oil", 0.025],
      ],
      instructions: ["Brown lamb cubes.", "Cook onion tomato base slowly.", "Simmer lamb until tender and glossy."],
    },
    {
      id: "recipe_paneer_butter_masala",
      name: "Paneer Butter Masala",
      categoryTags: ["main", "dinner"],
      prepTime: 24,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_paneer", 0.18],
        ["ing_tomato_local", 0.14],
        ["ing_onion_red", 0.04],
        ["ing_cooking_cream", 0.08],
        ["ing_ghee", 0.02],
        ["ing_garlic", 0.006],
      ],
      instructions: ["Prepare tomato cashew style gravy.", "Fold paneer gently.", "Finish with cream and ghee."],
    },
    {
      id: "recipe_garlic_naan",
      name: "Garlic Naan",
      categoryTags: ["bread", "side"],
      prepTime: 12,
      servingSize: "1 piece",
      ingredients: [
        ["ing_wheat_flour", 0.11],
        ["ing_yoghurt", 0.025],
        ["ing_garlic", 0.006],
        ["ing_ghee", 0.01],
      ],
      instructions: ["Knead dough and rest.", "Stretch and cook in tandoor.", "Brush garlic ghee on top."],
    },
    {
      id: "recipe_chicken_tikka",
      name: "Chicken Tikka",
      categoryTags: ["starter"],
      prepTime: 22,
      servingSize: "6 pieces",
      ingredients: [
        ["ing_chicken_boneless", 0.2],
        ["ing_yoghurt", 0.05],
        ["ing_biryani_masala", 0.01],
        ["ing_garlic", 0.006],
        ["ing_ginger", 0.006],
        ["ing_cooking_oil", 0.012],
      ],
      instructions: ["Marinate chicken.", "Skewer and grill.", "Serve with mint chutney."],
    },
    {
      id: "recipe_cucumber_raita",
      name: "Cucumber Raita",
      categoryTags: ["side"],
      prepTime: 6,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_yoghurt", 0.12],
        ["ing_cucumber", 0.08],
        ["ing_mint", 0.04],
      ],
      instructions: ["Whisk yoghurt.", "Fold grated cucumber and mint.", "Serve chilled."],
    },
    {
      id: "recipe_veg_pulao",
      name: "Vegetable Pulao",
      categoryTags: ["main", "lunch"],
      prepTime: 25,
      servingSize: "1 plate",
      ingredients: [
        ["ing_basmati_rice", 0.18],
        ["ing_potato", 0.07],
        ["ing_tomato_local", 0.06],
        ["ing_onion_red", 0.05],
        ["ing_cooking_oil", 0.02],
        ["ing_biryani_masala", 0.008],
      ],
      instructions: ["Temper spices.", "Add vegetables and rice.", "Steam until fluffy."],
    },
    {
      id: "recipe_karak_tea",
      name: "Karak Tea",
      categoryTags: ["beverage"],
      prepTime: 8,
      servingSize: "250 ml",
      ingredients: [
        ["ing_milk", 0.18],
        ["ing_tea_powder", 0.006],
        ["ing_sugar", 0.018],
        ["ing_cardamom", 0.001],
      ],
      instructions: ["Boil tea powder and cardamom.", "Add milk and sugar.", "Pull and serve hot."],
    },
    {
      id: "recipe_mutton_biryani",
      name: "Mutton Biryani",
      categoryTags: ["main", "lunch", "dinner"],
      prepTime: 45,
      servingSize: "1 plate",
      ingredients: [
        ["ing_basmati_rice", 0.18],
        ["ing_lamb_cubes", 0.22],
        ["ing_onion_red", 0.08],
        ["ing_tomato_local", 0.06],
        ["ing_yoghurt", 0.06],
        ["ing_biryani_masala", 0.014],
        ["ing_ghee", 0.02],
        ["ing_mint", 0.08],
        ["ing_coriander", 0.08],
      ],
      instructions: ["Marinate mutton with yoghurt and biryani masala.", "Cook mutton until tender.", "Layer with par-cooked rice and dum until aromatic."],
    },
    {
      id: "recipe_butter_chicken",
      name: "Butter Chicken",
      categoryTags: ["main", "dinner"],
      prepTime: 30,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_chicken_boneless", 0.22],
        ["ing_tomato_local", 0.12],
        ["ing_cooking_cream", 0.06],
        ["ing_butter", 0.025],
        ["ing_cashew_nuts", 0.015],
        ["ing_garlic", 0.006],
        ["ing_ginger", 0.006],
        ["ing_biryani_masala", 0.008],
      ],
      instructions: ["Grill marinated chicken.", "Blend tomato cashew gravy until smooth.", "Simmer chicken in gravy and finish with cream and butter."],
    },
    {
      id: "recipe_dal_makhani",
      name: "Dal Makhani",
      categoryTags: ["main", "dinner", "vegetarian"],
      prepTime: 50,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_black_lentils", 0.09],
        ["ing_kidney_beans", 0.025],
        ["ing_tomato_local", 0.1],
        ["ing_butter", 0.025],
        ["ing_cooking_cream", 0.04],
        ["ing_garlic", 0.006],
        ["ing_ginger", 0.004],
        ["ing_biryani_masala", 0.006],
      ],
      instructions: ["Pressure cook soaked lentils and beans.", "Simmer with tomato base until creamy.", "Finish slowly with butter and cream."],
    },
    {
      id: "recipe_chana_masala",
      name: "Chana Masala",
      categoryTags: ["main", "lunch", "vegetarian"],
      prepTime: 28,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_chickpeas", 0.12],
        ["ing_tomato_local", 0.1],
        ["ing_onion_red", 0.07],
        ["ing_cooking_oil", 0.02],
        ["ing_garlic", 0.006],
        ["ing_ginger", 0.006],
        ["ing_biryani_masala", 0.008],
        ["ing_coriander", 0.04],
      ],
      instructions: ["Cook chickpeas until soft.", "Prepare onion tomato masala.", "Simmer chickpeas in masala and finish with coriander."],
    },
    {
      id: "recipe_chicken_shawarma_plate",
      name: "Chicken Shawarma Plate",
      categoryTags: ["main", "lunch", "dinner"],
      prepTime: 24,
      servingSize: "1 plate",
      ingredients: [
        ["ing_chicken_boneless", 0.2],
        ["ing_shawarma_spice", 0.01],
        ["ing_yoghurt", 0.03],
        ["ing_tahini", 0.035],
        ["ing_cucumber", 0.06],
        ["ing_lemon", 0.025],
        ["ing_wheat_flour", 0.1],
      ],
      instructions: ["Marinate chicken with yoghurt and shawarma spice.", "Grill and slice thin.", "Serve with flatbread, cucumber, lemon and tahini sauce."],
    },
    {
      id: "recipe_beef_seekh_kebab",
      name: "Beef Seekh Kebab",
      categoryTags: ["starter", "dinner"],
      prepTime: 26,
      servingSize: "4 pieces",
      ingredients: [
        ["ing_beef_mince", 0.2],
        ["ing_onion_red", 0.04],
        ["ing_coriander", 0.05],
        ["ing_green_chilli", 0.01],
        ["ing_biryani_masala", 0.012],
        ["ing_cooking_oil", 0.01],
      ],
      instructions: ["Mix mince with aromatics and spices.", "Shape on skewers.", "Grill until juicy and charred."],
    },
    {
      id: "recipe_veg_samosa",
      name: "Vegetable Samosa",
      categoryTags: ["starter", "snack", "vegetarian"],
      prepTime: 30,
      servingSize: "2 pieces",
      ingredients: [
        ["ing_wheat_flour", 0.08],
        ["ing_potato", 0.12],
        ["ing_green_peas", 0.04],
        ["ing_onion_red", 0.03],
        ["ing_cooking_oil", 0.025],
        ["ing_biryani_masala", 0.006],
      ],
      instructions: ["Make crisp samosa dough.", "Prepare spiced potato pea filling.", "Fold and fry until golden."],
    },
    {
      id: "recipe_butter_naan",
      name: "Butter Naan",
      categoryTags: ["bread", "side"],
      prepTime: 12,
      servingSize: "1 piece",
      ingredients: [
        ["ing_wheat_flour", 0.11],
        ["ing_yoghurt", 0.025],
        ["ing_butter", 0.012],
      ],
      instructions: ["Knead and rest naan dough.", "Cook in tandoor.", "Brush with butter before service."],
    },
    {
      id: "recipe_paratha",
      name: "Tawa Paratha",
      categoryTags: ["bread", "side"],
      prepTime: 10,
      servingSize: "1 piece",
      ingredients: [
        ["ing_wheat_flour", 0.12],
        ["ing_ghee", 0.015],
        ["ing_cooking_oil", 0.005],
      ],
      instructions: ["Knead soft dough.", "Layer with ghee and roll.", "Cook on tawa until flaky."],
    },
    {
      id: "recipe_mango_lassi",
      name: "Mango Lassi",
      categoryTags: ["beverage"],
      prepTime: 5,
      servingSize: "300 ml",
      ingredients: [
        ["ing_mango_pulp", 0.12],
        ["ing_yoghurt", 0.18],
        ["ing_milk", 0.05],
        ["ing_sugar", 0.015],
        ["ing_cardamom", 0.0005],
      ],
      instructions: ["Blend yoghurt, mango pulp, milk and sugar.", "Finish with cardamom.", "Serve chilled."],
    },
    {
      id: "recipe_umm_ali",
      name: "Umm Ali",
      categoryTags: ["dessert"],
      prepTime: 22,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_phyllo_pastry", 0.06],
        ["ing_milk", 0.18],
        ["ing_condensed_milk", 0.04],
        ["ing_cooking_cream", 0.04],
        ["ing_mixed_nuts", 0.012],
        ["ing_sugar", 0.01],
      ],
      instructions: ["Toast pastry until crisp.", "Bake with sweet milk and cream.", "Finish with mixed nuts."],
    },
    {
      id: "recipe_egg_paratha_roll",
      name: "Egg Paratha Roll",
      categoryTags: ["breakfast", "wrap", "snack"],
      prepTime: 14,
      servingSize: "1 roll",
      ingredients: [
        ["ing_wheat_flour", 0.12],
        ["ing_eggs", 0.08],
        ["ing_onion_red", 0.04],
        ["ing_coriander", 0.04],
        ["ing_green_chilli", 0.004],
        ["ing_ghee", 0.01],
      ],
      instructions: ["Cook a flaky paratha.", "Scramble egg with onion, chilli and coriander.", "Roll tightly and toast before serving."],
    },
    {
      id: "recipe_chicken_kathi_roll",
      name: "Chicken Kathi Roll",
      categoryTags: ["wrap", "lunch", "dinner"],
      prepTime: 20,
      servingSize: "1 roll",
      ingredients: [
        ["ing_wheat_flour", 0.12],
        ["ing_chicken_boneless", 0.16],
        ["ing_yoghurt", 0.035],
        ["ing_onion_red", 0.05],
        ["ing_mint", 0.05],
        ["ing_cooking_oil", 0.012],
        ["ing_biryani_masala", 0.008],
      ],
      instructions: ["Marinate and grill chicken strips.", "Cook paratha until flaky.", "Assemble with onion, mint and chutney."],
    },
    {
      id: "recipe_fish_tikka",
      name: "Hammour Fish Tikka",
      categoryTags: ["seafood", "starter"],
      prepTime: 20,
      servingSize: "6 pieces",
      ingredients: [
        ["ing_fish_fillet", 0.22],
        ["ing_yoghurt", 0.035],
        ["ing_lemon", 0.025],
        ["ing_garlic", 0.005],
        ["ing_ginger", 0.005],
        ["ing_biryani_masala", 0.008],
        ["ing_cooking_oil", 0.012],
      ],
      instructions: ["Cut fish into even cubes.", "Marinate gently with yoghurt, lemon and spices.", "Grill quickly to keep fish moist."],
    },
    {
      id: "recipe_prawn_masala",
      name: "Prawn Masala",
      categoryTags: ["seafood", "main", "dinner"],
      prepTime: 24,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_prawns", 0.22],
        ["ing_tomato_local", 0.12],
        ["ing_onion_red", 0.08],
        ["ing_cooking_cream", 0.04],
        ["ing_garlic", 0.006],
        ["ing_ginger", 0.006],
        ["ing_cooking_oil", 0.018],
        ["ing_coriander", 0.04],
      ],
      instructions: ["Cook onion tomato masala.", "Add prawns and simmer briefly.", "Finish with cream and coriander."],
    },
    {
      id: "recipe_palak_paneer",
      name: "Palak Paneer",
      categoryTags: ["main", "vegetarian"],
      prepTime: 26,
      servingSize: "1 bowl",
      ingredients: [
        ["ing_spinach", 0.18],
        ["ing_paneer", 0.16],
        ["ing_onion_red", 0.05],
        ["ing_cooking_cream", 0.04],
        ["ing_garlic", 0.006],
        ["ing_ghee", 0.018],
      ],
      instructions: ["Blanch and puree spinach.", "Prepare garlic onion base.", "Fold paneer into spinach gravy and finish with cream."],
    },
    {
      id: "recipe_masala_fries",
      name: "Masala Fries",
      categoryTags: ["side", "snack"],
      prepTime: 12,
      servingSize: "1 basket",
      ingredients: [
        ["ing_potato", 0.24],
        ["ing_cooking_oil", 0.04],
        ["ing_biryani_masala", 0.006],
        ["ing_mayo", 0.025],
      ],
      instructions: ["Cut potatoes into fries.", "Fry until crisp.", "Toss with masala and serve with mayo."],
    },
    {
      id: "recipe_mint_chutney",
      name: "Mint Chutney",
      categoryTags: ["side", "sauce"],
      prepTime: 7,
      servingSize: "1 cup",
      ingredients: [
        ["ing_mint", 0.2],
        ["ing_coriander", 0.2],
        ["ing_yoghurt", 0.08],
        ["ing_lemon", 0.02],
        ["ing_green_chilli", 0.006],
      ],
      instructions: ["Wash herbs thoroughly.", "Blend with yoghurt, chilli and lemon.", "Chill before service."],
    },
    {
      id: "recipe_date_milkshake",
      name: "Date Milkshake",
      categoryTags: ["beverage", "dessert"],
      prepTime: 5,
      servingSize: "300 ml",
      ingredients: [
        ["ing_dates", 0.06],
        ["ing_milk", 0.22],
        ["ing_condensed_milk", 0.025],
        ["ing_cardamom", 0.0005],
      ],
      instructions: ["Soften dates.", "Blend with chilled milk and condensed milk.", "Finish with cardamom."],
    },
    {
      id: "recipe_arabic_coffee",
      name: "Arabic Coffee",
      categoryTags: ["beverage"],
      prepTime: 10,
      servingSize: "250 ml",
      ingredients: [
        ["ing_coffee_beans", 0.012],
        ["ing_cardamom", 0.002],
        ["ing_dates", 0.035],
      ],
      instructions: ["Brew lightly roasted coffee.", "Infuse with cardamom.", "Serve with dates."],
    },
    {
      id: "recipe_rose_milk",
      name: "Rose Milk",
      categoryTags: ["beverage"],
      prepTime: 4,
      servingSize: "300 ml",
      ingredients: [
        ["ing_milk", 0.24],
        ["ing_rose_syrup", 0.035],
        ["ing_sugar", 0.01],
      ],
      instructions: ["Mix rose syrup and sugar.", "Blend with chilled milk.", "Serve cold."],
    },
    {
      id: "recipe_family_biryani_meal",
      name: "Family Biryani Meal",
      categoryTags: ["family", "main", "dinner"],
      prepTime: 48,
      servingSize: "4 people",
      ingredients: [
        ["ing_basmati_rice", 0.72],
        ["ing_chicken_boneless", 0.72],
        ["ing_tomato_local", 0.24],
        ["ing_onion_red", 0.22],
        ["ing_yoghurt", 0.18],
        ["ing_biryani_masala", 0.045],
        ["ing_ghee", 0.08],
        ["ing_cucumber", 0.2],
        ["ing_mint", 0.16],
        ["ing_coriander", 0.16],
      ],
      instructions: ["Prepare family-size biryani base.", "Cook rice and chicken separately for even portions.", "Pack with raita garnish and service labels."],
    },
  ];

  function recipeCost(lines) {
    return money(lines.reduce((total, [ingredientId, qty]) => total + (ingredientById[ingredientId].costPerUnit || 0) * qty, 0));
  }

  const recipes = [];
  for (const spec of recipeSpecs) {
    const lines = spec.ingredients.map(([ingredientId, qty]) => {
      const ingredient = ingredientById[ingredientId];
      const lineCost = money((ingredient.costPerUnit || 0) * qty);
      return {
        id: ingredientId,
        ingredientId,
        itemId: ingredientId,
        ingredientName: ingredient.name,
        name: ingredient.name,
        quantity: qty,
        qty,
        unit: ingredient.unit,
        costPerUnit: ingredient.costPerUnit,
        lineCost,
        totalCost: lineCost,
        wastagePercent: 0,
      };
    });
    const totalCost = recipeCost(spec.ingredients);
    const recipe = {
      id: spec.id,
      data: {
        id: spec.id,
        recipeId: spec.id,
        branchIds,
        name: spec.name,
        description: `Standard tested recipe for ${spec.name}.`,
        ingredients: lines,
        totalCost,
        costOfDish: totalCost,
        costPerServing: totalCost,
        instructions: spec.instructions,
        preparationSteps: buildPreparationSteps(spec.instructions),
        steps: buildPreparationSteps(spec.instructions),
        prepTimeMinutes: spec.prepTime,
        yield: "1 portion",
        yieldQuantity: 1,
        yieldUnit: "portion",
        servingSize: spec.servingSize,
        difficultyLevel: spec.prepTime > 35 ? "hard" : spec.prepTime > 18 ? "medium" : "easy",
        categoryTags: spec.categoryTags,
        allergenTags: [...new Set(lines.flatMap((line) => ingredientById[line.ingredientId].allergenTags || []))],
        photoUrls: [],
        linkedMenuItemId: null,
        menuItemId: null,
        linkedMenuItemName: null,
        isActive: true,
        active: true,
        isGlobal: true,
        createdAt: ts(dateAt(30, "10:00")),
        updatedAt: ts(now),
        lastUpdated: ts(now),
        createdBy: "seed-script",
        testData: true,
      },
    };
    recipes.push(recipe);
  }

  const menuSpecs = [
    ["menu_chicken_biryani", "Chicken Biryani", "cat_biryani", "recipe_chicken_biryani", 32, true, { family: { name: "Family Pack", variantprice: 115 } }],
    ["menu_mutton_biryani", "Mutton Biryani", "cat_biryani", "recipe_mutton_biryani", 44, true, { family: { name: "Family Pack", variantprice: 164 } }],
    ["menu_lamb_rogan_josh", "Lamb Rogan Josh", "cat_curries", "recipe_lamb_rogan_josh", 48, true, null],
    ["menu_butter_chicken", "Butter Chicken", "cat_curries", "recipe_butter_chicken", 36, true, null],
    ["menu_paneer_butter_masala", "Paneer Butter Masala", "cat_curries", "recipe_paneer_butter_masala", 34, true, null],
    ["menu_dal_makhani", "Dal Makhani", "cat_curries", "recipe_dal_makhani", 26, false, null],
    ["menu_chana_masala", "Chana Masala", "cat_curries", "recipe_chana_masala", 22, false, null],
    ["menu_chicken_shawarma_plate", "Chicken Shawarma Plate", "cat_starters", "recipe_chicken_shawarma_plate", 30, true, null],
    ["menu_beef_seekh_kebab", "Beef Seekh Kebab", "cat_starters", "recipe_beef_seekh_kebab", 29, true, null],
    ["menu_veg_samosa", "Vegetable Samosa", "cat_starters", "recipe_veg_samosa", 8, false, null],
    ["menu_garlic_naan", "Garlic Naan", "cat_breads", "recipe_garlic_naan", 6, false, { butter: { name: "Butter Naan", variantprice: 7 } }],
    ["menu_butter_naan", "Butter Naan", "cat_breads", "recipe_butter_naan", 7, false, null],
    ["menu_paratha", "Tawa Paratha", "cat_breads", "recipe_paratha", 5, false, null],
    ["menu_chicken_tikka", "Chicken Tikka", "cat_starters", "recipe_chicken_tikka", 28, true, null],
    ["menu_cucumber_raita", "Cucumber Raita", "cat_sides", "recipe_cucumber_raita", 7, false, null],
    ["menu_veg_pulao", "Vegetable Pulao", "cat_biryani", "recipe_veg_pulao", 24, false, null],
    ["menu_mango_lassi", "Mango Lassi", "cat_beverages", "recipe_mango_lassi", 14, true, null],
    ["menu_karak_tea", "Karak Tea", "cat_beverages", "recipe_karak_tea", 5, true, null],
    ["menu_umm_ali", "Umm Ali", "cat_desserts", "recipe_umm_ali", 16, false, null],
    ["menu_egg_paratha_roll", "Egg Paratha Roll", "cat_breakfast", "recipe_egg_paratha_roll", 12, true, null],
    ["menu_chicken_kathi_roll", "Chicken Kathi Roll", "cat_wraps", "recipe_chicken_kathi_roll", 24, true, { cheese: { name: "Cheese Add-on", variantprice: 29 } }],
    ["menu_fish_tikka", "Hammour Fish Tikka", "cat_seafood", "recipe_fish_tikka", 36, true, null],
    ["menu_prawn_masala", "Prawn Masala", "cat_seafood", "recipe_prawn_masala", 44, true, null],
    ["menu_palak_paneer", "Palak Paneer", "cat_curries", "recipe_palak_paneer", 30, false, null],
    ["menu_masala_fries", "Masala Fries", "cat_sides", "recipe_masala_fries", 12, false, null],
    ["menu_mint_chutney", "Mint Chutney", "cat_chutneys", "recipe_mint_chutney", 4, false, null],
    ["menu_date_milkshake", "Date Milkshake", "cat_beverages", "recipe_date_milkshake", 15, true, null],
    ["menu_arabic_coffee", "Arabic Coffee", "cat_beverages", "recipe_arabic_coffee", 9, false, null],
    ["menu_rose_milk", "Rose Milk", "cat_beverages", "recipe_rose_milk", 10, false, null],
    ["menu_family_biryani_meal", "Family Biryani Meal", "cat_family_meals", "recipe_family_biryani_meal", 129, true, { extraRaita: { name: "Extra Raita", variantprice: 136 } }],
  ];

  const recipeById = Object.fromEntries(recipes.map((recipe) => [recipe.id, recipe]));
  const menuById = {};
  for (let i = 0; i < menuSpecs.length; i += 1) {
    const [id, name, categoryId, recipeId, price, isPopular, variants] = menuSpecs[i];
    const recipe = recipeById[recipeId];
    recipe.data.linkedMenuItemId = id;
    recipe.data.menuItemId = id;
    recipe.data.linkedMenuItemName = name;
    const dishCost = recipe.data.totalCost;
    const foodCostPercentage = money((dishCost / price) * 100);
    const categoryName = categoryNameById[categoryId] || "";
    const hasNonVegIngredient = recipe.data.ingredients.some((line) => /(chicken|lamb|mutton|beef|fish|prawn|hammour)/i.test(line.ingredientName));
    const isVeg = !hasNonVegIngredient && !/(chicken|lamb|mutton|beef|fish|prawn|hammour)/i.test(name);
    const marginAmount = money(price - dishCost);
    const marginPercentage = money(price > 0 ? (marginAmount / price) * 100 : 0);
    menuById[id] = { id, name, categoryId, categoryName, recipeId, price, dishCost };
    add("menu_items", id, {
      id,
      menuItemId: id,
      productId: id,
      name,
      name_ar: "",
      description: `Freshly prepared ${name} using the seeded recipe and inventory costing.`,
      description_ar: "",
      price,
      discountedPrice: id === "menu_chicken_biryani" ? 29 : null,
      finalPrice: id === "menu_chicken_biryani" ? 29 : price,
      imageUrl: "",
      EstimatedTime: String(recipe.data.prepTimeMinutes),
      sortOrder: (i + 1) * 10,
      isAvailable: true,
      available: true,
      isPopular,
      isVeg,
      calories: id === "menu_karak_tea" ? 120 : 520 + i * 35,
      preparationTime: recipe.data.prepTimeMinutes,
      categoryId,
      category: categoryName,
      categoryName,
      branchIds,
      tags: { spicy: ["menu_chicken_tikka", "menu_lamb_rogan_josh", "menu_prawn_masala", "menu_fish_tikka"].includes(id), bestseller: isPopular, vegetarian: isVeg },
      variants,
      discountExpiryDate: id === "menu_chicken_biryani" ? ts(now.plus({ days: 10 })) : null,
      lastUpdated: ts(now),
      createdAt: ts(dateAt(30, "10:10")),
      updatedAt: ts(now),
      createdBy: "seed-script",
      recipeId,
      recipeName: recipe.data.name,
      prepTimeMinutes: recipe.data.prepTimeMinutes,
      preparationSteps: recipe.data.preparationSteps,
      allergenWarnings: recipe.data.allergenTags,
      foodCostPercentage,
      dishCost,
      costOfDish: dishCost,
      costPerServing: dishCost,
      marginAmount,
      marginPercentage,
      outOfStockBranches: [],
      branchAvailability: Object.fromEntries(branchIds.map((branchId) => [branchId, true])),
      stockStatusByBranch: Object.fromEntries(branchIds.map((branchId) => [branchId, "available"])),
      inventoryTrackingEnabled: true,
      isGlobal: true,
      isActive: true,
      active: true,
      testData: true,
    });
  }

  for (const recipe of recipes) {
    add("recipes", recipe.id, recipe.data);
  }

  const poSpecs = [
    {
      id: "po_fresh_001",
      poNumber: "PO-202605-001",
      supplierId: "sup_doha_fresh",
      supplierName: "Doha Fresh Vegetables WLL",
      branchIds: ["old_airport"],
      day: 8,
      lines: [
        ["ing_tomato_local", 80, 4.5],
        ["ing_onion_red", 60, 3.4],
        ["ing_cucumber", 24, 4.8],
        ["ing_lemon", 18, 5.5],
        ["ing_capsicum", 20, 7.5],
        ["ing_carrot", 28, 3.8],
        ["ing_green_peas", 18, 8],
        ["ing_mint", 40, 1.5],
        ["ing_coriander", 50, 1.2],
      ],
    },
    {
      id: "po_meat_001",
      poNumber: "PO-202605-002",
      supplierId: "sup_gulf_poultry",
      supplierName: "Gulf Meat & Poultry Trading",
      branchIds: ["old_airport", "mansoura"],
      day: 7,
      lines: [
        ["ing_chicken_boneless", 95, 22],
        ["ing_chicken_with_bone", 90, 15.5],
        ["ing_lamb_cubes", 48, 42],
        ["ing_beef_mince", 42, 34],
      ],
    },
    {
      id: "po_seafood_001",
      poNumber: "PO-202605-005",
      supplierId: "sup_doha_seafood",
      supplierName: "Doha Seafood Market Supplies",
      branchIds: ["old_airport", "mansoura"],
      day: 6,
      lines: [
        ["ing_fish_fillet", 30, 36],
        ["ing_prawns", 24, 48],
      ],
    },
    {
      id: "po_dairy_001",
      poNumber: "PO-202605-003",
      supplierId: "sup_qatar_dairy",
      supplierName: "Qatar Dairy Supplies",
      branchIds: ["old_airport", "mansoura"],
      day: 5,
      lines: [
        ["ing_yoghurt", 55, 5.5],
        ["ing_paneer", 34, 24],
        ["ing_butter", 28, 32],
        ["ing_milk", 80, 6.5],
        ["ing_cooking_cream", 28, 13],
        ["ing_condensed_milk", 24, 13],
        ["ing_eggs", 36, 9.5],
      ],
    },
    {
      id: "po_dry_001",
      poNumber: "PO-202605-004",
      supplierId: "sup_spice_souq",
      supplierName: "Spice Souq Trading",
      branchIds: ["old_airport"],
      day: 4,
      lines: [
        ["ing_basmati_rice", 220, 6.5],
        ["ing_wheat_flour", 100, 4.2],
        ["ing_chickpeas", 65, 6],
        ["ing_black_lentils", 42, 8.5],
        ["ing_kidney_beans", 30, 7],
        ["ing_biryani_masala", 14, 28],
        ["ing_shawarma_spice", 9, 38],
        ["ing_tahini", 20, 18],
        ["ing_cashew_nuts", 14, 44],
        ["ing_mixed_nuts", 10, 52],
        ["ing_mango_pulp", 36, 10],
        ["ing_phyllo_pastry", 18, 16],
        ["ing_tea_powder", 20, 42],
      ],
    },
  ];

  for (const po of poSpecs) {
    const lineItems = po.lines.map(([ingredientId, orderedQty, unitCost]) => ({
      id: ingredientId,
      itemId: ingredientId,
      ingredientId,
      ingredientName: ingredientById[ingredientId].name,
      itemName: ingredientById[ingredientId].name,
      orderedQty,
      quantity: orderedQty,
      qty: orderedQty,
      receivedQty: orderedQty,
      receivedQuantity: orderedQty,
      unit: ingredientById[ingredientId].unit,
      unitCost,
      costPerUnit: unitCost,
      lineTotal: money(orderedQty * unitCost),
      total: money(orderedQty * unitCost),
      sku: ingredientById[ingredientId].sku,
      category: ingredientById[ingredientId].category,
    }));
    const totalAmount = money(lineItems.reduce((total, line) => total + line.lineTotal, 0));
    add("purchase_orders", po.id, {
      id: po.id,
      purchaseOrderId: po.id,
      poNumber: po.poNumber,
      orderNumber: po.poNumber,
      supplierId: po.supplierId,
      supplierName: po.supplierName,
      supplier: { id: po.supplierId, name: po.supplierName },
      status: "received",
      isPurchaseRequest: false,
      requestStatus: "approved",
      orderDate: ts(dateAt(po.day + 1, "09:30")),
      expectedDeliveryDate: ts(dateAt(po.day, "08:30")),
      receivedDate: ts(dateAt(po.day, "10:15")),
      lineItems,
      items: lineItems,
      orderItems: lineItems,
      totalAmount,
      subtotal: totalAmount,
      paymentStatus: "paid",
      invoiceNumber: `INV-${po.poNumber.replace("PO-", "")}`,
      notes: "Seed received purchase order with realistic QAR ingredient prices.",
      branchIds: po.branchIds,
      createdBy: "john@email.com",
      createdById: "john@email.com",
      requestedBy: "john@email.com",
      approvedBy: "john@email.com",
      receivedBy: "john@email.com",
      createdAt: ts(dateAt(po.day + 1, "09:20")),
      updatedAt: ts(dateAt(po.day, "10:20")),
      lastUpdated: ts(dateAt(po.day, "10:20")),
      history: [
        { action: "created", userId: "john@email.com", userName: "John Mathew", timestamp: ts(dateAt(po.day + 1, "09:20")) },
        { action: "received", userId: "john@email.com", userName: "John Mathew", timestamp: ts(dateAt(po.day, "10:20")) },
      ],
      testData: true,
    });
    add("expenses", `po_${po.id}`, expenseData({
      title: `Purchase Order ${po.poNumber}`,
      category: "supplies",
      amount: totalAmount,
      branchIds: po.branchIds,
      date: dateAt(po.day, "10:20"),
      vendorName: po.supplierName,
      tags: ["purchase_order", "inventory"],
      extra: { linkedPurchaseOrderId: po.id, isSystemGenerated: true },
    }));
  }

  function expenseData({ title, category, amount, branchIds: expenseBranchIds, date, vendorName, tags = [], extra = {} }) {
    return {
      title,
      description: `${title} - seeded realistic expense.`,
      category,
      frequency: "oneTime",
      amount,
      status: "completed",
      startDate: ts(date),
      endDate: null,
      nextDueDate: null,
      lastPaidDate: ts(date),
      branchIds: expenseBranchIds,
      createdBy: "john@email.com",
      createdByName: "John Mathew",
      createdAt: ts(date),
      updatedAt: ts(date),
      paymentHistory: [
        {
          id: `${date.toMillis()}_${amount.toFixed(2)}`,
          amount,
          method: "bank_transfer",
          paidAt: ts(date),
          note: "Seed payment",
          recordedBy: "john@email.com",
        },
      ],
      receiptUrl: null,
      attachments: [],
      vendorName,
      vendorContact: "",
      tags,
      isRecurring: false,
      testData: true,
      ...extra,
    };
  }

  add("expenses", "rent_old_airport_may", expenseData({ title: "May Rent - Old Airport", category: "rent", amount: 18500, branchIds: ["old_airport"], date: dateAt(7, "12:00"), vendorName: "Al Jazeera Real Estate", tags: ["rent", "fixed_cost"] }));
  add("expenses", "rent_mansoura_may", expenseData({ title: "May Rent - Mansoura", category: "rent", amount: 14200, branchIds: ["mansoura"], date: dateAt(7, "12:10"), vendorName: "Mansoura Properties", tags: ["rent", "fixed_cost"] }));
  add("expenses", "utilities_network_may", expenseData({ title: "Kahramaa Utilities - Network", category: "utilities", amount: 3860, branchIds, date: dateAt(3, "13:15"), vendorName: "Kahramaa", tags: ["utilities"] }));
  add("expenses", "marketing_may_launch", expenseData({ title: "May Promo Ads", category: "marketing", amount: 1250, branchIds, date: dateAt(2, "15:30"), vendorName: "Meta Ads", tags: ["promotions", "marketing"] }));
  add("expenses", "packaging_may_001", expenseData({ title: "Takeaway Packaging", category: "packaging", amount: 920, branchIds, date: dateAt(4, "11:10"), vendorName: "Packaging Plus Qatar", tags: ["packaging"] }));

  for (const branchId of branchIds) {
    add("expense_summaries", `${branchId}_${now.toFormat("yyyy_LL")}`, {
      branchIds: [branchId],
      year: now.year,
      month: now.month,
      totalAmount: branchId === "old_airport" ? 29840 : 23290,
      byCategory: branchId === "old_airport"
        ? { rent: 18500, supplies: 7600, utilities: 1930, marketing: 625, packaging: 460, other: 725 }
        : { rent: 14200, supplies: 6150, utilities: 1930, marketing: 625, packaging: 460, other: -75 },
      updatedAt: ts(now),
      testData: true,
    });
  }

  const aggregators = [
    {
      id: "talabat",
      name: "Talabat",
      sourceKey: "talabat",
      isBuiltIn: true,
      commissionPercent: 22,
      commissionPerOrder: 1.5,
      riderRatePerDelivery: 0,
      riderMode: "aggregator",
      branchRates: {
        old_airport: { commissionPercent: 21, commissionPerOrder: 1.5, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
        mansoura: { commissionPercent: 23, commissionPerOrder: 1.5, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
      },
    },
    {
      id: "snoonu",
      name: "Snoonu",
      sourceKey: "snoonu",
      isBuiltIn: true,
      commissionPercent: 20,
      commissionPerOrder: 1.25,
      riderRatePerDelivery: 0,
      riderMode: "aggregator",
      branchRates: {
        old_airport: { commissionPercent: 19.5, commissionPerOrder: 1.25, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
        mansoura: { commissionPercent: 20, commissionPerOrder: 1.25, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
      },
    },
    {
      id: "keeta",
      name: "Keeta",
      sourceKey: "keeta",
      isBuiltIn: true,
      commissionPercent: 18,
      commissionPerOrder: 2,
      riderRatePerDelivery: 0,
      riderMode: "aggregator",
      branchRates: {
        old_airport: { commissionPercent: 18, commissionPerOrder: 2, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
        mansoura: { commissionPercent: 17.5, commissionPerOrder: 2, riderRatePerDelivery: 0, riderMode: "aggregator", isEnabled: true },
      },
    },
    {
      id: "rafeeq",
      name: "Rafeeq",
      sourceKey: "rafeeq",
      isBuiltIn: true,
      commissionPercent: 15,
      commissionPerOrder: 1,
      riderRatePerDelivery: 9,
      riderMode: "own",
      branchRates: {
        old_airport: { commissionPercent: 15, commissionPerOrder: 1, riderRatePerDelivery: 9, riderMode: "own", isEnabled: true },
        mansoura: { commissionPercent: 16, commissionPerOrder: 1, riderRatePerDelivery: 8, riderMode: "own", isEnabled: true },
      },
      apiIntegration: {
        provider: "rafeeq_last_mile",
        enabled: false,
        environment: RAFEEQ_SEED_ENVIRONMENT,
        baseUrl: RAFEEQ_SEED_BASE_URL,
        defaultLocationId: RAFEEQ_SEED_LOCATION_ID,
        branchLocationIds: {
          old_airport: RAFEEQ_SEED_LOCATION_ID,
          mansoura: RAFEEQ_SEED_LOCATION_ID,
        },
        dispatchMode: "manual",
        vehicleChoice: 1,
        credentialsStorage: "firebase_functions_secrets",
        seedSafety: "qa_only_never_production",
      },
    },
    {
      id: "corporate_portal",
      name: "Corporate Catering Portal",
      sourceKey: "corporate_portal",
      isBuiltIn: false,
      commissionPercent: 8,
      commissionPerOrder: 0,
      riderRatePerDelivery: 6,
      riderMode: "own",
      branchRates: {
        old_airport: { commissionPercent: 8, commissionPerOrder: 0, riderRatePerDelivery: 6, riderMode: "own", isEnabled: true },
        mansoura: { commissionPercent: 7.5, commissionPerOrder: 0, riderRatePerDelivery: 6, riderMode: "own", isEnabled: true },
      },
    },
  ];
  for (const aggregator of aggregators) {
    if (aggregator.id === "rafeeq") {
      assertRafeeqSeedIsQaOnly(aggregator);
    }
    add("aggregators", aggregator.id, {
      id: aggregator.id,
      aggregatorId: aggregator.id,
      ...aggregator,
      displayName: aggregator.name,
      isActive: true,
      active: true,
      allowedBranchIds: branchIds,
      branchIds,
      createdAt: ts(dateAt(20, "10:00")),
      createdBy: "seed-script",
      updatedAt: ts(now),
      lastUpdated: ts(now),
      testData: true,
    });
  }

  const registerSessions = [
    {
      id: "reg_old_airport_today",
      branchId: "old_airport",
      openedBy: "cashier.maryam@zayka.qa",
      openingBalance: 600,
      openedAt: dateAt(0, "09:15"),
    },
    {
      id: "reg_mansoura_today",
      branchId: "mansoura",
      openedBy: "cashier.karim@zayka.qa",
      openingBalance: 500,
      openedAt: dateAt(0, "10:45"),
    },
  ];
  let oldAirportCounter = 1200;
  let mansouraCounter = 1200;
  const orders = [];

  function menuItem(id, quantity = 1, extra = {}) {
    const item = menuById[id];
    const unitPrice = extra.price || item.price;
    const addons = extra.addons || [];
    const addonTotal = addons.reduce((total, addon) => total + addon.price * quantity, 0);
    const total = money(unitPrice * quantity + addonTotal);
    return {
      id,
      productId: id,
      menuItemId: id,
      itemId: id,
      name: item.name,
      price: unitPrice,
      unitPrice,
      discountedPrice: null,
      finalPrice: unitPrice,
      quantity,
      qty: quantity,
      total,
      subtotal: total,
      totalPrice: total,
      amount: total,
      categoryId: item.categoryId,
      categoryName: item.categoryName || categoryNameById[item.categoryId] || "",
      category: item.categoryName || categoryNameById[item.categoryId] || "",
      recipeId: item.recipeId,
      dishCost: item.dishCost,
      lineFoodCost: money(item.dishCost * quantity),
      costOfDish: item.dishCost,
      notes: extra.notes || "",
      variant: extra.variant || null,
      modifiers: addons,
      ...(addons.length ? { addons } : {}),
    };
  }

  function bulkLine(id, quantity, notes = "") {
    const item = menuById[id];
    return {
      id,
      menuItemId: id,
      productId: id,
      menuItemName: item.name,
      name: item.name,
      categoryName: categoryNameById[item.categoryId] || "",
      recipeId: item.recipeId,
      quantity,
      qty: quantity,
      unitPrice: item.price,
      price: item.price,
      lineTotal: money(item.price * quantity),
      subtotal: money(item.price * quantity),
      ...(notes ? { notes } : {}),
    };
  }

  function buildBulkBom(lineItems, eventDate) {
    const accum = {};
    for (const item of lineItems) {
      const recipe = recipeById[item.recipeId];
      if (!recipe) continue;
      for (const line of recipe.data.ingredients) {
        const current = accum[line.ingredientId] || {
          ingredientId: line.ingredientId,
          ingredientName: line.ingredientName,
          totalQty: 0,
          unit: line.unit,
          isPerishable: ingredientById[line.ingredientId].isPerishable === true,
          shelfLifeDays: ingredientById[line.ingredientId].shelfLifeDays || null,
        };
        current.totalQty = money(current.totalQty + line.quantity * item.quantity);
        accum[line.ingredientId] = current;
      }
    }
    const today = qatarNow().startOf("day");
    const eventStart = eventDate.startOf("day");
    const daysUntilEvent = Math.floor(eventStart.diff(today, "days").days);
    const ingredientReservations = [];
    const procurementSchedule = [];
    for (const reservation of Object.values(accum)) {
      const defer =
        reservation.isPerishable &&
        reservation.shelfLifeDays &&
        daysUntilEvent > reservation.shelfLifeDays;
      const procureByDate = defer
        ? eventDate.minus({ days: Math.max((reservation.shelfLifeDays || 1) - 1, 0) })
        : null;
      ingredientReservations.push({
        ingredientId: reservation.ingredientId,
        ingredientName: reservation.ingredientName,
        totalQty: reservation.totalQty,
        unit: reservation.unit,
        isPerishable: reservation.isPerishable,
        isDeferred: Boolean(defer),
        ...(procureByDate ? { procureByDate: ts(procureByDate) } : {}),
        ...(reservation.shelfLifeDays ? { shelfLifeDays: reservation.shelfLifeDays } : {}),
      });
      if (defer) {
        procurementSchedule.push({
          ingredientId: reservation.ingredientId,
          ingredientName: reservation.ingredientName,
          totalQty: reservation.totalQty,
          unit: reservation.unit,
          procureByDate: ts(procureByDate),
          shelfLifeDays: reservation.shelfLifeDays,
          isProcured: false,
        });
      }
    }
    return { ingredientReservations, procurementSchedule };
  }

  function aggregatorSnapshot(source, branchId, total) {
    const config = aggregators.find((a) => a.id === source);
    const rate = config.branchRates[branchId] || config;
    const percentAmount = money(total * (rate.commissionPercent / 100));
    const fixed = money(rate.commissionPerOrder || 0);
    const riderMode = rate.riderMode || "aggregator";
    const aggregatorRiderFee = riderMode === "aggregator" ? money(rate.riderRatePerDelivery || 0) : 0;
    const ownRiderDeliveryCost = riderMode === "own" ? money(rate.riderRatePerDelivery || 0) : 0;
    const deduction = money(percentAmount + fixed + aggregatorRiderFee);
    return {
      isAggregatorOrder: true,
      aggregatorSource: source,
      aggregatorId: source,
      aggregatorName: config.name,
      aggregatorRiderMode: riderMode,
      usingAggregatorRider: riderMode === "aggregator",
      deliveryHandledBy: riderMode === "aggregator" ? "aggregator" : "own_rider",
      fulfillmentMode: riderMode === "aggregator" ? "third_party_rider" : "restaurant_rider",
      aggregatorCommissionPercent: rate.commissionPercent,
      aggregatorCommissionAmount: percentAmount,
      aggregatorFixedCommission: fixed,
      aggregatorRiderFee,
      ownRiderDeliveryCost,
      aggregatorDeductionAmount: deduction,
      aggregatorTotalDeduction: deduction,
      aggregatorNetReceivable: money(total - deduction),
      aggregatorNetAfterOwnRiderCost: money(total - deduction - ownRiderDeliveryCost),
      aggregatorSettlementStatus: "pending",
      aggregatorSettlementDueDate: ts(now.plus({ days: 7 })),
      aggregatorExternalOrderId: `${source.toUpperCase()}-${now.toFormat("yyyyLLdd")}-${Math.floor(10000 + Math.random() * 89999)}`,
      aggregatorCommissionBreakdown: {
        grossOrderAmount: total,
        percentageCommission: percentAmount,
        fixedCommission: fixed,
        aggregatorRiderFee,
        ownRiderDeliveryCost,
        totalDeduction: deduction,
        netReceivable: money(total - deduction),
      },
      aggregatorRateScope: "branch",
      aggregatorRateBranchIds: [branchId],
      aggregatorCalculatedAt: ts(now),
    };
  }

  function addOrder(spec) {
    const branchId = spec.branchId;
    const orderNumber = branchId === "old_airport" ? ++oldAirportCounter : ++mansouraCounter;
    const timestamp = dateAt(spec.daysAgo, spec.time);
    const subtotal = money(spec.items.reduce((total, item) => total + item.total, 0));
    const discountPercent = spec.discountPercent || 0;
    const discount = money(subtotal * (discountPercent / 100));
    const totalAmount = money(subtotal - discount);
    const isPaid = ["paid", "collected", "delivered", "served"].includes(spec.status);
    const paymentTime = timestamp.plus({ minutes: spec.paymentAfterMinutes || 18 });
    const source = spec.source || "pos";
    const effectiveSourceKey = source === "aggregator" ? (spec.aggregatorSource || "talabat") : source;
    const alertDeadline =
      source === "aggregator" && spec.status === "pending"
        ? now.plus({ seconds: 45 })
        : timestamp.plus({ seconds: 30 });
    const customer = {
      name: spec.customerName || "Walk-in Customer",
      phone: spec.customerPhone || "",
      email: spec.customerEmail || "",
    };
    const data = {
      id: spec.id,
      orderId: spec.id,
      branchIds: [branchId],
      source,
      orderSource: source,
      order_source: effectiveSourceKey,
      Order_source: effectiveSourceKey.toUpperCase(),
      platform: effectiveSourceKey,
      Order_type: spec.orderType,
      orderType: spec.orderType,
      status: spec.status,
      items: spec.items,
      orderItems: spec.items,
      customer,
      customerName: customer.name,
      customerPhone: customer.phone,
      customerEmail: customer.email,
      ...(spec.tableId ? { tableId: spec.tableId, tableName: spec.tableName, tableNumber: spec.tableName, guestCount: spec.guestCount || 2, numberOfGuests: spec.guestCount || 2 } : {}),
      subtotal,
      discount,
      discountPercent,
      totalAmount,
      grandTotal: totalAmount,
      netAmount: totalAmount,
      amountPaid: isPaid ? totalAmount : 0,
      balanceDue: isPaid ? 0 : totalAmount,
      deliveryFee: spec.orderType === "delivery" ? 0 : 0,
      serviceCharge: 0,
      itemCount: spec.items.reduce((total, item) => total + item.quantity, 0),
      notes: spec.notes || "",
      specialInstructions: spec.notes || "",
      ...(spec.deliveryAddress ? { deliveryAddress: spec.deliveryAddress } : {}),
      timestamp: ts(timestamp),
      createdAt: ts(timestamp),
      createdBy: spec.createdBy || (branchId === "old_airport" ? "cashier.maryam@zayka.qa" : "cashier.karim@zayka.qa"),
      kotPrinted: true,
      posOrder: source === "pos",
      orderNumber,
      dailyOrderNumber: `${branchId === "old_airport" ? "OA" : "MN"}-${timestamp.toFormat("yyyyLLdd")}-${String(orderNumber).padStart(4, "0")}`,
      orderStatus: spec.status,
      kdsStatus: spec.status === "pending" ? "pending" : spec.status === "prepared" ? "ready" : "accepted",
      tableStatus: spec.tableId ? (isPaid ? "needs_cleaning" : "occupied") : null,
      paymentStatus: isPaid ? "paid" : "unpaid",
      isPaid,
      paymentMethod: isPaid ? spec.paymentMethod || "cash" : null,
      paymentMethods: isPaid ? [spec.paymentMethod || "cash"] : [],
      paymentAmount: isPaid ? totalAmount : 0,
      paymentAppliedAmount: isPaid ? totalAmount : 0,
      paymentChange: 0,
      payments: isPaid
        ? [
            {
              method: spec.paymentMethod || "cash",
              amount: totalAmount,
              change: 0,
              appliedAmount: totalAmount,
              timestamp: ts(paymentTime),
              collectedBy: spec.createdBy || (branchId === "old_airport" ? "cashier.maryam@zayka.qa" : "cashier.karim@zayka.qa"),
            },
          ]
        : [],
      payment: {
        status: isPaid ? "paid" : "unpaid",
        method: isPaid ? spec.paymentMethod || "cash" : null,
        amount: isPaid ? totalAmount : 0,
        paidAt: isPaid ? ts(paymentTime) : null,
      },
      timestamps: {
        [spec.status]: ts(timestamp),
        ...(isPaid ? { paid: ts(paymentTime) } : {}),
      },
      pendingAt: spec.status === "pending" ? ts(timestamp) : null,
      acceptedAt: spec.status === "pending" ? null : ts(timestamp.plus({ minutes: 1 })),
      preparedAt: ["prepared", "delivered", "served", "paid", "collected"].includes(spec.status) ? ts(timestamp.plus({ minutes: 18 })) : null,
      deliveredAt: ["delivered", "served", "paid", "collected"].includes(spec.status) ? ts(timestamp.plus({ minutes: 32 })) : null,
      updatedAt: ts(isPaid ? paymentTime : timestamp),
      autoAcceptDeadline: ts(alertDeadline),
      isAutoAccepted: spec.status !== "pending",
      kitchenDecisionStatus: spec.status === "pending" ? "pending" : "accepted",
      showPopupAlert: source === "aggregator" && spec.status === "pending",
      popupAlertAcknowledged: !(source === "aggregator" && spec.status === "pending"),
      receiptPrinted: isPaid,
      inventoryDeducted: isPaid,
      registerSessionId: branchId === "old_airport" ? "reg_old_airport_today" : "reg_mansoura_today",
      totalFoodCost: money(spec.items.reduce((total, item) => total + (item.lineFoodCost || 0), 0)),
      grossProfit: money(totalAmount - spec.items.reduce((total, item) => total + (item.lineFoodCost || 0), 0)),
      channelLabel: source === "aggregator" ? effectiveSourceKey.toUpperCase() : source.toUpperCase(),
      currency: "QAR",
      timezone: QATAR_ZONE,
      testData: true,
      ...(source === "aggregator" ? aggregatorSnapshot(spec.aggregatorSource || "talabat", branchId, totalAmount) : {}),
    };
    orders.push({ id: spec.id, data, branchId, totalAmount, paymentMethod: spec.paymentMethod || "cash", status: spec.status });
    add("Orders", spec.id, data);
  }

  const customers = [
    ["Walk-in Customer", "", ""],
    ["Sarah Ahmed", "+97466001234", "sarah.ahmed@email.com"],
    ["Hamad Al Thani", "+97466002345", "hamad@email.com"],
    ["Priya Menon", "+97466003456", "priya.menon@email.com"],
    ["Omar Faris", "+97466004567", "omar.faris@email.com"],
    ["Noura Saleh", "+97466005678", "noura.saleh@email.com"],
  ];

  for (let day = 0; day < 12; day += 1) {
    const c1 = customers[(day % (customers.length - 1)) + 1];
    const c2 = customers[((day + 2) % (customers.length - 1)) + 1];
    addOrder({
      id: `seed_oa_dine_${day}`,
      branchId: "old_airport",
      daysAgo: day,
      time: day % 2 === 0 ? "13:10" : "20:15",
      orderType: "dine_in",
      status: "paid",
      tableId: `OA${String((day % 8) + 1).padStart(2, "0")}`,
      tableName: `OA-${(day % 8) + 1}`,
      guestCount: 2 + (day % 4),
      items: day % 3 === 0
        ? [menuItem("menu_butter_chicken", 2), menuItem("menu_butter_naan", 4), menuItem("menu_cucumber_raita", 1), menuItem("menu_mango_lassi", 2)]
        : day % 3 === 1
          ? [menuItem("menu_mutton_biryani", 2), menuItem("menu_dal_makhani", 1), menuItem("menu_paratha", 3), menuItem("menu_umm_ali", 2)]
          : [menuItem("menu_chicken_biryani", 2), menuItem("menu_garlic_naan", 3), menuItem("menu_cucumber_raita", 1), menuItem("menu_karak_tea", 2)],
      customerName: c1[0],
      customerPhone: c1[1],
      customerEmail: c1[2],
      paymentMethod: day % 3 === 0 ? "card" : "cash",
      discountPercent: day % 5 === 0 ? 5 : 0,
    });
    addOrder({
      id: `seed_mn_takeaway_${day}`,
      branchId: "mansoura",
      daysAgo: day,
      time: day % 2 === 0 ? "14:05" : "19:25",
      orderType: "takeaway",
      status: "collected",
      items: day % 3 === 0
        ? [menuItem("menu_paneer_butter_masala", 1), menuItem("menu_garlic_naan", 2), menuItem("menu_veg_pulao", 1)]
        : day % 3 === 1
          ? [menuItem("menu_chana_masala", 1), menuItem("menu_paratha", 2), menuItem("menu_veg_samosa", 2)]
          : [menuItem("menu_dal_makhani", 1), menuItem("menu_butter_naan", 2), menuItem("menu_mango_lassi", 1)],
      customerName: c2[0],
      customerPhone: c2[1],
      customerEmail: c2[2],
      paymentMethod: day % 2 === 0 ? "card" : "cash",
    });
    addOrder({
      id: `seed_agg_${day}`,
      branchId: day % 2 === 0 ? "old_airport" : "mansoura",
      daysAgo: day,
      time: "21:10",
      source: "aggregator",
      aggregatorSource: day % 5 === 0 ? "talabat" : day % 5 === 1 ? "keeta" : day % 5 === 2 ? "rafeeq" : day % 5 === 3 ? "snoonu" : "corporate_portal",
      orderType: "delivery",
      status: "delivered",
      items: day % 4 === 0
        ? [menuItem("menu_lamb_rogan_josh", 1), menuItem("menu_garlic_naan", 2), menuItem("menu_karak_tea", 1)]
        : day % 4 === 1
          ? [menuItem("menu_chicken_shawarma_plate", 1), menuItem("menu_veg_samosa", 1), menuItem("menu_mango_lassi", 1)]
          : day % 4 === 2
            ? [menuItem("menu_beef_seekh_kebab", 1), menuItem("menu_paratha", 2), menuItem("menu_chana_masala", 1)]
            : [menuItem("menu_chicken_tikka", 1), menuItem("menu_butter_naan", 2), menuItem("menu_umm_ali", 1)],
      customerName: customers[(day + 3) % customers.length][0],
      customerPhone: customers[(day + 3) % customers.length][1],
      customerEmail: customers[(day + 3) % customers.length][2],
      paymentMethod: "online",
    });
  }

  addOrder({
    id: "seed_active_kds_pending_oa",
    branchId: "old_airport",
    daysAgo: 0,
    time: "18:40",
    orderType: "dine_in",
    status: "pending",
    tableId: "OA03",
    tableName: "OA-3",
    guestCount: 4,
    items: [menuItem("menu_chicken_tikka", 2), menuItem("menu_garlic_naan", 4)],
    customerName: "Walk-in Customer",
  });
  addOrder({
    id: "seed_active_preparing_mn",
    branchId: "mansoura",
    daysAgo: 0,
    time: "18:50",
    orderType: "takeaway",
    status: "preparing",
    items: [menuItem("menu_chicken_biryani", 1), menuItem("menu_cucumber_raita", 1)],
    customerName: "Lina Joseph",
    customerPhone: "+97466008888",
    customerEmail: "lina.joseph@email.com",
  });
  addOrder({
    id: "seed_agg_alert_pending_talabat_oa",
    branchId: "old_airport",
    daysAgo: 0,
    time: "19:05",
    source: "aggregator",
    aggregatorSource: "talabat",
    orderType: "delivery",
    status: "pending",
    items: [menuItem("menu_butter_chicken", 1), menuItem("menu_garlic_naan", 2), menuItem("menu_mango_lassi", 1)],
    customerName: "Aggregator Guest",
    customerPhone: "+97466111101",
    customerEmail: "talabat.guest@example.com",
    paymentMethod: "online",
    notes: "Talabat live pending order for popup alert testing.",
    deliveryAddress: "Zone 45, Old Airport, Doha",
  });
  addOrder({
    id: "seed_agg_handed_snoonu_oa",
    branchId: "old_airport",
    daysAgo: 0,
    time: "18:25",
    source: "aggregator",
    aggregatorSource: "snoonu",
    orderType: "delivery",
    status: "prepared",
    items: [menuItem("menu_chicken_shawarma_plate", 2), menuItem("menu_veg_samosa", 2)],
    customerName: "Snoonu Customer",
    customerPhone: "+97466111102",
    customerEmail: "snoonu.customer@example.com",
    paymentMethod: "online",
    notes: "Food handed to aggregator rider, awaiting delivered confirmation.",
    deliveryAddress: "Najma Street, Doha",
  });
  addOrder({
    id: "seed_agg_own_rider_preparing_rafeeq_mn",
    branchId: "mansoura",
    daysAgo: 0,
    time: "18:35",
    source: "aggregator",
    aggregatorSource: "rafeeq",
    orderType: "delivery",
    status: "preparing",
    items: [menuItem("menu_beef_seekh_kebab", 1), menuItem("menu_paratha", 2), menuItem("menu_karak_tea", 2)],
    customerName: "Rafeeq Own Rider Customer",
    customerPhone: "+97466111103",
    customerEmail: "rafeeq.ownrider@example.com",
    paymentMethod: "online",
    notes: "Rafeeq order configured for own rider assignment flow.",
    deliveryAddress: "Mansoura, Doha",
  });
  addOrder({
    id: "seed_agg_corporate_delivered_mn",
    branchId: "mansoura",
    daysAgo: 1,
    time: "12:20",
    source: "aggregator",
    aggregatorSource: "corporate_portal",
    orderType: "delivery",
    status: "delivered",
    items: [menuItem("menu_chicken_biryani", 6), menuItem("menu_butter_naan", 8), menuItem("menu_cucumber_raita", 4), menuItem("menu_umm_ali", 6)],
    customerName: "Al Noor Trading",
    customerPhone: "+97466111104",
    customerEmail: "admin@alnoortrading.qa",
    paymentMethod: "online",
    notes: "Corporate lunch order through custom aggregator portal.",
    deliveryAddress: "Al Sadd office tower, Doha",
  });

  for (const order of orders.filter((o) => ["paid", "collected", "delivered"].includes(o.status))) {
    add("ingredient_usage_history", `usage_${order.id}`, {
      orderId: order.id,
      branchIds: [order.branchId],
      totalFoodCost: order.data.totalFoodCost,
      totalAmount: order.totalAmount,
      grossProfit: order.data.grossProfit,
      items: order.data.items.map((item) => ({
        menuItemId: item.menuItemId,
        name: item.name,
        quantity: item.quantity,
        lineFoodCost: item.lineFoodCost,
      })),
      createdAt: order.data.timestamp,
      recordedBy: "seed-script",
      testData: true,
    });
  }

  for (const reg of registerSessions) {
    const regOrders = orders.filter((o) => o.data.registerSessionId === reg.id && ["paid", "collected", "delivered"].includes(o.status));
    const cash = money(regOrders.filter((o) => o.paymentMethod === "cash").reduce((sum, o) => sum + o.totalAmount, 0));
    const card = money(regOrders.filter((o) => o.paymentMethod === "card").reduce((sum, o) => sum + o.totalAmount, 0));
    const online = money(regOrders.filter((o) => o.paymentMethod === "online").reduce((sum, o) => sum + o.totalAmount, 0));
    add("pos_registers", reg.id, {
      branchIds: [reg.branchId],
      openedBy: reg.openedBy,
      openingBalance: reg.openingBalance,
      openedAt: ts(reg.openedAt),
      closedAt: null,
      closingBalance: null,
      expectedBalance: null,
      expectedCashBalance: null,
      closedBy: null,
      notes: "Seed open register",
      date: dateString(reg.openedAt),
      totalOrders: regOrders.length,
      totalCancelled: 0,
      totalCashSales: cash,
      totalCardSales: card,
      totalOnlineSales: online,
      totalRefunds: 0,
      sessionDurationMinutes: 0,
      isForceClosed: false,
      overriddenBy: null,
      activeOrdersAtClose: orders.filter((o) => o.branchId === reg.branchId && !["paid", "collected", "delivered", "cancelled"].includes(o.status)).length,
      testData: true,
    });
  }

  add("stock_transfers", "transfer_ck_to_mansoura_001", {
    transferNumber: "TRF-202605-001",
    sourceBranchId: "old_airport",
    sourceBranchName: "Zayka Old Airport",
    sourceIsCentralKitchen: true,
    destinationBranchId: "mansoura",
    destinationBranchName: "Zayka Mansoura",
    destinationIsCentralKitchen: false,
    transferType: "branch_request",
    status: "received",
    items: [
      { itemType: "ingredient", ingredientId: "ing_tomato_local", ingredientName: "Tomato Local", quantity: 12, unit: "kg", costPerUnit: 4.5 },
      { itemType: "ingredient", ingredientId: "ing_chicken_boneless", ingredientName: "Chicken Boneless", quantity: 15, unit: "kg", costPerUnit: 22 },
      { itemType: "ingredient", ingredientId: "ing_basmati_rice", ingredientName: "Basmati Rice", quantity: 25, unit: "kg", costPerUnit: 6.5 },
    ],
    totalCost: money(12 * 4.5 + 15 * 22 + 25 * 6.5),
    notes: "Regular stock request from Mansoura to central kitchen.",
    createdBy: "mohammed.manager@zayka.qa",
    createdAt: ts(dateAt(2, "09:30")),
    lastStatusChangedAt: ts(dateAt(2, "14:15")),
    approvedBy: "aisha.manager@zayka.qa",
    approvedAt: ts(dateAt(2, "10:00")),
    receivedBy: "mohammed.manager@zayka.qa",
    receivedAt: ts(dateAt(2, "14:15")),
    branchIds,
    recordLabel: "Zayka Old Airport -> Zayka Mansoura (TRF-202605-001)",
    testData: true,
  });

  add("ck_alerts", "ck_alert_low_tomato_mansoura", {
    type: "low_stock",
    title: "Mansoura tomato stock near reorder level",
    message: "Tomato Local at Mansoura is approaching the configured minimum threshold.",
    branchIds: ["mansoura", "old_airport"],
    sourceBranchId: "old_airport",
    destinationBranchId: "mansoura",
    ingredientId: "ing_tomato_local",
    status: "open",
    severity: "medium",
    createdAt: ts(dateAt(0, "08:45")),
    updatedAt: ts(dateAt(0, "08:45")),
    testData: true,
  });

  add("app_notifications", "notif_seed_mansoura_stock", {
    branchIds: ["mansoura"],
    type: "menu_item_restocked",
    category: "inventory",
    severity: "success",
    title: "Chicken Biryani is available again",
    body: "Required ingredients are back in stock. Chicken Biryani is available for ordering for Zayka Mansoura.",
    entityType: "menu_item",
    entityId: "dish_chicken_biryani",
    routeKey: "inventory_menu_items",
    targetRoles: ["super_admin", "branch_admin", "branch_manager", "manager"],
    targetPermissions: ["canManageInventory", "canManageIngredients"],
    createdAt: ts(dateAt(0, "09:05")),
    createdAtMs: dateAt(0, "09:05").toMillis(),
    readBy: [],
    dismissedBy: [],
    dedupeKey: "seed:menu_item_restocked:dish_chicken_biryani:mansoura",
    status: "active",
    testData: true,
  });

  add("branch_orders", "branch_order_mansoura_001", {
    orderNumber: "BO-202605-001",
    branchIds: ["mansoura", "old_airport"],
    requestingBranchId: "mansoura",
    requestingBranchName: "Zayka Mansoura",
    centralKitchenId: "old_airport",
    centralKitchenName: "Zayka Old Airport",
    status: "fulfilled",
    items: [
      { ingredientId: "ing_tomato_local", ingredientName: "Tomato Local", quantity: 12, unit: "kg" },
      { ingredientId: "ing_chicken_boneless", ingredientName: "Chicken Boneless", quantity: 15, unit: "kg" },
    ],
    createdBy: "mohammed.manager@zayka.qa",
    createdAt: ts(dateAt(2, "09:00")),
    fulfilledAt: ts(dateAt(2, "14:15")),
    testData: true,
  });

  add("production_batches", "prod_chicken_biryani_base_001", {
    batchNumber: "PB-202605-001",
    branchIds: ["old_airport"],
    menuItemId: "menu_chicken_biryani",
    menuItemName: "Chicken Biryani",
    recipeId: "recipe_chicken_biryani",
    plannedQuantity: 40,
    completedQuantity: 38,
    unit: "portions",
    status: "completed",
    startedAt: ts(dateAt(1, "08:00")),
    completedAt: ts(dateAt(1, "10:15")),
    totalCost: money(recipeById.recipe_chicken_biryani.data.totalCost * 38),
    createdBy: "chef.rahul@zayka.qa",
    testData: true,
  });

  add("waste_entries", "waste_cucumber_001", {
    id: "waste_cucumber_001",
    branchIds: ["mansoura"],
    itemType: "ingredient",
    itemId: "ing_cucumber",
    itemName: "Cucumber",
    ingredientId: "ing_cucumber",
    ingredientName: "Cucumber",
    quantity: 1.8,
    qty: 1.8,
    unit: "kg",
    unitCost: 4.8,
    costPerUnit: 4.8,
    totalCost: money(1.8 * 4.8),
    estimatedLoss: money(1.8 * 4.8),
    actualDeducted: 1.8,
    inventoryDeducted: true,
    reason: "Trim waste and bruised pieces",
    reasonNote: "Trim waste and bruised pieces",
    notes: "Recorded during prep audit. Stock has already been deducted.",
    photoUrls: [],
    wasteDate: ts(dateAt(1, "16:20")),
    recordedBy: "chef.rahul@zayka.qa",
    createdAt: ts(dateAt(1, "16:20")),
    updatedAt: ts(dateAt(1, "16:20")),
    lastUpdated: ts(dateAt(1, "16:20")),
    testData: true,
  });

  add("stocktakes", "stocktake_old_airport_may_001", {
    id: "stocktake_old_airport_may_001",
    stocktakeNumber: "STK-202605-001",
    branchIds: ["old_airport"],
    status: "completed",
    countedBy: "aisha.manager@zayka.qa",
    startedAt: ts(dateAt(1, "22:00")),
    completedAt: ts(dateAt(1, "22:30")),
    countedAt: ts(dateAt(1, "22:30")),
    createdAt: ts(dateAt(1, "22:00")),
    totalItems: ingredients.length,
    varianceValue: money(-1.8 * 4.8),
    totalVarianceValue: money(-1.8 * 4.8),
    items: ingredients.slice(0, 10).map((ingredient) => ({
      id: ingredient.id,
      itemId: ingredient.id,
      ingredientId: ingredient.id,
      ingredientName: ingredient.data.name,
      itemName: ingredient.data.name,
      expectedQty: ingredient.data.branchStocks.old_airport,
      expectedQuantity: ingredient.data.branchStocks.old_airport,
      countedQty: ingredient.data.branchStocks.old_airport - (ingredient.id === "ing_cucumber" ? 1.8 : 0),
      countedQuantity: ingredient.data.branchStocks.old_airport - (ingredient.id === "ing_cucumber" ? 1.8 : 0),
      unit: ingredient.data.unit,
      varianceQty: ingredient.id === "ing_cucumber" ? -1.8 : 0,
      varianceQuantity: ingredient.id === "ing_cucumber" ? -1.8 : 0,
      unitCost: ingredient.data.costPerUnit,
      costPerUnit: ingredient.data.costPerUnit,
      varianceValue: money((ingredient.id === "ing_cucumber" ? -1.8 : 0) * ingredient.data.costPerUnit),
    })),
    varianceItems: ingredients.slice(0, 10).filter((ingredient) => ingredient.id === "ing_cucumber").map((ingredient) => ({
      ingredientId: ingredient.id,
      ingredientName: ingredient.data.name,
      expectedQuantity: ingredient.data.branchStocks.old_airport,
      countedQuantity: ingredient.data.branchStocks.old_airport - 1.8,
      varianceQuantity: -1.8,
      unit: ingredient.data.unit,
      varianceValue: money(-1.8 * ingredient.data.costPerUnit),
    })),
    updatedAt: ts(dateAt(1, "22:30")),
    testData: true,
  });

  add("coupons", "coupon_MAY10", {
    code: "MAY10",
    name: "May 10% Off",
    title: "May 10% Off",
    active: true,
    discountType: "percentage",
    type: "percentage",
    value: 10,
    minOrder: 40,
    valid_from: ts(dateAt(5, "00:00")),
    valid_until: ts(now.plus({ days: 25 })),
    branchIds,
    usageLimit: 500,
    usedCount: 18,
    createdAt: ts(dateAt(5, "09:00")),
    updatedAt: ts(now),
    testData: true,
  });
  add("coupons", "coupon_BIRYANI5", {
    code: "BIRYANI5",
    name: "Biryani QAR 5 Off",
    title: "Biryani QAR 5 Off",
    active: true,
    discountType: "fixed",
    type: "fixed",
    value: 5,
    minOrder: 25,
    valid_from: ts(dateAt(3, "00:00")),
    valid_until: ts(now.plus({ days: 15 })),
    branchIds,
    usageLimit: 300,
    usedCount: 27,
    createdAt: ts(dateAt(3, "09:00")),
    updatedAt: ts(now),
    testData: true,
  });
  add("promoSales", "promo_lunch_combo_may", {
    name: "Lunch Combo",
    title: "Lunch Combo",
    isActive: true,
    discountType: "fixed",
    value: 6,
    startDate: ts(dateAt(4, "00:00")),
    endDate: ts(now.plus({ days: 20 })),
    branchIds,
    menuItemIds: ["menu_chicken_biryani", "menu_karak_tea"],
    imageUrl: "",
    createdAt: ts(dateAt(4, "10:00")),
    updatedAt: ts(now),
    testData: true,
  });
  add("combos", "combo_family_biryani", {
    name: "Family Biryani Combo",
    title: "Family Biryani Combo",
    isActive: true,
    comboPrice: 129,
    originalPrice: 148,
    menuItems: [
      { menuItemId: "menu_chicken_biryani", quantity: 4 },
      { menuItemId: "menu_garlic_naan", quantity: 4 },
      { menuItemId: "menu_cucumber_raita", quantity: 2 },
      { menuItemId: "menu_karak_tea", quantity: 4 },
    ],
    branchIds,
    imageUrl: "",
    createdAt: ts(dateAt(4, "10:30")),
    updatedAt: ts(now),
    testData: true,
  });

  add("marketing_campaigns", "campaign_may_biryani_push", {
    name: "May Biryani Push",
    status: "completed",
    source: "customer_outreach",
    channels: ["whatsapp", "email"],
    recipientScope: "filtered",
    recipientCount: 4,
    sentCount: 7,
    skippedCount: 1,
    failedCount: 0,
    processedRecipientCount: 4,
    messageTemplate: "Hi {name}, enjoy 10% off Chicken Biryani at Zayka. Use MAY10 today.",
    offer: { id: "coupon_MAY10", type: "Coupon", name: "May 10% Off", code: "MAY10", shortDescription: "10% off" },
    branchIds,
    createdBy: "john@email.com",
    createdByEmail: "john@email.com",
    createdAt: ts(dateAt(1, "11:00")),
    updatedAt: ts(dateAt(1, "11:20")),
    completedAt: ts(dateAt(1, "11:20")),
    testData: true,
  });
  customers.slice(1, 5).forEach((customer, index) => {
    const recipientId = safeDocId(`phone_${customer[1]}`);
    addPath(`marketing_campaigns/campaign_may_biryani_push/recipients/${recipientId}`, {
      customerKey: `phone:${customer[1]}`,
      name: customer[0],
      phone: customer[1],
      email: customer[2],
      channels: { whatsapp: "sent", email: customer[2] ? "sent" : "skipped_no_contact" },
      message: `Hi ${customer[0].split(" ")[0]}, enjoy 10% off Chicken Biryani at Zayka. Use MAY10 today.`,
      orderCount: index + 2,
      totalSpend: 120 + index * 85,
      lastOrderAt: ts(dateAt(index, "20:10")),
      branchIds,
      couponCodes: index % 2 === 0 ? ["MAY10"] : [],
      marketingOptOut: false,
      status: "sent",
      createdAt: ts(dateAt(1, "11:00")),
      updatedAt: ts(dateAt(1, "11:20")),
      testData: true,
    });
  });

  for (const customer of customers.slice(1)) {
    const customerOrders = orders.filter((order) => order.data.customerEmail === customer[2]);
    const totalSpend = customerOrders.reduce((sum, order) => money(sum + order.totalAmount), 0);
    const customerBranchIds = [...new Set(customerOrders.flatMap((order) => order.data.branchIds || []))];
    const lastCustomerOrder = customerOrders
      .slice()
      .sort((a, b) => ((b.data.createdAt && b.data.createdAt.toMillis()) || 0) - ((a.data.createdAt && a.data.createdAt.toMillis()) || 0))[0];
    add("Users", customer[2], {
      id: customer[2],
      uid: customer[2],
      role: "customer",
      status: "active",
      isActive: true,
      name: customer[0],
      displayName: customer[0],
      email: customer[2],
      phone: customer[1],
      branchIds: customerBranchIds.length ? customerBranchIds : branchIds,
      source: "seed-script",
      totalSpent: totalSpend,
      totalSpend,
      lifetimeValue: totalSpend,
      orderCount: customerOrders.length,
      orderIds: customerOrders.map((order) => order.id),
      lastOrderAt: lastCustomerOrder ? lastCustomerOrder.data.createdAt : null,
      marketingOptOut: false,
      marketingConsent: true,
      whatsappOptIn: true,
      emailOptIn: Boolean(customer[2]),
      smsOptIn: true,
      couponCodes: customerOrders.some((order) => (order.data.discount || 0) > 0) ? ["MAY10"] : [],
      lastActivityAt: ts(now.minus({ hours: 3 })),
      createdAt: ts(dateAt(60, "12:00")),
      updatedAt: ts(now),
      lastUpdated: ts(now),
      testData: true,
    });
  }

  add("qr_tokens", "qr_token_mansoura_mn01", {
    branchIds: ["mansoura"],
    tableId: "MN01",
    tableName: "MN-1",
    token: "seed_mansoura_mn01",
    status: "active",
    generatedAt: ts(dateAt(0, "10:30")),
    expiresAt: ts(now.plus({ days: 30 })),
    createdBy: "john@email.com",
    testData: true,
  });
  add("qr_sessions", "qr_session_mansoura_mn01", {
    branchIds: ["mansoura"],
    tableId: "MN01",
    tableName: "MN-1",
    status: "open",
    guestName: "QR Guest",
    guestCount: 3,
    cart: { items: [], version: 1, updatedAt: ts(now) },
    orderIds: [],
    totalSpent: 0,
    openedAt: ts(dateAt(0, "18:30")),
    lastActivityAt: ts(dateAt(0, "18:42")),
    testData: true,
  });
  add("qr_service_requests", "qr_request_bill_mn01", {
    branchIds: ["mansoura"],
    tableId: "MN01",
    tableName: "MN-1",
    sessionId: "qr_session_mansoura_mn01",
    type: "request_bill",
    status: "open",
    message: "Guest requested bill from QR table.",
    createdAt: ts(dateAt(0, "18:55")),
    updatedAt: ts(dateAt(0, "18:55")),
    testData: true,
  });

  addPath("Branch/old_airport/reservations/res_oa_tonight_family", {
    tableId: "OA04",
    tableName: "OA-4",
    customerName: "Fatima Al Mansoori",
    customerPhone: "+97466007771",
    partySize: 6,
    dateTime: ts(dateAt(0, "20:00")),
    notes: "Family dinner, prefers corner table.",
    status: "upcoming",
    createdBy: "cashier.maryam@zayka.qa",
    createdAt: ts(dateAt(0, "11:15")),
    testData: true,
  });
  addPath("Branch/mansoura/reservations/res_mn_tomorrow_birthday", {
    tableId: "MN03",
    tableName: "MN-3",
    customerName: "Rohan Dsouza",
    customerPhone: "+97466007772",
    partySize: 8,
    dateTime: ts(dateAt(-1, "19:30")),
    notes: "Birthday dinner with cake service.",
    status: "upcoming",
    createdBy: "cashier.karim@zayka.qa",
    createdAt: ts(dateAt(0, "12:05")),
    testData: true,
  });
  addPath("Branch/mansoura/reservations/res_mn_yesterday_noshow", {
    tableId: "MN08",
    tableName: "MN-8",
    customerName: "Salman Tariq",
    customerPhone: "+97466007773",
    partySize: 4,
    dateTime: ts(dateAt(1, "20:30")),
    notes: "Seed no-show reservation for history filters.",
    status: "no_show",
    createdBy: "cashier.karim@zayka.qa",
    createdAt: ts(dateAt(2, "16:00")),
    noShowAt: ts(dateAt(1, "20:50")),
    testData: true,
  });

  const corporateEventDate = dateAt(-10, "13:00");
  const corporateBulkLines = [
    bulkLine("menu_chicken_biryani", 30, "Medium spice"),
    bulkLine("menu_butter_chicken", 20, "Separate gravy tubs"),
    bulkLine("menu_butter_naan", 60),
    bulkLine("menu_mango_lassi", 30),
    bulkLine("menu_umm_ali", 25),
  ];
  const corporateBulkBom = buildBulkBom(corporateBulkLines, corporateEventDate);
  addPath("Branch/old_airport/bulkOrders/bulk_oa_corporate_lunch_001", {
    branchIds: ["old_airport"],
    eventName: "Al Noor Staff Lunch",
    customerName: "Al Noor Trading",
    customerPhone: "+97466111104",
    partySize: 30,
    eventDate: ts(corporateEventDate),
    tableId: "",
    tableName: "",
    notes: "Deliver by 12:45 PM. Label vegetarian and non-vegetarian trays.",
    status: "confirmed",
    lineItems: corporateBulkLines,
    ingredientReservations: corporateBulkBom.ingredientReservations,
    procurementSchedule: corporateBulkBom.procurementSchedule,
    totalAmount: money(corporateBulkLines.reduce((sum, line) => sum + line.quantity * line.unitPrice, 0)),
    advanceDeposit: 500,
    createdBy: "aisha.manager@zayka.qa",
    createdAt: ts(dateAt(1, "14:20")),
    confirmedAt: ts(dateAt(1, "14:45")),
    testData: true,
  });

  const weddingEventDate = dateAt(-24, "20:00");
  const weddingBulkLines = [
    bulkLine("menu_mutton_biryani", 45),
    bulkLine("menu_chicken_tikka", 30),
    bulkLine("menu_garlic_naan", 80),
    bulkLine("menu_cucumber_raita", 35),
    bulkLine("menu_karak_tea", 50),
  ];
  const weddingBulkBom = buildBulkBom(weddingBulkLines, weddingEventDate);
  addPath("Branch/mansoura/bulkOrders/bulk_mn_wedding_dinner_001", {
    branchIds: ["mansoura"],
    eventName: "Private Wedding Dinner",
    customerName: "Noura Saleh",
    customerPhone: "+97466005678",
    partySize: 55,
    eventDate: ts(weddingEventDate),
    tableId: "",
    tableName: "",
    notes: "Future event with deferred perishable procurement.",
    status: "draft",
    lineItems: weddingBulkLines,
    ingredientReservations: weddingBulkBom.ingredientReservations,
    procurementSchedule: weddingBulkBom.procurementSchedule,
    totalAmount: money(weddingBulkLines.reduce((sum, line) => sum + line.quantity * line.unitPrice, 0)),
    advanceDeposit: 0,
    createdBy: "mohammed.manager@zayka.qa",
    createdAt: ts(dateAt(0, "16:30")),
    testData: true,
  });

  const payrollSummaries = attendanceStaff.map((person) => {
    const dailyRate = money(person.salary / 26);
    const presentDays = 8;
    const overtimeDays = 2;
    const grossBasePay = money(dailyRate * presentDays);
    const overtimePay = money((person.salary / 26 / 9) * 1.5 * 1.1);
    const housingAllowance = money(650 * (presentDays / 26));
    const transportAllowance = money(350 * (presentDays / 26));
    const netPay = money(grossBasePay + overtimePay + housingAllowance + transportAllowance);
    return {
      staffId: person.email,
      staffName: person.name,
      staffEmail: person.email,
      staffRole: person.role,
      monthlySalary: person.salary,
      hasSalaryWarning: false,
      presentDays,
      absentDays: 0,
      lateDays: 1,
      overtimeDays,
      partialDays: 0,
      rejectedDays: 0,
      regularizedDays: 0,
      approvedLeaveDays: 0,
      unpaidLeaveDays: 0,
      totalHoursWorked: 72,
      totalLateMinutes: 14,
      totalOvertimeMinutes: 70,
      totalEarlyLeaveMinutes: 0,
      dailyRate,
      hourlyRate: money(dailyRate / 9),
      grossBasePay,
      overtimePay,
      absentDeduction: 0,
      partialDeduction: 0,
      lateDeduction: 0,
      earlyLeaveDeduction: 0,
      totalDeductions: 0,
      netPay,
      housingAllowance,
      transportAllowance,
      monthlyHousingAllowance: 650,
      monthlyTransportAllowance: 350,
      allowanceProrationFactor: money(presentDays / 26),
      totalAllowancePay: money(housingAllowance + transportAllowance),
      totalGrossEarnings: money(grossBasePay + overtimePay + housingAllowance + transportAllowance),
      attendanceSnapshot: [],
      currency: "QAR",
      branchIds: person.branchIds,
      month: now.month,
      year: now.year,
      computedAt: ts(now),
    };
  });
  const totalNetPay = money(payrollSummaries.reduce((sum, s) => sum + s.netPay, 0));
  const totalGrossPay = money(payrollSummaries.reduce((sum, s) => sum + s.totalGrossEarnings, 0));
  add("payroll_runs", `payroll_${now.year}_${String(now.month).padStart(2, "0")}_all`, {
    month: now.month,
    year: now.year,
    branchIds,
    scopeKey: branchIds.join("::"),
    runBy: "john@email.com",
    runAt: ts(now),
    staffCount: payrollSummaries.length,
    totalNetPay,
    adjustedTotalNetPay: totalNetPay,
    totalGrossPay,
    totalDeductions: 0,
    summaries: payrollSummaries,
    status: "approved",
    configSnapshot: {
      working_days_per_month: 26,
      overtime_multiplier: 1.5,
      housing_allowance: 650,
      transport_allowance: 350,
      currency: "QAR",
    },
    configSnapshotsByBranch: {
      old_airport: { working_days_per_month: 26, overtime_multiplier: 1.5, housing_allowance: 700, transport_allowance: 350, currency: "QAR" },
      mansoura: { working_days_per_month: 26, overtime_multiplier: 1.4, housing_allowance: 600, transport_allowance: 350, currency: "QAR" },
    },
    linkedExpenseId: `payroll_payroll_${now.year}_${String(now.month).padStart(2, "0")}_all`,
    createdAt: ts(now),
    updatedAt: ts(now),
    testData: true,
  });

  add("expenses", `payroll_payroll_${now.year}_${String(now.month).padStart(2, "0")}_all`, expenseData({
    title: `Payroll Run - ${now.toFormat("LLLL yyyy")}`,
    category: "salaries",
    amount: totalNetPay,
    branchIds,
    date: now,
    vendorName: "Internal Payroll",
    tags: ["payroll", "system"],
    extra: {
      linkedPayrollRunId: `payroll_${now.year}_${String(now.month).padStart(2, "0")}_all`,
      isSystemGenerated: true,
      payrollMonth: now.month,
      payrollYear: now.year,
      baseAmount: totalNetPay,
    },
  }));

  add("settings", "expense_budgets_all", {
    rent: 35000,
    utilities: 5000,
    marketing: 3000,
    supplies: 25000,
    salaries: 45000,
    packaging: 2500,
    updatedAt: ts(now),
    testData: true,
  });

  const authUsers = [
    {
      email: "john@email.com",
      password,
      displayName: "John Mathew",
    },
  ];

  return { docs, authUsers };
}

function countByCollection(docs) {
  const counts = {};
  for (const doc of docs) {
    counts[doc.collection] = (counts[doc.collection] || 0) + 1;
  }
  return counts;
}

function validateSeedData(seed) {
  const requiredFieldsByCollection = {
    Branch: ["id", "branchIds", "name", "branchName", "email", "phone", "estimatedTime", "deliveryFee", "isOpen", "isActive", "isCentralKitchen", "address", "Tables", "timezone", "currency", "createdAt", "updatedAt"],
    staff: ["id", "name", "displayName", "email", "phone", "role", "salary", "baseSalary", "monthlySalary", "isActive", "status", "branchIds", "permissions", "staffType", "createdAt", "lastUpdated"],
    shifts: ["id", "staffId", "staffEmail", "staffName", "branchIds", "dayOfWeek", "startTime", "endTime", "isOff", "isActive"],
    attendance: ["id", "staffId", "staffEmail", "staffName", "branchIds", "date", "clockIn", "clockOut", "clockInTime", "clockOutTime", "status", "totalHoursWorked", "scheduleSnapshot"],
    leave_requests: ["staffId", "staffName", "branchIds", "leaveType", "status", "startDate", "endDate", "totalDays"],
    staff_compensation_history: ["staffId", "staffEmail", "staffName", "salary", "monthlySalary", "branchIds", "changedBy", "reason", "effective_at"],
    payroll_config: ["working_days_per_month", "overtime_multiplier", "currency", "housing_allowance", "transport_allowance"],
    payroll_config_history: ["working_days_per_month", "overtime_multiplier", "currency", "housing_allowance", "transport_allowance", "scope", "effective_at"],
    payroll_runs: ["month", "year", "branchIds", "staffCount", "totalNetPay", "summaries", "status", "configSnapshot"],
    ingredients: ["id", "ingredientId", "itemId", "branchIds", "name", "itemName", "category", "unit", "costPerUnit", "currentStock", "minThreshold", "branchStocks", "branchMinThresholds", "supplierIds", "supplierId", "supplierName", "isActive", "createdAt", "updatedAt"],
    suppliers: ["id", "supplierId", "name", "companyName", "supplierName", "contactPerson", "contactName", "phone", "email", "branchIds", "ingredientIds", "supplierCategories", "paymentTerms", "isActive", "status"],
    menu_categories: ["id", "categoryId", "name", "title", "branchIds", "sortOrder", "isActive", "visible"],
    menu_items: ["id", "menuItemId", "productId", "name", "price", "finalPrice", "categoryId", "categoryName", "branchIds", "recipeId", "recipeName", "dishCost", "costOfDish", "foodCostPercentage", "marginAmount", "isAvailable", "isActive", "preparationSteps", "outOfStockBranches"],
    recipes: ["id", "recipeId", "branchIds", "name", "ingredients", "totalCost", "costOfDish", "costPerServing", "instructions", "preparationSteps", "prepTimeMinutes", "servingSize", "linkedMenuItemId", "menuItemId", "isActive"],
    purchase_orders: ["id", "purchaseOrderId", "poNumber", "orderNumber", "supplierId", "supplierName", "status", "lineItems", "items", "totalAmount", "paymentStatus", "branchIds", "createdBy", "createdAt", "updatedAt"],
    expenses: ["title", "category", "amount", "status", "branchIds", "paymentHistory", "vendorName"],
    aggregators: ["id", "aggregatorId", "name", "displayName", "sourceKey", "commissionPercent", "commissionPerOrder", "riderRatePerDelivery", "riderMode", "branchRates", "allowedBranchIds", "branchIds", "isActive"],
    Orders: ["id", "orderId", "branchIds", "source", "orderType", "status", "items", "orderItems", "customer", "subtotal", "discount", "totalAmount", "grandTotal", "paymentStatus", "showPopupAlert", "createdAt", "updatedAt"],
    ingredient_usage_history: ["orderId", "branchIds", "totalFoodCost", "totalAmount", "items", "createdAt"],
    pos_registers: ["branchIds", "openedBy", "openingBalance", "openedAt", "totalOrders", "totalCashSales", "totalCardSales", "totalOnlineSales"],
    stock_movements: ["id", "branchIds", "ingredientId", "ingredientName", "itemId", "itemName", "movementType", "quantity", "unitCost", "totalCost", "createdAt"],
    stock_transfers: ["transferNumber", "sourceBranchId", "destinationBranchId", "status", "items", "totalCost", "branchIds"],
    branch_orders: ["orderNumber", "branchIds", "requestingBranchId", "centralKitchenId", "status", "items"],
    production_batches: ["batchNumber", "branchIds", "menuItemId", "recipeId", "plannedQuantity", "completedQuantity", "status", "totalCost"],
    waste_entries: ["id", "branchIds", "itemType", "itemId", "itemName", "ingredientId", "ingredientName", "quantity", "unitCost", "totalCost", "estimatedLoss", "reason", "reasonNote", "wasteDate", "photoUrls", "inventoryDeducted", "createdAt", "updatedAt"],
    stocktakes: ["id", "stocktakeNumber", "branchIds", "status", "totalItems", "varianceValue", "totalVarianceValue", "items", "varianceItems", "startedAt", "completedAt"],
    coupons: ["code", "active", "discountType", "value", "branchIds", "usageLimit", "usedCount"],
    promoSales: ["name", "isActive", "discountType", "value", "branchIds", "menuItemIds"],
    combos: ["name", "isActive", "comboPrice", "originalPrice", "menuItems", "branchIds"],
    marketing_campaigns: ["name", "status", "channels", "recipientScope", "recipientCount", "sentCount", "failedCount", "messageTemplate", "branchIds"],
    recipients: ["customerKey", "name", "phone", "channels", "message", "orderCount", "totalSpend", "branchIds", "status"],
    Users: ["id", "role", "status", "isActive", "name", "email", "phone", "branchIds", "totalSpent", "totalSpend", "orderCount", "orderIds", "lastOrderAt", "marketingOptOut", "whatsappOptIn", "emailOptIn", "smsOptIn"],
    reservations: ["tableId", "tableName", "customerName", "partySize", "dateTime", "status", "createdBy", "createdAt"],
    bulkOrders: ["branchIds", "eventName", "customerName", "partySize", "eventDate", "status", "lineItems", "ingredientReservations", "totalAmount", "advanceDeposit", "createdBy", "createdAt"],
    qr_tokens: ["branchIds", "tableId", "tableName", "token", "status"],
    qr_sessions: ["branchIds", "tableId", "tableName", "status", "cart", "orderIds"],
    qr_service_requests: ["branchIds", "tableId", "sessionId", "type", "status", "message"],
    app_notifications: ["branchIds", "type", "category", "severity", "title", "body", "entityType", "entityId", "routeKey", "targetRoles", "targetPermissions", "createdAt", "createdAtMs", "readBy", "dismissedBy", "dedupeKey"],
  };

  const seenPaths = new Set();
  const duplicatePaths = new Set();
  const missingDataPaths = [];
  const taxFieldPaths = [];
  const missingRequiredFields = [];
  const aggregatorOrderMissingFields = [];
  const recipeCostMismatches = [];
  const menuCostMismatches = [];
  const missingReferences = [];
  const missingNestedFields = [];
  const ingredientCosts = new Map(
    seed.docs
      .filter((doc) => doc.collection === "ingredients")
      .map((doc) => [doc.id, Number(doc.data.costPerUnit) || 0])
  );
  const ingredientIds = new Set(seed.docs.filter((doc) => doc.collection === "ingredients").map((doc) => doc.id));
  const recipeIds = new Set(seed.docs.filter((doc) => doc.collection === "recipes").map((doc) => doc.id));
  const categoryIds = new Set(seed.docs.filter((doc) => doc.collection === "menu_categories").map((doc) => doc.id));
  const supplierIds = new Set(seed.docs.filter((doc) => doc.collection === "suppliers").map((doc) => doc.id));
  const recipeCosts = new Map(
    seed.docs
      .filter((doc) => doc.collection === "recipes")
      .map((doc) => [doc.id, Number(doc.data.totalCost) || 0])
  );

  for (const doc of seed.docs) {
    if (seenPaths.has(doc.path)) duplicatePaths.add(doc.path);
    seenPaths.add(doc.path);

    if (!doc.data || typeof doc.data !== "object" || Array.isArray(doc.data)) {
      missingDataPaths.push(doc.path);
      continue;
    }

    if (Object.keys(doc.data).some((key) => /(^|[_-])(tax|vat|gst)([_-]|$)|^(tax|vat|gst)$/i.test(key))) {
      taxFieldPaths.push(doc.path);
    }

    const requiredFields = requiredFieldsByCollection[doc.collection] || [];
    const missingFields = requiredFields.filter((field) => !Object.prototype.hasOwnProperty.call(doc.data, field));
    if (missingFields.length) {
      missingRequiredFields.push(`${doc.path} (${missingFields.join(", ")})`);
    }

    if (doc.collection === "aggregators" && doc.id === "rafeeq") {
      assertRafeeqSeedIsQaOnly(doc.data);
    }

    if (doc.collection === "Orders" && doc.data.isAggregatorOrder === true) {
      const missingAggregatorFields = [
        "aggregatorSource",
        "aggregatorName",
        "aggregatorRiderMode",
        "usingAggregatorRider",
        "aggregatorCommissionPercent",
        "aggregatorCommissionAmount",
        "aggregatorDeductionAmount",
        "aggregatorNetReceivable",
        "showPopupAlert",
      ].filter((field) => !Object.prototype.hasOwnProperty.call(doc.data, field));
      if (missingAggregatorFields.length) {
        aggregatorOrderMissingFields.push(`${doc.path} (${missingAggregatorFields.join(", ")})`);
      }
    }

    if (doc.collection === "recipes") {
      const lines = Array.isArray(doc.data.ingredients) ? doc.data.ingredients : [];
      lines.forEach((line, index) => {
        const missingLineFields = ["ingredientId", "ingredientName", "name", "quantity", "qty", "unit", "costPerUnit", "lineCost"].filter(
          (field) => !Object.prototype.hasOwnProperty.call(line, field)
        );
        if (missingLineFields.length) {
          missingNestedFields.push(`${doc.path}.ingredients[${index}] (${missingLineFields.join(", ")})`);
        }
        if (!ingredientIds.has(line.ingredientId)) {
          missingReferences.push(`${doc.path}.ingredients[${index}] missing ingredient ${line.ingredientId}`);
        }
      });
      const expected = money(lines.reduce((total, line) => {
        const cost = ingredientCosts.get(line.ingredientId) || 0;
        return total + cost * (Number(line.quantity) || 0);
      }, 0));
      if (Math.abs(expected - (Number(doc.data.totalCost) || 0)) > 0.01) {
        recipeCostMismatches.push(`${doc.path} expected ${expected}, got ${doc.data.totalCost}`);
      }
      if (!Array.isArray(doc.data.preparationSteps) || doc.data.preparationSteps.length !== doc.data.instructions.length) {
        missingNestedFields.push(`${doc.path}.preparationSteps must match instructions`);
      }
    }

    if (doc.collection === "menu_items" && doc.data.recipeId) {
      const expected = recipeCosts.get(doc.data.recipeId);
      if (!recipeIds.has(doc.data.recipeId)) {
        missingReferences.push(`${doc.path} missing recipe ${doc.data.recipeId}`);
      }
      if (!categoryIds.has(doc.data.categoryId)) {
        missingReferences.push(`${doc.path} missing category ${doc.data.categoryId}`);
      }
      if (expected !== undefined && Math.abs(expected - (Number(doc.data.dishCost) || 0)) > 0.01) {
        menuCostMismatches.push(`${doc.path} dishCost expected ${expected}, got ${doc.data.dishCost}`);
      }
    }

    if (doc.collection === "ingredients") {
      for (const supplierId of doc.data.supplierIds || []) {
        if (!supplierIds.has(supplierId)) {
          missingReferences.push(`${doc.path} missing supplier ${supplierId}`);
        }
      }
    }

    if (doc.collection === "Orders") {
      const lines = Array.isArray(doc.data.items) ? doc.data.items : [];
      lines.forEach((line, index) => {
        const missingLineFields = ["menuItemId", "itemId", "name", "price", "unitPrice", "quantity", "qty", "total", "subtotal", "categoryName", "recipeId", "lineFoodCost"].filter(
          (field) => !Object.prototype.hasOwnProperty.call(line, field)
        );
        if (missingLineFields.length) {
          missingNestedFields.push(`${doc.path}.items[${index}] (${missingLineFields.join(", ")})`);
        }
      });
    }

    if (doc.collection === "purchase_orders") {
      const lines = Array.isArray(doc.data.lineItems) ? doc.data.lineItems : [];
      lines.forEach((line, index) => {
        const missingLineFields = ["ingredientId", "ingredientName", "itemName", "orderedQty", "quantity", "receivedQty", "receivedQuantity", "unit", "unitCost", "lineTotal"].filter(
          (field) => !Object.prototype.hasOwnProperty.call(line, field)
        );
        if (missingLineFields.length) {
          missingNestedFields.push(`${doc.path}.lineItems[${index}] (${missingLineFields.join(", ")})`);
        }
      });
    }
  }

  const errors = [];
  if (duplicatePaths.size) errors.push(`Duplicate document paths: ${Array.from(duplicatePaths).join(", ")}`);
  if (missingDataPaths.length) errors.push(`Missing document data: ${missingDataPaths.join(", ")}`);
  if (taxFieldPaths.length) errors.push(`Unexpected taxation fields: ${taxFieldPaths.join(", ")}`);
  if (missingRequiredFields.length) errors.push(`Missing required seed fields: ${missingRequiredFields.join("; ")}`);
  if (aggregatorOrderMissingFields.length) errors.push(`Aggregator order missing fields: ${aggregatorOrderMissingFields.join("; ")}`);
  if (recipeCostMismatches.length) errors.push(`Recipe cost mismatch: ${recipeCostMismatches.join("; ")}`);
  if (menuCostMismatches.length) errors.push(`Menu dish cost mismatch: ${menuCostMismatches.join("; ")}`);
  if (missingReferences.length) errors.push(`Missing seed references: ${missingReferences.join("; ")}`);
  if (missingNestedFields.length) errors.push(`Missing nested seed fields: ${missingNestedFields.join("; ")}`);

  if (errors.length) {
    throw new Error(`Seed data validation failed:\n- ${errors.join("\n- ")}`);
  }
}

async function deleteCollectionRecursive(collectionRef, stats) {
  const pageSize = 250;
  while (true) {
    const snap = await collectionRef.limit(pageSize).get();
    if (snap.empty) return;
    const writer = collectionRef.firestore.bulkWriter();
    for (const doc of snap.docs) {
      await deleteDocumentRecursive(doc.ref, writer, stats);
    }
    await writer.close();
    if (snap.size < pageSize) return;
  }
}

async function deleteDocumentRecursive(docRef, writer, stats) {
  const subCollections = await docRef.listCollections();
  for (const subCollection of subCollections) {
    await deleteCollectionRecursive(subCollection, stats);
  }
  writer.delete(docRef);
  stats.deleted += 1;
}

async function resolveCollectionsToReset(db, includeExistingRootCollections) {
  const collectionNames = new Set(COLLECTIONS_TO_RESET);
  if (includeExistingRootCollections) {
    const existingCollections = await db.listCollections();
    for (const collectionRef of existingCollections) {
      collectionNames.add(collectionRef.id);
    }
  }
  return Array.from(collectionNames).sort();
}

async function resetCollections(db, collectionNames) {
  const stats = { deleted: 0, collections: 0 };
  for (const collectionName of collectionNames) {
    process.stdout.write(`Resetting ${collectionName}... `);
    await deleteCollectionRecursive(db.collection(collectionName), stats);
    stats.collections += 1;
    process.stdout.write("done\n");
  }
  return stats;
}

async function writeSeedDocs(db, docs) {
  let batch = db.batch();
  let ops = 0;
  let written = 0;
  for (const item of docs) {
    batch.set(db.doc(item.path), item.data);
    ops += 1;
    written += 1;
    if (ops >= 450) {
      await batch.commit();
      batch = db.batch();
      ops = 0;
    }
  }
  if (ops > 0) await batch.commit();
  return written;
}

async function upsertAuthUsers(authUsers) {
  const results = [];
  for (const user of authUsers) {
    try {
      const existing = await admin.auth().getUserByEmail(user.email);
      await admin.auth().updateUser(existing.uid, {
        password: user.password,
        displayName: user.displayName,
        disabled: false,
        emailVerified: true,
      });
      results.push({ email: user.email, action: "updated" });
    } catch (error) {
      if (error.code !== "auth/user-not-found") throw error;
      await admin.auth().createUser({
        email: user.email,
        password: user.password,
        displayName: user.displayName,
        disabled: false,
        emailVerified: true,
      });
      results.push({ email: user.email, action: "created" });
    }
  }
  return results;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const credentialConfig = resolveFirebaseCredential(args);
  const projectId = String(args.project || credentialConfig.projectId || process.env.FIREBASE_PROJECT_ID || process.env.GCLOUD_PROJECT || process.env.GOOGLE_CLOUD_PROJECT || readDefaultProject()).trim();
  const password = String(args.password || process.env.SEED_JOHN_PASSWORD || DEFAULT_PASSWORD);
  const dryRun = args["dry-run"] === true;
  const seedOnly = args["seed-only"] === true;
  const skipAuth = args["skip-auth"] === true;
  const includeExistingRootCollections =
    args["all-root-collections"] === true || args["include-existing-root-collections"] === true;
  const expectedConfirmation = `WIPE_AND_SEED_${projectId}`;
  const confirmation = String(args["confirm-delete"] || "");
  const productionProjectIds = new Set(["mddprod-2954f"]);
  const allowProductionSeed =
    args["confirm-production"] === `I_UNDERSTAND_THIS_WIPES_${projectId}` ||
    process.env.ALLOW_PRODUCTION_SEED === `I_UNDERSTAND_THIS_WIPES_${projectId}`;
  const seed = buildSeedData(password);
  validateSeedData(seed);
  const counts = countByCollection(seed.docs);

  console.log("Realistic Zayka Firestore seed plan");
  console.log(`Project: ${projectId || "(not resolved)"}`);
  console.log(`Timezone: ${QATAR_ZONE}`);
  console.log(`Credential source: ${credentialConfig.source}`);
  console.log(`Known collections reset: ${seedOnly ? 0 : COLLECTIONS_TO_RESET.length}`);
  console.log(`Include every existing root collection: ${includeExistingRootCollections ? "yes" : "no"}`);
  console.log(`Documents to write: ${seed.docs.length}`);
  console.log(`Auth users to upsert: ${skipAuth ? 0 : seed.authUsers.length}`);
  console.table(counts);
  console.log(`Login user: john@email.com`);
  console.log(`Login password: ${password ? "(set, hidden)" : "(not set)"}`);

  if (dryRun) {
    console.log("Dry run only. No data was deleted or written.");
    return;
  }
  if (!projectId) {
    throw new Error("Project id is required. Pass --project=<firebase-project-id>.");
  }
  if (productionProjectIds.has(projectId) && !allowProductionSeed) {
    throw new Error(
      `Refusing to seed production project ${projectId}. Use --dry-run, or pass --confirm-production=I_UNDERSTAND_THIS_WIPES_${projectId} only for an intentional dummy-data reset.`
    );
  }
  if (!seedOnly && confirmation !== expectedConfirmation) {
    throw new Error(
      `Refusing to wipe Firestore. Re-run with --confirm-delete=${expectedConfirmation}`
    );
  }

  admin.initializeApp(credentialConfig.credential ? { projectId, credential: credentialConfig.credential } : { projectId });
  const db = admin.firestore();

  if (!seedOnly) {
    const collectionsToReset = await resolveCollectionsToReset(db, includeExistingRootCollections);
    const resetStats = await resetCollections(db, collectionsToReset);
    console.log(`Deleted ${resetStats.deleted} documents from ${resetStats.collections} collections.`);
  }

  const written = await writeSeedDocs(db, seed.docs);
  console.log(`Wrote ${written} Firestore documents.`);

  if (!skipAuth) {
    const authResults = await upsertAuthUsers(seed.authUsers);
    for (const result of authResults) {
      console.log(`Auth user ${result.email}: ${result.action}`);
    }
  }

  console.log("Seed completed successfully.");
}

main().catch((error) => {
  const args = parseArgs(process.argv.slice(2));
  const projectId = String(args.project || process.env.FIREBASE_PROJECT_ID || process.env.GCLOUD_PROJECT || process.env.GOOGLE_CLOUD_PROJECT || readDefaultProject()).trim();
  if (isCredentialError(error)) {
    printCredentialHelp(projectId);
  } else {
    console.error(error);
  }
  process.exitCode = 1;
});
