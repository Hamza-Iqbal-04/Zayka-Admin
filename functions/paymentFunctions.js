"use strict";

const { MYFATOORAH_SECRET_OPTIONS, myFatoorahRequest, verifyWebhookSignature } = require("./integrations/myFatoorahClient");

function firstNonEmpty(...args) {
    for (const val of args) {
        if (val !== undefined && val !== null && val !== '') return val;
    }
    return null;
}

function posPaymentMoney(value) {
    const n = typeof value === 'number' ? value : Number(value);
    return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0;
}

function registerPaymentFunctions(exports, context) {
    const { onCall, onRequest, HttpsError, logger, GCP_LOCATION, db, FieldValue } = context;

    exports.customerMyFatoorahInitiatePayment = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        
        const invoiceAmount = posPaymentMoney(request.data?.invoiceAmount);
        if (invoiceAmount <= 0) {
            throw new HttpsError('invalid-argument', 'A valid invoice amount is required.');
        }

        const data = await myFatoorahRequest('/v2/InitiatePayment', {
            InvoiceAmount: invoiceAmount,
            CurrencyIso: firstNonEmpty(request.data?.currencyIso, 'KWD'),
        });
        
        return { paymentMethods: data.PaymentMethods || [] };
    });

    exports.customerMyFatoorahExecutePayment = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');

        const orderId = request.data?.orderId || request.data?.customerReference;
        if (!orderId) {
            throw new HttpsError('invalid-argument', 'Order ID is required.');
        }

        // --- SECURITY LOGIC FOR GUEST & REGISTERED USERS ---
        const orderSnap = await db.collection('Orders').doc(orderId).get();
        if (!orderSnap.exists) {
            throw new HttpsError('not-found', 'Order not found.');
        }

        const orderData = orderSnap.data();
        
        // AuthUtils.getDocId on the client returns phone, email, or uid.
        const uid = request.auth.uid;
        const email = request.auth.token.email;
        const phone = request.auth.token.phone_number;
        
        if (orderData.customerId !== uid && orderData.customerId !== email && orderData.customerId !== phone) {
            logger.warn(`[customerMyFatoorahExecutePayment] Permission denied for Order ${orderId}. Expected ${orderData.customerId}, got auth uid:${uid} email:${email} phone:${phone}`);
            throw new HttpsError('permission-denied', 'You do not have permission to pay for this order.');
        }

        if (orderData.status !== 'pending_payment') {
            throw new HttpsError('failed-precondition', `Order cannot be paid in status: ${orderData.status}`);
        }

        const paymentMethodId = Number(request.data?.paymentMethodId);
        const invoiceValue = posPaymentMoney(request.data?.invoiceValue);

        if (invoiceValue <= 0) {
            throw new HttpsError('invalid-argument', 'Invoice value must be greater than zero.');
        }

        let customerMobile = firstNonEmpty(request.data?.customerMobile);
        let mobileCountryCode = undefined;
        if (customerMobile) {
            customerMobile = customerMobile.replace(/\s+/g, '');
            if (customerMobile.startsWith('+974')) {
                mobileCountryCode = '974';
                customerMobile = customerMobile.substring(4);
            } else if (customerMobile.startsWith('+')) {
                mobileCountryCode = customerMobile.substring(1, 4); // Strip the +
                customerMobile = customerMobile.substring(4);
            }
        }

        const data = await myFatoorahRequest('/v2/ExecutePayment', {
            PaymentMethodId: paymentMethodId,
            InvoiceValue: invoiceValue,
            DisplayCurrencyIso: firstNonEmpty(request.data?.displayCurrencyIso, 'KWD'),
            CustomerName: firstNonEmpty(request.data?.customerName, 'Customer'),
            CustomerEmail: firstNonEmpty(request.data?.customerEmail),
            MobileCountryCode: mobileCountryCode,
            CustomerMobile: customerMobile,
            CustomerReference: orderId, // THIS IS CRITICAL FOR WEBHOOK IDEMPOTENCY
            CallBackUrl: firstNonEmpty(request.data?.callbackUrl),
            ErrorUrl: firstNonEmpty(request.data?.errorUrl),
            Language: firstNonEmpty(request.data?.language, 'EN'),
        });

        return {
            isSuccess: true,
            paymentUrl: data.PaymentURL,
            invoiceId: data.InvoiceId,
            raw: data,
        };
    });

    exports.customerMyFatoorahGetPaymentStatus = onCall({ region: GCP_LOCATION, maxInstances: 5, secrets: MYFATOORAH_SECRET_OPTIONS }, async (request) => {
        if (!request.auth) throw new HttpsError('unauthenticated', 'Authentication required.');
        
        const paymentId = firstNonEmpty(request.data?.paymentId);
        if (!paymentId) throw new HttpsError('invalid-argument', 'Payment id is required.');
        
        const keyType = firstNonEmpty(request.data?.keyType, 'PaymentId');
        
        const data = await myFatoorahRequest('/v2/GetPaymentStatus', {
            Key: paymentId,
            KeyType: keyType,
        });

        return {
            invoiceStatus: data.InvoiceStatus || '',
            invoiceValue: data.InvoiceValue || null,
            invoiceId: data.InvoiceId || data.InvoiceID || null,
            raw: data,
        };
    });

    exports.myFatoorahWebhook = onRequest({ region: GCP_LOCATION, maxInstances: 10, secrets: MYFATOORAH_SECRET_OPTIONS }, async (req, res) => {
        if (req.method !== 'POST') {
            return res.status(405).send('Method Not Allowed');
        }

        if (!verifyWebhookSignature(req)) {
            logger.warn('[myFatoorahWebhook] Invalid signature');
            return res.status(403).send('Invalid signature');
        }

        const payload = req.body || {};
        const eventType = payload.EventType;
        const eventData = payload.Data || {};
        
        const invoiceStatus = eventData.TransactionStatus || eventData.InvoiceStatus;
        const paymentId = eventData.PaymentId;
        const orderId = eventData.CustomerReference;

        if (!orderId || !paymentId) {
            logger.warn('[myFatoorahWebhook] Missing CustomerReference or PaymentId in payload.');
            return res.status(200).send('OK'); // Acknowledge to stop retries
        }

        try {
            // ALWAYS query MyFatoorah for the true status to prevent payload spoofing
            // This is the most secure approach, especially if webhook secrets are misconfigured.
            const statusData = await myFatoorahRequest('/v2/GetPaymentStatus', {
                Key: paymentId,
                KeyType: 'PaymentId',
            });

            const verifiedStatus = statusData.InvoiceStatus || '';
            
            if (verifiedStatus !== 'Paid' && verifiedStatus !== 'Captured') {
                logger.log(`[myFatoorahWebhook] Verified status is ${verifiedStatus} for Order ${orderId}. Ignoring.`);
                return res.status(200).send('OK');
            }

            await db.runTransaction(async (transaction) => {
                const orderRef = db.collection('Orders').doc(orderId);
                const orderSnap = await transaction.get(orderRef);

                if (!orderSnap.exists) {
                    logger.warn(`[myFatoorahWebhook] Order ${orderId} not found.`);
                    return;
                }

                const orderData = orderSnap.data();

                // Idempotency: If already paid or moved past pending_payment, do not touch
                if (orderData.status !== 'pending_payment') {
                    logger.log(`[myFatoorahWebhook] Order ${orderId} already transitioned to ${orderData.status}. Ignoring.`);
                    return;
                }

                logger.log(`[myFatoorahWebhook] Recovering/Confirming payment for Order ${orderId}.`);

                const updates = {
                    status: 'pending',
                    paymentStatus: 'paid',
                    paymentProvider: 'myfatoorah',
                    paymentProviderStatus: verifiedStatus,
                    paymentProviderInvoiceId: statusData.InvoiceId || null,
                    paymentProviderTransactionId: paymentId,
                    paymentDate: FieldValue.serverTimestamp(),
                    _cloudFunctionUpdate: true,
                };

                transaction.update(orderRef, updates);
            });

            return res.status(200).send('OK');
        } catch (error) {
            logger.error(`[myFatoorahWebhook] Error processing webhook for ${orderId}:`, error);
            return res.status(500).send('Internal Server Error');
        }
    });
}

module.exports = {
    registerPaymentFunctions
};
