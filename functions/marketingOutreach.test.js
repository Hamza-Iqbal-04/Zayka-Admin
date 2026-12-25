"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const Module = require("node:module");

// Stub Firebase Admin / Functions runtime modules so functions/index.js can be
// imported cleanly without credentials or network access.
const originalLoad = Module._load;
function noopHandler() {
    return () => {};
}
function stubFirestore() {
    const docStub = {
        get: async () => ({ exists: false, data: () => ({}) }),
        set: async () => {},
        update: async () => {},
        delete: async () => {},
        collection: () => collStub,
    };
    const collStub = {
        doc: () => docStub,
        where: () => collStub,
        orderBy: () => collStub,
        limit: () => collStub,
        get: async () => ({ empty: true, size: 0, docs: [] }),
        add: async () => docStub,
    };
    return {
        collection: () => collStub,
        runTransaction: async (fn) => fn({ get: async () => ({ exists: false, data: () => ({}) }), set: () => {}, update: () => {}, delete: () => {} }),
        batch: () => ({ set: () => {}, update: () => {}, delete: () => {}, commit: async () => {} }),
    };
}

let indexExports;
Module._load = function (request, parent, isMain) {
    if (request === "firebase-admin") {
        return {
            apps: [],
            initializeApp: () => ({ firestore: stubFirestore }),
            app: () => ({ firestore: stubFirestore }),
            firestore: Object.assign(stubFirestore, {
                FieldValue: {
                    serverTimestamp: () => "__TS__",
                    delete: () => "__DEL__",
                    increment: (n) => ({ __inc: n }),
                    arrayRemove: (...v) => ({ __rm: v }),
                    arrayUnion: (...v) => ({ __add: v }),
                },
                GeoPoint: class GeoPoint { constructor(lat, lng) { this.lat = lat; this.lng = lng; } },
                Timestamp: { fromDate: (d) => ({ toDate: () => d }) },
            }),
            messaging: () => ({ send: async () => "msg", sendEachForMulticast: async () => ({ successCount: 0, failureCount: 0, responses: [] }) }),
            auth: () => ({}),
            credential: { cert: () => ({}) },
        };
    }
    if (request === "firebase-admin/firestore") {
        return {
            getFirestore: stubFirestore,
            FieldValue: {
                serverTimestamp: () => "__TS__",
                delete: () => "__DEL__",
                increment: (n) => ({ __inc: n }),
                arrayRemove: (...v) => ({ __rm: v }),
                arrayUnion: (...v) => ({ __add: v }),
            },
            GeoPoint: class GeoPoint { constructor(lat, lng) { this.lat = lat; this.lng = lng; } },
            Timestamp: { fromDate: (d) => ({ toDate: () => d }) },
        };
    }
    if (request === "firebase-functions/v2") {
        return { setGlobalOptions: () => {} };
    }
    if (request === "firebase-functions/v2/firestore") {
        return {
            onDocumentUpdated: noopHandler,
            onDocumentCreated: noopHandler,
            onDocumentWritten: noopHandler,
        };
    }
    if (request === "firebase-functions/v2/https") {
        return {
            onRequest: noopHandler,
            onCall: noopHandler,
            HttpsError: class HttpsError extends Error {
                constructor(code, message, details) {
                    super(message);
                    this.code = code;
                    this.details = details;
                }
            },
        };
    }
    if (request === "firebase-functions/v2/scheduler") {
        return { onSchedule: noopHandler };
    }
    if (request === "firebase-functions") {
        return {
            logger: {
                log: () => {},
                info: () => {},
                warn: () => {},
                error: () => {},
                debug: () => {},
            },
        };
    }
    return originalLoad.call(this, request, parent, isMain);
};

try {
    indexExports = require("./index.js");
} finally {
    Module._load = originalLoad;
}

