const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');

const QR_SECRET = process.env.QR_SIGNING_SECRET || 'zayka-qr-secret-key-change-in-prod';

function signQrToken(payload) {
    const data = JSON.stringify(payload);
    return crypto.createHmac('sha256', QR_SECRET).update(data).digest('hex');
}

function verifyQrToken(payload, signature) {
    if (typeof signature !== 'string' || !signature) return false;
    const expected = signQrToken(payload);
    const expBuf = Buffer.from(expected);
    const sigBuf = Buffer.from(signature);
    if (expBuf.length !== sigBuf.length) return false;
    return crypto.timingSafeEqual(expBuf, sigBuf);
}

function qrSessionDeviceAllowed(request, session = {}) {
    if (request.auth) return true;
    const deviceId = (request.data?.deviceId || '').toString().trim().slice(0, 180);
    const knownDevices = Array.isArray(session.deviceIds) ? session.deviceIds : [];
    if (knownDevices.length === 0 && deviceId) return true;
    return !!deviceId && knownDevices.includes(deviceId);
}

function qrOrderTerminalForSession(order = {}) {
    const status = String(order.status || '').toLowerCase().trim();
    const orderStatus = String(order.orderStatus || '').toLowerCase().trim();
    const paymentStatus = String(order.paymentStatus || '').toLowerCase().trim();
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(status)) return true;
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(orderStatus)) return true;
    if (['completed', 'closed', 'delivered', 'collected'].includes(status)) return true;
    if (['completed', 'closed', 'delivered', 'collected'].includes(orderStatus)) return true;
    return ['paid', 'collected', 'settled'].includes(paymentStatus);
}

function qrOrderPayable(order = {}) {
    const status = String(order.status || '').toLowerCase().trim();
    const orderStatus = String(order.orderStatus || '').toLowerCase().trim();
    const paymentStatus = String(order.paymentStatus || '').toLowerCase().trim();
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(status)) return false;
    if (['cancelled', 'canceled', 'voided', 'rejected', 'forcecleared', 'refunded'].includes(orderStatus)) return false;
    return !['paid', 'collected', 'settled'].includes(paymentStatus);
}

test('verifyQrToken validates correct HMAC token and avoids buffer length exceptions', () => {
    const payload = { branchIds: ['branch-1'], tableId: 'Table 5', rotationKey: 123456789 };
    const validToken = signQrToken(payload);

    assert.equal(verifyQrToken(payload, validToken), true);
    assert.equal(verifyQrToken(payload, 'wrong-token'), false);
    assert.equal(verifyQrToken(payload, ''), false);
    assert.equal(verifyQrToken(payload, null), false);
    assert.equal(verifyQrToken(payload, undefined), false);
    assert.equal(verifyQrToken(payload, 12345), false);
    assert.equal(verifyQrToken(payload, validToken.slice(0, 10)), false); // shorter length should not throw
    assert.equal(verifyQrToken(payload, validToken + 'extra'), false); // longer length should not throw
});

test('qrSessionDeviceAllowed correctly authorizes linked and staff devices', () => {
    const session = {
        deviceIds: ['dev-123', 'dev-456']
    };

    // Authenticated staff always allowed
    assert.equal(qrSessionDeviceAllowed({ auth: { uid: 'staff1' }, data: {} }, session), true);

    // Enrolled diner device allowed
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-123' } }, session), true);

    // Unenrolled diner device blocked
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-unknown' } }, session), false);
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: {} }, session), false);

    // Fresh session with no devices allows first device
    assert.equal(qrSessionDeviceAllowed({ auth: null, data: { deviceId: 'dev-first' } }, { deviceIds: [] }), true);
});

test('qrOrderTerminalForSession and qrOrderPayable correctly classify order states', () => {
    assert.equal(qrOrderTerminalForSession({ status: 'completed', paymentStatus: 'paid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'cancelled', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', paymentStatus: 'paid' }), true);
    assert.equal(qrOrderTerminalForSession({ status: 'preparing', paymentStatus: 'unpaid' }), false);

    assert.equal(qrOrderPayable({ status: 'preparing', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderPayable({ status: 'served', paymentStatus: 'unpaid' }), true);
    assert.equal(qrOrderPayable({ status: 'cancelled', paymentStatus: 'unpaid' }), false);
    assert.equal(qrOrderPayable({ status: 'served', paymentStatus: 'paid' }), false);
});
