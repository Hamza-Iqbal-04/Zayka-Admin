'use strict';

/**
 * Feature Presets
 * ===============
 * Mirrors AppFeatureService._buildBasicPreset / _buildIntermediatePreset /
 * _buildAllEnabledMap from lib/services/core/app_feature_service.dart.
 *
 * IMPORTANT: Keep this in sync with the Dart source of truth.
 * Any time a new feature module or sub-feature is added to featureModules
 * in Dart, it MUST be reflected here.
 */

// ─── Industry Overrides ─────────────────────────────────────────────────────
const INDUSTRY_OVERRIDES = {
  grocery: {
    supply_chain: { enabled: false, purchase_orders: false, suppliers: false, ingredients: false, recipes: false },
    settings: { aggregator_settings: false, ingredients_recipes: false }
  },
  electronics: {
    supply_chain: { enabled: false, purchase_orders: false, suppliers: false, ingredients: false, recipes: false },
    settings: { aggregator_settings: false, ingredients_recipes: false }
  },
  toy_shop: {
    supply_chain: { enabled: false, purchase_orders: false, suppliers: false, ingredients: false, recipes: false },
    settings: { aggregator_settings: false, ingredients_recipes: false }
  },
  retail: {
    supply_chain: { enabled: false, purchase_orders: false, suppliers: false, ingredients: false, recipes: false },
    settings: { aggregator_settings: false, ingredients_recipes: false }
  }
};

// ─── Module & sub-feature registry ──────────────────────────────────────────
const FEATURE_MODULES = [
  {
    key: 'pos',
    subFeatures: ['qr_ordering','floor_management','table_reservations','kitchen_display',
                  'bulk_orders','delivery_orders','split_billing','cash_register'],
  },
  {
    key: 'orders',
    subFeatures: ['order_history','manual_assignment'],
  },
  {
    key: 'delivery',
    subFeatures: ['riders','manual_assignment','sendit_integration'],
  },
  {
    key: 'inventory',
    subFeatures: ['stock_management','waste_tracking','stocktake','central_kitchen',
                  'actual_vs_theoretical','global_stock_visibility'],
  },
  {
    key: 'supply_chain',
    subFeatures: ['purchase_orders','suppliers','ingredients','recipes'],
  },
  {
    key: 'finance',
    subFeatures: ['expenses','payroll','wallet'],
  },
  {
    key: 'promotions',
    subFeatures: ['coupons','combo_meals','promo_sales','customer_outreach'],
  },
  {
    key: 'reports',
    subFeatures: ['sales_report','finance_report','operations_report'],
  },
  {
    key: 'human_resources',
    subFeatures: ['staff_management','attendance','leave_management'],
  },
  {
    key: 'settings',
    subFeatures: ['aggregator_settings','theme_settings','timing_management',
                  'branch_management','menu_management','table_management','ingredients_recipes'],
  },
  {
    key: 'ai',
    subFeatures: ['ask_qore','ai_insights','ai_reorder','ai_trending'],
  },
];

// ─── Helpers ─────────────────────────────────────────────────────────────────

function buildAllEnabledMap() {
  const map = {};
  for (const module of FEATURE_MODULES) {
    map[module.key] = { enabled: true };
    for (const sub of module.subFeatures) {
      map[module.key][sub] = true;
    }
  }
  return map;
}

function setModule(map, moduleKey, enabled) {
  const mod = FEATURE_MODULES.find(m => m.key === moduleKey);
  if (!mod) throw new Error(`Unknown feature module: ${moduleKey}`);
  map[moduleKey] = { enabled };
  for (const sub of mod.subFeatures) {
    map[moduleKey][sub] = enabled;
  }
}

function patchModule(map, moduleKey, patches) {
  if (!map[moduleKey]) map[moduleKey] = { enabled: true };
  Object.assign(map[moduleKey], patches);
}

// ─── Preset builders (mirrors Dart exactly) ───────────────────────────────────