const {
    sanitizeEmailSubject,
    isAllowedMarketingMediaUrl,
    clampMarketingBatchSize,
    sanitizeWhatsAppTemplateParam,
    normalizeProviderResult,
    isQuietHoursQatar,
    parseQrCustomerConsent,
    recipientCanReceive,
    marketingSuppressionHash,
} = indexExports.__marketingHelpers;

test("parseQrCustomerConsent enforces explicit opt-in defaulting to false", () => {
    assert.equal(parseQrCustomerConsent({}, {}), false);
    assert.equal(parseQrCustomerConsent(undefined, undefined), false);
    assert.equal(parseQrCustomerConsent({ marketingConsent: "true" }, {}), false);
    assert.equal(parseQrCustomerConsent({ marketingConsent: 1 }, {}), false);
    assert.equal(parseQrCustomerConsent({ marketingConsent: false }, { marketingConsent: true }), false);
    assert.equal(parseQrCustomerConsent({}, { marketingConsent: true }), true);
    assert.equal(parseQrCustomerConsent({ marketingConsent: true }, {}), true);
    assert.equal(parseQrCustomerConsent({ marketingConsent: true }, { marketingConsent: false }), true);
});

test("clampMarketingBatchSize clamps values to [1, 450]", () => {
    assert.equal(clampMarketingBatchSize(undefined), 450);
    assert.equal(clampMarketingBatchSize("abc"), 450);
    assert.equal(clampMarketingBatchSize(0), 450);
    assert.equal(clampMarketingBatchSize(-10), 450);
    assert.equal(clampMarketingBatchSize(1), 1);
    assert.equal(clampMarketingBatchSize("25"), 25);
    assert.equal(clampMarketingBatchSize(450), 450);
    assert.equal(clampMarketingBatchSize(1000), 450);
    assert.equal(clampMarketingBatchSize(0, 50), 50);
});

test("sanitizeEmailSubject strips CR/LF and control characters", () => {
    assert.equal(
        sanitizeEmailSubject("Flash Sale\r\nBcc: evil@example.com\nToday!\t\tNow"),
        "Flash Sale Bcc: evil@example.com Today! Now"
    );
    assert.equal(sanitizeEmailSubject("   \r\n\t  ", "Default Offer"), "Default Offer");
    assert.equal(sanitizeEmailSubject("a".repeat(300)).length, 200);
});

test("isAllowedMarketingMediaUrl enforces https and allowlisted hosts", () => {
    assert.equal(isAllowedMarketingMediaUrl("https://firebasestorage.googleapis.com/v0/b/mddprod-2954f.appspot.com/o/img.png"), true);
    assert.equal(isAllowedMarketingMediaUrl("https://storage.googleapis.com/mddprod-2954f.appspot.com/img.png"), true);
    assert.equal(isAllowedMarketingMediaUrl("https://mddprod-2954f.appspot.com/img.png"), true);
    assert.equal(isAllowedMarketingMediaUrl("https://mddprod-2954f.firebasestorage.app/img.png"), true);

    assert.equal(isAllowedMarketingMediaUrl("http://firebasestorage.googleapis.com/v0/b/x/o/img.png"), false);
    assert.equal(isAllowedMarketingMediaUrl("https://evil.example.com/img.png"), false);
    assert.equal(isAllowedMarketingMediaUrl("https://evil-firebasestorage.googleapis.com/img.png"), false);
    assert.equal(isAllowedMarketingMediaUrl("https://user:pass@storage.googleapis.com/img.png"), false);
    assert.equal(isAllowedMarketingMediaUrl("javascript:alert(1)"), false);
    assert.equal(isAllowedMarketingMediaUrl(""), false);
    assert.equal(isAllowedMarketingMediaUrl("not-a-url"), false);
});

test("sanitizeWhatsAppTemplateParam collapses newlines, tabs, >4 spaces, and caps length", () => {
    assert.equal(
        sanitizeWhatsAppTemplateParam("Hello\nWorld\t\tDeal     here!"),
        "Hello World Deal here!"
    );
    assert.equal(
        sanitizeWhatsAppTemplateParam("a    b"),
        "a    b"
    );
    assert.equal(sanitizeWhatsAppTemplateParam("x".repeat(1500)).length, 1024);
});

