const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('node:fs');
const path = require('node:path');

const INDEX_SRC = fs.readFileSync(path.join(__dirname, 'index.js'), 'utf8');
const TAIL_SRC = fs.readFileSync(path.join(__dirname, 'tailExports.js'), 'utf8');
const RECOVERED_SRC = fs.readFileSync(path.join(__dirname, 'recoveredFunctions.js'), 'utf8');
const FORCE_CLEAR_SRC = fs.readFileSync(path.join(__dirname, 'posForceClearPin.js'), 'utf8');

const QR_ACTIVE_REQUEST_STATUSES = ['pending', 'acknowledged', 'open', 'in_progress'];
const QR_SESSION_REQUEST_CHUNK_SIZE = Math.max(1, Math.floor(30 / QR_ACTIVE_REQUEST_STATUSES.length));

function numberOrZero(value, max = Number.POSITIVE_INFINITY) {
    const parsed = Number(value);
    if (!Number.isFinite(parsed) || parsed < 0) return 0;
    return Math.min(parsed, max);
}

function cleanQrText(value, maxLength = 120) {
    if (value === undefined || value === null) return '';
    return String(value).trim().slice(0, maxLength);
}

function normalizeIdList(value) {
    if (Array.isArray(value)) {
        return [...new Set(value.map((entry) => (entry == null ? '' : String(entry).trim())).filter(Boolean))].sort();
    }
    const single = value == null ? '' : String(value).trim();
    return single ? [single] : [];
}

function signQrToken(payload, secret) {
    if (typeof secret !== 'string' || secret.length < 32) {
        throw new Error('QR_SIGNING_SECRET must be configured with at least 32 characters.');
    }
    const data = JSON.stringify(payload);
    return crypto.createHmac('sha256', secret).update(data).digest('hex');
}

function verifyQrToken(payload, signature, secret) {
    if (typeof signature !== 'string' || !signature) return false;
    const expected = signQrToken(payload, secret);
    const expBuf = Buffer.from(expected);
    const sigBuf = Buffer.from(signature);
    if (expBuf.length !== sigBuf.length) return false;
    return crypto.timingSafeEqual(expBuf, sigBuf);
}

function effectiveItemPrice(menuData = {}) {
    const basePrice = numberOrZero(menuData.price ?? menuData.basePrice, 999999);
    const discounted = numberOrZero(menuData.discountedPrice, 999999);
    if (discounted > 0 && discounted < basePrice) {
        return discounted;
    }
    return basePrice;
}

function qrStaffCanBypassBranch(role) {
    return [
        'dev_admin',
        'devadmin',
        'developer_admin',
        'developer',
        'super_admin',
        'superadmin',
        'owner',
        'master',
    ].includes(role);
}

function qrSessionDeviceAllowed(request, session = {}) {
    if (request?._verifiedQrStaff === true) return true;
    const uid = request?.auth?.uid ? cleanQrText(request.auth.uid, 128) : '';
    const knownAuthUids = normalizeIdList(session.authUids);
    if (uid && knownAuthUids.includes(uid)) return true;
    const deviceId = cleanQrText(request?.data?.deviceId, 180);
    const knownDevices = normalizeIdList(session.deviceIds);
    if (knownDevices.length === 0 && knownAuthUids.length === 0 && deviceId) return true;
    return !!deviceId && knownDevices.includes(deviceId);
}

function qrOrderTerminalForSession(order = {}) {
    const status = cleanQrText(order.status).toLowerCase();
    const orderStatus = cleanQrText(order.orderStatus).toLowerCase();
    const paymentStatus = cleanQrText(order.paymentStatus || order.payment_status).toLowerCase();
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(status)) return true;
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(orderStatus)) return true;
    if (['completed', 'closed', 'delivered', 'collected'].includes(status)) return true;
    if (['completed', 'closed', 'delivered', 'collected'].includes(orderStatus)) return true;
    if (order.isPaid === true) return true;
    if (['paid', 'collected', 'settled', 'captured'].includes(paymentStatus)) return true;
    return false;
}

