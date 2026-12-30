'use strict';

const axios = require('axios');
const nodemailer = require('nodemailer');
const { defineSecret } = require('firebase-functions/params');

const SMTP_USER_SECRET = defineSecret('SMTP_USER');
const SMTP_APP_PASSWORD_SECRET = defineSecret('SMTP_APP_PASSWORD');

const ALLOWED_ATTACHMENT_HOSTS = new Set([
  'firebasestorage.googleapis.com',
  'storage.googleapis.com',
]);

function cleanHeaderValue(raw, maxLen = 180) {
  return String(raw || '')
    .replace(/[\r\n]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, maxLen);
}

function isValidEmailAddress(value) {
  const clean = cleanHeaderValue(value, 260);
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(clean);
}

function normalizeRecipientList(rawTo) {
  const items = Array.isArray(rawTo)
    ? rawTo
    : typeof rawTo === 'string'
      ? rawTo.split(',')
      : [];
  const valid = [];
  for (const item of items) {
    const clean = cleanHeaderValue(item, 260).toLowerCase();
    if (isValidEmailAddress(clean) && !valid.includes(clean)) {
      valid.push(clean);
    }
  }
  return valid;
}

function isAllowedAttachmentUrl(rawUrl) {
  try {
    const parsed = new URL(String(rawUrl || '').trim());
    if (parsed.protocol !== 'https:') return false;
    return ALLOWED_ATTACHMENT_HOSTS.has(parsed.hostname.toLowerCase());
  } catch (_) {
    return false;
  }
}