test("normalizeProviderResult produces compact safe objects with no raw API dump", () => {
    const waOk = normalizeProviderResult("whatsapp", true, {
        statusCode: 200,
        body: { messages: [{ id: "wamid.123" }], extraRawField: "should_not_leak" },
    });
    assert.deepEqual(waOk, {
        ok: true,
        messageId: "wamid.123",
        statusCode: 200,
        errorCode: null,
        errorMessage: null,
    });

    const smsOk = normalizeProviderResult("sms", true, { statusCode: 201, body: { sid: "SM123" } });
    assert.equal(smsOk.messageId, "SM123");
    assert.equal(smsOk.statusCode, 201);

    const emailOk = normalizeProviderResult("email", true, { statusCode: 202, messageId: "sg_456" });
    assert.equal(emailOk.messageId, "sg_456");

    const err = normalizeProviderResult("sms", false, {
        statusCode: 429,
        errorCode: "rate_limited",
        errorMessage: "E".repeat(500),
        rawResponse: { secret: "nope" },
    });
    assert.equal(err.ok, false);
    assert.equal(err.messageId, null);
    assert.equal(err.statusCode, 429);
    assert.equal(err.errorCode, "rate_limited");
    assert.equal(err.errorMessage.length, 300);
    assert.deepEqual(Object.keys(err).sort(), ["errorCode", "errorMessage", "messageId", "ok", "statusCode"]);
});

test("isQuietHoursQatar enforces 21:00 to 09:00 Asia/Qatar (UTC+3)", () => {
    // 20:59 QAR = 17:59 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T17:59:00Z")), false);
    // 21:00 QAR = 18:00 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T18:00:00Z")), true);
    // 02:00 QAR = 23:00 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T23:00:00Z")), true);
    // 08:59 QAR = 05:59 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T05:59:00Z")), true);
    // 09:00 QAR = 06:00 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T06:00:00Z")), false);
    // 14:30 QAR = 11:30 UTC
    assert.equal(isQuietHoursQatar(new Date("2026-05-01T11:30:00Z")), false);
});

test("recipientCanReceive respects opt-out flags, per-channel settings, and QR explicit consent", () => {
    assert.equal(recipientCanReceive("email", { email: "a@b.com" }), true);
    assert.equal(recipientCanReceive("email", { email: "a@b.com", marketingOptOut: true }), false);
    assert.equal(recipientCanReceive("email", { email: "a@b.com", marketingConsent: false }), false);
    assert.equal(recipientCanReceive("email", { email: "a@b.com", emailOptOut: true }), false);
    assert.equal(recipientCanReceive("sms", { phone: "55123456", marketingChannels: { sms: false } }), false);
    assert.equal(recipientCanReceive("whatsapp", { phone: "55123456", optOutChannels: ["whatsapp"] }), false);
    assert.equal(recipientCanReceive("sms", { phone: "55123456", source: "qr" }), false);
    assert.equal(recipientCanReceive("sms", { phone: "55123456", source: "qr", marketingConsent: true }), true);
    assert.equal(recipientCanReceive("email", { email: "invalid" }), false);
    assert.equal(recipientCanReceive("sms", { phone: "123" }), false);
});

test("marketingSuppressionHash produces normalized deterministic sha256 hashes", () => {
    const h1 = marketingSuppressionHash("email", "  User@Example.COM ");
    const h2 = marketingSuppressionHash("email", "user@example.com");
    assert.equal(h1, h2);
    assert.match(h1, /^[a-f0-9]{64}$/);

    const p1 = marketingSuppressionHash("sms", "55123456");
    const p2 = marketingSuppressionHash("whatsapp", "+974 5512 3456");
    assert.equal(p1, p2);
});
