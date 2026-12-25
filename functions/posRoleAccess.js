'use strict';

const POS_ROLE_ALIASES = new Set([
  'cashier',
  'pos_user',
  'pos_operator',
  'pos_cashier',
  'pos_staff',
  'cashier_staff',
  'counter',
  'counter_staff',
  'pos',
]);

const KITCHEN_ROLE_ALIASES = new Set([
  'chef',
  'kitchen',
  'kitchen_staff',
  'kitchenstaff',
  'cook',
  'kds',
  'kds_staff',
  'kds_user',
  'head_chef',
  'sous_chef',
  'line_cook',
]);

const SUPER_ADMIN_ROLES = new Set([
  'super_admin',
  'superadmin',
  'dev_admin',
  'devadmin',
  'developer',
  'developer_admin',
  'master',
  'owner',
  'admin',
]);

function normalizeRoleKey(value) {
  return String(value || '')
    .trim()
    .toLowerCase()
    .replace(/[\s-]+/g, '_');
}

function isPosRole(value) {
  return POS_ROLE_ALIASES.has(normalizeRoleKey(value));
}

function isKitchenRole(value) {
  return KITCHEN_ROLE_ALIASES.has(normalizeRoleKey(value));
}

function hasPosPermission(permissions) {
  const source = permissions && typeof permissions === 'object'
    ? (permissions.permissions && typeof permissions.permissions === 'object'
      ? permissions.permissions
      : permissions)
    : {};
  return ['canManagePOS', 'canAccessPOS', 'canUsePOS', 'pos', 'cashier', 'sales'].some((key) => source[key] === true);
}

function hasPermission(permissions, keys) {
  const source = permissions && typeof permissions === 'object'
    ? (permissions.permissions && typeof permissions.permissions === 'object'
      ? permissions.permissions
      : permissions)
    : {};
  return keys.some((key) => source[key] === true);
}

function isActiveStaff(staffData = {}) {
  const explicitActive = staffData.isActive;
  if (explicitActive !== undefined && explicitActive !== null && explicitActive !== true) {
    return false;
  }
  return String(staffData.status || 'active').trim().toLowerCase() !== 'inactive';
}

function staffBranchIds(staffData = {}) {
  const values = [];
  for (const field of ['branchIds', 'assignedBranchIds', 'branchId']) {
    const raw = staffData[field];
    if (Array.isArray(raw)) values.push(...raw);
    else if (raw !== undefined && raw !== null) values.push(raw);
  }
  return [...new Set(values
    .map((value) => String(value ?? '').trim())
    .filter(Boolean))];
}

function canManagePosOrderDelivery(staffData = {}) {
  if (!isActiveStaff(staffData)) return false;
  const role = normalizeRoleKey(staffData.role || staffData.roleNormalized || staffData.staffType);
  if (SUPER_ADMIN_ROLES.has(role) || [
    'branch_admin', 'branchadmin', 'branch_manager', 'branchmanager', 'manager',
  ].includes(role) || isPosRole(role) || isKitchenRole(role)) {
    return true;
  }
  return hasPermission(staffData.permissions, [
    'canManageOrders', 'canViewOrders', 'orders', 'order',
    'canManagePOS', 'canAccessPOS', 'canUsePOS', 'pos', 'cashier', 'sales',
    'canViewKitchenDisplay', 'canManageKDS', 'canManageKitchenDisplay', 'canAccessKDS', 'kds', 'kitchen', 'kitchenDisplay',
  ]);
}

function hasAssignedBranchAccess(staffData = {}, targetBranchIds = []) {
  const role = normalizeRoleKey(staffData.role || staffData.roleNormalized || staffData.staffType);
  if (SUPER_ADMIN_ROLES.has(role)) return true;
  const targets = new Set(targetBranchIds
    .map((value) => String(value ?? '').trim())
    .filter(Boolean));
  if (!targets.size) return false;
  const assigned = staffBranchIds(staffData);
  if (assigned.some((value) => ['*', 'all'].includes(value.toLowerCase()))) return true;
  return assigned.some((value) => targets.has(value));
}

module.exports = {
  isPosRole,
  isKitchenRole,
  hasPosPermission,
  staffBranchIds,
  isActiveStaff,
  canManagePosOrderDelivery,
  hasAssignedBranchAccess,
};