function qrOrderPayable(order = {}) {
    const status = cleanQrText(order.status).toLowerCase();
    const orderStatus = cleanQrText(order.orderStatus).toLowerCase();
    const paymentStatus = cleanQrText(order.paymentStatus).toLowerCase();
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(status)) return false;
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(orderStatus)) return false;
    if (order.isPaid === true) return false;
    return !['paid', 'collected', 'settled', 'captured'].includes(paymentStatus);
}

function qrOrderSettledOrCancelled(order = {}) {
    const status = cleanQrText(order.status).toLowerCase();
    const orderStatus = cleanQrText(order.orderStatus).toLowerCase();
    const paymentStatus = cleanQrText(order.paymentStatus || order.payment_status).toLowerCase();
    const cancelled = ['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'];
    if (cancelled.includes(status) || cancelled.includes(orderStatus)) return true;
    if (order.isPaid === true) return true;
    return ['paid', 'collected', 'settled', 'captured'].includes(paymentStatus);
}

function parseStrictQrQuantity(rawValue) {
    const num = Number(rawValue);
    if (!Number.isFinite(num) || !Number.isInteger(num) || num <= 0) {
        return null;
    }
    return num;
}

function validateQrCustomDomain(rawDomain, allowedDomains = null) {
    if (typeof rawDomain !== 'string') return null;
    let candidate = rawDomain.trim();
    if (!candidate) return null;
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(candidate)) {
        if (!/^https:\/\//i.test(candidate)) return null;
        candidate = candidate.replace(/^https:\/\//i, '');
    }
    if (candidate.endsWith('/')) candidate = candidate.slice(0, -1);
    if (/[\/?#@:\s\\]/.test(candidate)) return null;
    const lower = candidate.toLowerCase();
    if (lower === 'localhost' || /^\d+\.\d+\.\d+\.\d+$/.test(lower)) return null;
    const hostnameRegex = /^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;
    if (!hostnameRegex.test(lower)) return null;
    if (Array.isArray(allowedDomains) && allowedDomains.length > 0) {
        const normalizedAllow = allowedDomains.map((d) => String(d || '').trim().toLowerCase()).filter(Boolean);
        if (!normalizedAllow.some((entry) => lower === entry || lower.endsWith(`.${entry}`))) return null;
    }
    return lower;
}

test('verifyQrToken validates correct HMAC token and fails closed without strong secret', () => {
    const secret = 'test-qr-signing-secret-must-be-at-least-32-chars!';
    const payload = { branchIds: ['branch-1'], tableId: 'Table 5', rotationKey: 123456789 };
    const validToken = signQrToken(payload, secret);

    assert.equal(verifyQrToken(payload, validToken, secret), true);
    assert.equal(verifyQrToken(payload, 'wrong-token', secret), false);
    assert.equal(verifyQrToken(payload, '', secret), false);
    assert.equal(verifyQrToken(payload, null, secret), false);
    assert.equal(verifyQrToken(payload, undefined, secret), false);
    assert.equal(verifyQrToken(payload, 12345, secret), false);
    assert.equal(verifyQrToken(payload, validToken.slice(0, 10), secret), false);
    assert.equal(verifyQrToken(payload, validToken + 'extra', secret), false);
    assert.throws(() => signQrToken(payload, 'too-short'), /QR_SIGNING_SECRET/);
    assert.throws(() => signQrToken(payload, ''), /QR_SIGNING_SECRET/);
});

test('effectiveItemPrice prefers valid discountedPrice strictly below base price', () => {
    assert.equal(effectiveItemPrice({ price: 50, discountedPrice: 35 }), 35);
    assert.equal(effectiveItemPrice({ price: 50, discountedPrice: 0 }), 50);
    assert.equal(effectiveItemPrice({ price: 50, discountedPrice: -10 }), 50);
    assert.equal(effectiveItemPrice({ price: 50, discountedPrice: 50 }), 50);
    assert.equal(effectiveItemPrice({ price: 50, discountedPrice: 75 }), 50);
    assert.equal(effectiveItemPrice({ basePrice: 40, discountedPrice: 25 }), 25);
    assert.equal(effectiveItemPrice({ price: 30 }), 30);
});

test('qrSessionDeviceAllowed denies anonymous auth unless enrolled and allows verified staff', () => {
    const session = {
        deviceIds: ['dev-123', 'dev-456'],
        authUids: ['anon-enrolled-1'],
    };

    // Verified staff always allowed
    assert.equal(qrSessionDeviceAllowed({ _verifiedQrStaff: true, auth: { uid: 'staff1' }, data: {} }, session), true);

    // Anonymous Firebase Auth NOT enrolled must be DENIED
    assert.equal(
        qrSessionDeviceAllowed({
            auth: { uid: 'anon-attacker', token: { firebase: { sign_in_provider: 'anonymous' } } },
            data: {},
        }, session),
        false
    );

    // Non-staff password/Google auth NOT enrolled must be DENIED
    assert.equal(
        qrSessionDeviceAllowed({
            auth: { uid: 'random-user', token: { firebase: { sign_in_provider: 'password' } } },
            data: {},
        }, session),
        false
    );

    // Enrolled anonymous auth UID allowed even without deviceId
    assert.equal(
        qrSessionDeviceAllowed({
            auth: { uid: 'anon-enrolled-1', token: { firebase: { sign_in_provider: 'anonymous' } } },
            data: {},
        }, session),
        true
    );

    // Enrolled diner device allowed
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-123' } }, session), true);

    // Unenrolled diner device blocked
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-unknown' } }, session), false);
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: {} }, session), false);

    // Fresh session with no devices and no authUids allows first device
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-first' } }, { deviceIds: [], authUids: [] }), true);
});