function buildBasicPreset() {
  const map = buildAllEnabledMap();

  patchModule(map, 'inventory', {
    enabled: true,
    stock_management: true,
    waste_tracking: false,
    stocktake: false,
    central_kitchen: false,
    actual_vs_theoretical: false,
    global_stock_visibility: false,
  });
  setModule(map, 'supply_chain', false);
  setModule(map, 'promotions',   false);
  setModule(map, 'ai',           false);
  patchModule(map, 'pos', {
    qr_ordering: false,
    floor_management: false,
    table_reservations: false,
    bulk_orders: false,
    split_billing: false,
    kitchen_display: true,
    delivery_orders: true,
    cash_register: true,
  });
  patchModule(map, 'orders',   { manual_assignment: false });
  patchModule(map, 'delivery', {
    riders: true,
    manual_assignment: false,
    sendit_integration: true,
  });
  patchModule(map, 'finance',  { payroll: false, wallet: false });
  patchModule(map, 'reports',  { finance_report: false, operations_report: false });
  patchModule(map, 'human_resources', { attendance: false, leave_management: false });
  patchModule(map, 'settings', {
    aggregator_settings: true,
    theme_settings: false,
    ingredients_recipes: false,
  });
  return map;
}

function buildIntermediatePreset() {
  const map = buildAllEnabledMap();
  patchModule(map, 'pos',          { floor_management: false });
  patchModule(map, 'inventory',    { central_kitchen: false });
  patchModule(map, 'supply_chain', { ingredients: false, recipes: false });
  patchModule(map, 'promotions',   { promo_sales: false, customer_outreach: false });
  patchModule(map, 'reports',      { operations_report: false });
  patchModule(map, 'ai',           { ai_insights: false, ai_reorder: false, ai_trending: false });
  return map;
}

// ─── Public exports ───────────────────────────────────────────────────────────

const TIER_PRESETS = {
  basic:        buildBasicPreset(),
  intermediate: buildIntermediatePreset(),
  elite:        buildAllEnabledMap(),
};

/**
 * Returns a fully normalised feature map for the given tier name.
 * Throws if tier is unknown.
 */
function getPreset(tier) {
  const normalised = (tier || '').trim().toLowerCase();
  if (!TIER_PRESETS[normalised]) {
    throw new Error(`Unknown tier "${tier}". Must be: ${Object.keys(TIER_PRESETS).join(', ')}`);
  }
  // Deep-copy so callers cannot mutate the source
  return JSON.parse(JSON.stringify(TIER_PRESETS[normalised]));
}

/**
 * Validates that a feature map contains all required modules and sub-features.
 * Returns array of error strings.
 */
function validatePreset(map) {
  const errors = [];
  for (const mod of FEATURE_MODULES) {
    if (typeof map[mod.key] !== 'object' || map[mod.key] === null) {
      errors.push(`Module "${mod.key}" is missing`);
      continue;
    }
    if (typeof map[mod.key].enabled !== 'boolean') {
      errors.push(`Module "${mod.key}.enabled" must be boolean`);
    }
    for (const sub of mod.subFeatures) {
      if (typeof map[mod.key][sub] !== 'boolean') {
        errors.push(`Sub-feature "${mod.key}.${sub}" must be boolean`);
      }
    }
  }
  return errors;
}

/**
 * Applies industry-specific feature patches to a preset feature map.
 * This is only applicable for the 'basic' tier.
 */
function applyIndustryOverrides(featureMap, tier, industry) {
  if (tier !== 'basic' || !industry || industry === 'food') return featureMap;
  
  const overrides = INDUSTRY_OVERRIDES[industry] || {};
  for (const [moduleKey, patches] of Object.entries(overrides)) {
    if (!featureMap[moduleKey]) featureMap[moduleKey] = {};
    Object.assign(featureMap[moduleKey], patches);
  }
  return featureMap;
}

module.exports = { TIER_PRESETS, FEATURE_MODULES, getPreset, validatePreset, buildAllEnabledMap, applyIndustryOverrides };