function formatFromAddress({ senderEmail, brandOrBranchName }) {
  const cleanEmail = cleanHeaderValue(senderEmail, 260);
  const cleanLabel = cleanHeaderValue(brandOrBranchName, 100)
    .replace(/["<>]/g, '')
    .trim();
  if (!cleanLabel) return cleanEmail;
  if (cleanLabel.toLowerCase().includes('qore')) {
    return `"${cleanLabel}" <${cleanEmail}>`;
  }
  return `"${cleanLabel} via Qore ERP" <${cleanEmail}>`;
}

function extractSenderLabelFromDoc(mailData = {}, branchDocData = null) {
  const direct = cleanHeaderValue(
    mailData.fromName ||
      mailData.message?.fromName ||
      mailData.senderName ||
      mailData.branchDisplayName ||
      '',
    100
  );
  if (direct) return direct;

  if (branchDocData && typeof branchDocData === 'object') {
    const brand = cleanHeaderValue(
      branchDocData.brand ||
        branchDocData.businessName ||
        branchDocData.restaurantName ||
        '',
      60
    );
    const branchName = cleanHeaderValue(
      branchDocData.name || branchDocData.branchName || '',
      60
    );
    if (brand && branchName && !branchName.toLowerCase().includes(brand.toLowerCase())) {
      return `${brand} ${branchName}`;
    }
    if (branchName) return branchName;
    if (brand) return brand;
  }

  const fromMailBranch = cleanHeaderValue(mailData.branchName || '', 80);
  if (fromMailBranch) return fromMailBranch;

  return 'Qore ERP';
}

function extractBranchIdFromMailDoc(mailData = {}) {
  const direct = cleanHeaderValue(mailData.branchId || '', 120);
  if (direct) return direct;
  if (Array.isArray(mailData.branchIds)) {
    for (const id of mailData.branchIds) {
      const clean = cleanHeaderValue(id, 120);
      if (clean) return clean;
    }
  }
  return '';
}

function extractReplyTo(mailData = {}) {
  const candidates = [
    mailData.replyTo,
    mailData.message?.replyTo,
    mailData.requestedByEmail,
  ];
  for (const c of candidates) {
    const clean = cleanHeaderValue(c, 260).toLowerCase();
    if (isValidEmailAddress(clean)) return clean;
  }
  return null;
}

async function resolveAttachments(rawAttachments = [], fetchFn = axios.get) {
  if (!Array.isArray(rawAttachments) || rawAttachments.length === 0) return [];
  const results = [];
  for (const att of rawAttachments.slice(0, 5)) {
    if (!att || typeof att !== 'object') continue;
    const filename = cleanHeaderValue(att.filename || 'attachment.pdf', 120);
    const contentType = cleanHeaderValue(att.contentType || 'application/pdf', 100);
    const url = String(att.path || att.url || '').trim();
    if (!url || !isAllowedAttachmentUrl(url)) continue;
    const resp = await fetchFn(url, {
      responseType: 'arraybuffer',
      timeout: 15000,
      maxContentLength: 10 * 1024 * 1024,
    });
    results.push({
      filename,
      contentType,
      content: Buffer.from(resp.data),
    });
  }
  return results;
}

function buildTransporter({ user, pass, host, port }) {
  const resolvedHost = cleanHeaderValue(host || process.env.SMTP_HOST || 'smtp.gmail.com', 120);
  const resolvedPort = Number(port || process.env.SMTP_PORT || 465) || 465;
  const cleanUser = String(user || '').trim();
  const cleanPass = String(pass || '').replace(/\s+/g, '');
  return nodemailer.createTransport({
    host: resolvedHost,
    port: resolvedPort,
    secure: resolvedPort === 465,
    auth: {
      user: cleanUser,
      pass: cleanPass,
    },
  });
}

function registerMailDispatcherFunctions(exportsTarget, deps) {
  const { onDocumentCreated, FIRESTORE_TRIGGER_REGION, db, FieldValue, logger } = deps;

  exportsTarget.processMailQueue = onDocumentCreated(
    {
      document: 'mail/{docId}',
      region: FIRESTORE_TRIGGER_REGION,
      memory: '512MiB',
      timeoutSeconds: 60,
      maxInstances: 5,
      secrets: [SMTP_USER_SECRET, SMTP_APP_PASSWORD_SECRET],
    },
    async (event) => {
      const snap = event.data;
      if (!snap) return;
      const docRef = snap.ref;
      const data = snap.data() || {};

      // Idempotency guard: never double-send an already processed document.
      const prevState = String(data.delivery?.state || '').toUpperCase();
      if (prevState === 'SUCCESS' || prevState === 'PROCESSING') {
        logger.log(`[MailQueue] Skipping ${snap.id} (state=${prevState})`);
        return;
      }

      const recipients = normalizeRecipientList(data.to);
      const message = data.message && typeof data.message === 'object' ? data.message : {};
      const subject = cleanHeaderValue(message.subject || data.subject || '', 240);
      const html = typeof message.html === 'string' ? message.html : '';
      const text = typeof message.text === 'string' ? message.text : '';

      if (!recipients.length || !subject || (!html && !text)) {
        await docRef.set(
          {
            delivery: {
              state: 'ERROR',
              error: 'Missing valid recipient, subject, or message body.',
              updatedAt: FieldValue.serverTimestamp(),
            },
          },
          { merge: true }
        );
        return;
      }

      const smtpUser = SMTP_USER_SECRET.value().trim();
      const smtpPass = SMTP_APP_PASSWORD_SECRET.value().replace(/\s+/g, '');
      if (!smtpUser || !smtpPass) {
        await docRef.set(
          {
            delivery: {
              state: 'ERROR',
              error: 'SMTP credentials (SMTP_USER / SMTP_APP_PASSWORD) are not configured.',
              updatedAt: FieldValue.serverTimestamp(),
            },
          },
          { merge: true }
        );
        return;
      }

      await docRef.set(
        {
          delivery: {
            state: 'PROCESSING',
            attempts: FieldValue.increment(1),
            startTime: FieldValue.serverTimestamp(),
          },
        },
        { merge: true }
      );

      try {
        // Optional branch lookup so From displays e.g. "Chowking Al Mansoura via Qore ERP".
        let branchDocData = null;
        const branchId = extractBranchIdFromMailDoc(data);
        if (branchId && !data.fromName && !message.fromName) {
          try {
            const bSnap = await db.collection('Branch').doc(branchId).get();
            if (bSnap.exists) branchDocData = bSnap.data() || null;
          } catch (_) {}
        }

        const senderLabel = extractSenderLabelFromDoc(data, branchDocData);
        const from = formatFromAddress({
          senderEmail: smtpUser,
          brandOrBranchName: senderLabel,
        });
        const replyTo = extractReplyTo(data);
        const attachments = await resolveAttachments(message.attachments);

        const transporter = buildTransporter({ user: smtpUser, pass: smtpPass });
        const info = await transporter.sendMail({
          from,
          to: recipients.join(', '),
          ...(replyTo ? { replyTo } : {}),
          subject,
          ...(text ? { text } : {}),
          ...(html ? { html } : {}),
          ...(attachments.length ? { attachments } : {}),
        });

        await docRef.set(
          {
            delivery: {
              state: 'SUCCESS',
              endTime: FieldValue.serverTimestamp(),
              messageId: info.messageId || null,
              accepted: Array.isArray(info.accepted) ? info.accepted : recipients,
              from,
              ...(replyTo ? { replyTo } : {}),
              attachmentCount: attachments.length,
            },
          },
          { merge: true }
        );
        logger.log(`[MailQueue] Sent ${snap.id} to ${recipients.join(', ')} (${attachments.length} attachment(s))`);
      } catch (err) {
        const errMsg = cleanHeaderValue(err?.message || String(err), 300);
        logger.error(`[MailQueue] Failed to send ${snap.id}:`, errMsg);
        await docRef.set(
          {
            delivery: {
              state: 'ERROR',
              endTime: FieldValue.serverTimestamp(),
              error: errMsg,
            },
          },
          { merge: true }
        );
      }
    }
  );
}

module.exports = {
  cleanHeaderValue,
  isValidEmailAddress,
  normalizeRecipientList,
  isAllowedAttachmentUrl,
  formatFromAddress,
  extractSenderLabelFromDoc,
  extractBranchIdFromMailDoc,
  extractReplyTo,
  resolveAttachments,
  registerMailDispatcherFunctions,
};