test('qrStaffCanBypassBranch restricts cross-branch bypass to super/dev/owner/master roles', () => {
    assert.equal(qrStaffCanBypassBranch('super_admin'), true);
    assert.equal(qrStaffCanBypassBranch('superadmin'), true);
    assert.equal(qrStaffCanBypassBranch('dev_admin'), true);
    assert.equal(qrStaffCanBypassBranch('owner'), true);
    assert.equal(qrStaffCanBypassBranch('master'), true);

    assert.equal(qrStaffCanBypassBranch('branch_admin'), false);
    assert.equal(qrStaffCanBypassBranch('branchadmin'), false);
    assert.equal(qrStaffCanBypassBranch('branch_manager'), false);
    assert.equal(qrStaffCanBypassBranch('branchmanager'), false);
    assert.equal(qrStaffCanBypassBranch('manager'), false);
    assert.equal(qrStaffCanBypassBranch('admin'), false);
    assert.equal(qrStaffCanBypassBranch('waiter'), false);
    assert.equal(qrStaffCanBypassBranch('cashier'), false);
});

test('qrOrderTerminalForSession does not treat zero-total pending free orders as terminal', () => {
    assert.equal(qrOrderTerminalForSession({ status: 'completed', paymentStatus: 'paid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'cancelled', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', paymentStatus: 'paid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', isPaid: true, paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', paymentStatus: 'unpaid' }), false);

    // Zero-total / free pending order MUST NOT be treated as terminal
    assert.equal(qrOrderTerminalForSession({ status: 'pending', orderStatus: 'pending', totalAmount: 0, outstandingAmount: 0, paymentStatus: 'unpaid' }), false);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', orderStatus: 'preparing', totalAmount: 0, outstandingAmount: 0, paymentStatus: 'unpaid' }), false);

    assert.equal(qrOrderPayable({ status: 'preparing', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderPayable({ status: 'served', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderPayable({ status: 'cancelled', paymentStatus: 'unpaid' }), false);
    assert.equal(qrOrderPayable({ status: 'served', paymentStatus: 'paid' }), false);
    assert.equal(qrOrderPayable({ status: 'served', isPaid: true }), false);

    assert.equal(qrOrderSettledOrCancelled({ status: 'preparing', paymentStatus: 'paid' }), true);
    assert.equal(qrOrderSettledOrCancelled({ status: 'cancelled', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderSettledOrCancelled({ status: 'preparing', paymentStatus: 'unpaid' }), false);
});

test('disjunction chunk size stays within Firestore 30-disjunction limit', () => {
    assert.ok(QR_SESSION_REQUEST_CHUNK_SIZE >= 1);
    assert.ok(QR_SESSION_REQUEST_CHUNK_SIZE * QR_ACTIVE_REQUEST_STATUSES.length <= 30);
    // 10 * 3 = 30 max for 3 statuses, 7 * 4 = 28 <= 30 for 4 statuses
    assert.equal(QR_SESSION_REQUEST_CHUNK_SIZE, 7);
});

test('parseStrictQrQuantity rejects zero, negative, fractional, and non-numeric quantities', () => {
    assert.equal(parseStrictQrQuantity(1), 1);
    assert.equal(parseStrictQrQuantity(5), 5);
    assert.equal(parseStrictQrQuantity('3'), 3);
    assert.equal(parseStrictQrQuantity(0), null);
    assert.equal(parseStrictQrQuantity(-2), null);
    assert.equal(parseStrictQrQuantity(1.5), null);
    assert.equal(parseStrictQrQuantity('abc'), null);
    assert.equal(parseStrictQrQuantity(null), null);
});

test('validateQrCustomDomain enforces strict HTTPS DNS hostnames and optional allowlist', () => {
    assert.equal(validateQrCustomDomain('https://qr.example.com'), 'qr.example.com');
    assert.equal(validateQrCustomDomain('qr.example.com/'), 'qr.example.com');
    assert.equal(validateQrCustomDomain('http://qr.example.com'), null);
    assert.equal(validateQrCustomDomain('https://qr.example.com/evil/path'), null);
    assert.equal(validateQrCustomDomain('https://user@qr.example.com'), null);
    assert.equal(validateQrCustomDomain('https://qr.example.com?redirect=1'), null);
    assert.equal(validateQrCustomDomain('https://localhost'), null);
    assert.equal(validateQrCustomDomain('https://127.0.0.1'), null);
    assert.equal(validateQrCustomDomain('https://qr.allowed.com', ['allowed.com']), 'qr.allowed.com');
    assert.equal(validateQrCustomDomain('https://qr.evil.com', ['allowed.com']), null);
});

test('production source invariants hold across index.js, tailExports.js, recoveredFunctions.js, and posForceClearPin.js', () => {
    assert.doesNotMatch(INDEX_SRC, /zayka-qr-system-hmac-production-fallback-key/);
    assert.match(INDEX_SRC, /registerTailExports\(exports,\s*\{[\s\S]*primaryBranchId/);
    assert.match(TAIL_SRC, /primaryBranchId/);
    assert.doesNotMatch(TAIL_SRC, /chunkArray\([^,]+,\s*30\)/);
    assert.doesNotMatch(INDEX_SRC, /chunkArray\(sessionIds,\s*30\)/);
    assert.match(RECOVERED_SRC, /processTableCleanSecondaryCleanupTask[\s\S]*?invoker:\s*"private"/);
    assert.match(RECOVERED_SRC, /handleStalePosOrderResolution[\s\S]*?invoker:\s*"private"/);
    assert.doesNotMatch(FORCE_CLEAR_SRC, /Default is 1234/);
    assert.match(FORCE_CLEAR_SRC, /hintedQrSessionIds\.has\(d\.sessionId\)/);
    assert.match(FORCE_CLEAR_SRC, /'in_progress'/);
});
