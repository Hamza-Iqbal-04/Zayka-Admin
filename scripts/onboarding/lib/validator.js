'use strict';

/**
 * Input Validator
 * Validates all provisioning inputs before any side effects occur.
 * Returns an array of error strings (empty = all good).
 */

const VALID_TIERS        = ['basic', 'intermediate', 'elite'];
// Firebase project IDs: 6-30 chars, lowercase letters, digits, hyphens.
// Must start with a letter, must not end with a hyphen.
const PROJECT_ID_REGEX   = /^[a-z][a-z0-9-]{4,28}[a-z0-9]$/;
const EMAIL_REGEX        = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const COUNTRY_REGEX      = /^[A-Z]{2}$/;
const CURRENCY_REGEX     = /^[A-Z]{3}$/;
const PHONE_REGEX        = /^\+?[0-9\s\-().]{7,25}$/;

function validateInputs(args) {
  const errors = [];

  // ── Required fields ───────────────────────────────────────────────────────
  if (!args.name || args.name.length < 2) {
    errors.push('--name is required and must be at least 2 characters');
  } else if (args.name.length > 100) {
    errors.push('--name must be 100 characters or fewer');
  }

  if (!args.projectId) {
    errors.push('--project-id is required');
  } else if (!PROJECT_ID_REGEX.test(args.projectId)) {
    errors.push(
      `--project-id "${args.projectId}" is invalid. ` +
      'Must be 6-30 chars, lowercase letters/digits/hyphens, start with a letter, not end with hyphen.'
    );
  }

  if (!args.adminEmail) {
    errors.push('--admin-email is required');
  } else if (!EMAIL_REGEX.test(args.adminEmail)) {
    errors.push(`--admin-email "${args.adminEmail}" is not a valid email address`);
  }

  if (!args.adminName || args.adminName.length < 2) {
    errors.push('--admin-name is required and must be at least 2 characters');
  } else if (args.adminName.length > 80) {
    errors.push('--admin-name must be 80 characters or fewer');
  }

  // ── Tier ─────────────────────────────────────────────────────────────────
  if (!VALID_TIERS.includes(args.tier)) {
    errors.push(`--tier must be one of: ${VALID_TIERS.join(', ')}. Got: "${args.tier}"`);
  }

  // ── Subscription days ─────────────────────────────────────────────────────
  if (!Number.isInteger(args.subscriptionDays) || args.subscriptionDays < 1) {
    errors.push('--subscription-days must be a positive integer');
  } else if (args.subscriptionDays > 3650) {
    errors.push('--subscription-days must be 3650 (10 years) or fewer');
  }

  // ── Optional but validated fields ─────────────────────────────────────────
  if (args.branchName && args.branchName.length > 100) {
    errors.push('--branch-name must be 100 characters or fewer');
  }

  if (args.adminPhone && !PHONE_REGEX.test(args.adminPhone)) {
    errors.push(`--admin-phone "${args.adminPhone}" does not look like a valid phone number`);
  }

  if (args.branchPhone && !PHONE_REGEX.test(args.branchPhone)) {
    errors.push(`--branch-phone "${args.branchPhone}" does not look like a valid phone number`);
  }

  if (args.branchCountry && !COUNTRY_REGEX.test(args.branchCountry)) {
    errors.push(`--branch-country must be a 2-letter ISO code (e.g. QA, AE, SA). Got: "${args.branchCountry}"`);
  }

  if (args.currency && !CURRENCY_REGEX.test(args.currency)) {
    errors.push(`--currency must be a 3-letter ISO code (e.g. QAR, AED, SAR). Got: "${args.currency}"`);
  }

  if (args.adminPassword && args.adminPassword.length < 8) {
    errors.push('--admin-password must be at least 8 characters');
  }

  // ── Environment variables ─────────────────────────────────────────────────
  if (!process.env.ZAYKA_DEV_ADMIN_UID) {
    errors.push(
      'ZAYKA_DEV_ADMIN_UID environment variable is not set. ' +
      'This must be your platform owner Firebase UID (e.g. Tp3cxXYKamM6RK3N3xuWtOLdN5L2).'
    );
  }

  if (!process.env.ZAYKA_REGISTRY_SA_KEY_PATH) {
    errors.push(
      'ZAYKA_REGISTRY_SA_KEY_PATH environment variable is not set. ' +
      'Set it to the path of your registry project service account JSON key.'
    );
  } else {
    const keyPath = process.env.ZAYKA_REGISTRY_SA_KEY_PATH;
    const fs = require('fs');
    if (!fs.existsSync(keyPath)) {
      errors.push(`ZAYKA_REGISTRY_SA_KEY_PATH points to a file that does not exist: ${keyPath}`);
    } else {
      try {
        const raw = JSON.parse(fs.readFileSync(keyPath, 'utf8'));
        if (!raw.project_id || !raw.private_key || !raw.client_email) {
          errors.push('ZAYKA_REGISTRY_SA_KEY_PATH does not point to a valid service account JSON');
        }
      } catch (e) {
        errors.push(`Could not parse service account key at ${keyPath}: ${e.message}`);
      }
    }
  }

  if (!process.env.ZAYKA_REGISTRY_PROJECT_ID) {
    errors.push('ZAYKA_REGISTRY_PROJECT_ID environment variable is not set');
  }

  // ── reCAPTCHA key (optional) ──────────────────────────────────────────────
  if (args.recaptchaKey !== null && args.recaptchaKey !== undefined) {
    const key = String(args.recaptchaKey).trim();
    if (key.length < 10) {
      errors.push('--recaptcha-key looks too short to be a valid reCAPTCHA v3 site key (must be at least 10 characters)');
    } else if (key.length > 512) {
      errors.push('--recaptcha-key is too long (must be 512 characters or fewer)');
    }
  }

  return errors;
}

module.exports = { validateInputs, VALID_TIERS };
