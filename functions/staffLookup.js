"use strict";

/**
 * Shared staff document resolver for HTTPS callables and controls.
 * Mirrors UserScopeService's deterministic profile lookup order so custom
 * claims are synchronized to the same active profile the UI displayed.
 */
async function lookupCallableStaffData(db, auth) {
    if (!auth) return null;

    const rawEmail = (auth.token?.email || auth.token?.staffEmail || "").toString().trim();
    const lowerEmail = rawEmail.toLowerCase();
    const phone = (auth.token?.phone_number || "").toString().trim();
    const profileMatchesAuth = (data = {}) => {
        const profileEmail = (data.email || "").toString().trim().toLowerCase();
        const profileLowerEmail = (data.emailLowercase || "").toString().trim().toLowerCase();
        const profilePhone = (data.phone || "").toString().trim();
        const profileUid = (data.uid || data.authUid || data.userId || "").toString().trim();
        return (lowerEmail && (profileEmail === lowerEmail || profileLowerEmail === lowerEmail)) ||
            (phone && profilePhone === phone) ||
            (auth.uid && profileUid === auth.uid);
    };
    const pickQueryMatch = (docs) => {
        const matching = docs.filter((doc) => profileMatchesAuth(doc.data() || {}));
        return matching.find((doc) => (doc.data() || {}).isActive === true) || matching[0] || null;
    };
    const safeId = (value) => String(value || "")
        .trim()
        .replaceAll("/", "_")
        .replace(/[^A-Za-z0-9@._-]/g, "_");
    const candidates = [
        auth.token?.staffDocId,
        lowerEmail,
        safeId(lowerEmail),
        rawEmail,
        safeId(rawEmail),
        auth.uid,
        auth.token?.phone_number,
    ]
        .filter((value) => value !== undefined && value !== null)
        .map((value) => String(value).trim())
        .filter(Boolean);

    const uniqueIds = [...new Set(candidates)];
    for (const collectionName of ["staff", "Staff"]) {
        if (uniqueIds.length > 0) {
            const snaps = await Promise.all(
                uniqueIds.map((id) => db.collection(collectionName).doc(id).get())
            );
            const match = snaps.find((snap) => snap.exists);
            if (match) {
                return { id: match.id, ref: match.ref, data: match.data() || {} };
            }
        }
    }

    const emailQueries = [...new Set([rawEmail, lowerEmail].filter(Boolean))];
    for (const collectionName of ["staff", "Staff"]) {
        for (const emailVal of emailQueries) {
            const emailSnap = await db.collection(collectionName)
                .where("email", "==", emailVal)
                .limit(3)
                .get();
            const emailMatch = pickQueryMatch(emailSnap.docs);
            if (emailMatch) {
                return { id: emailMatch.id, ref: emailMatch.ref, data: emailMatch.data() || {} };
            }
        }

        const lowerSnap = await db.collection(collectionName)
            .where("emailLowercase", "==", lowerEmail)
            .limit(3)
            .get();
        const lowerMatch = pickQueryMatch(lowerSnap.docs);
        if (lowerMatch) {
            return { id: lowerMatch.id, ref: lowerMatch.ref, data: lowerMatch.data() || {} };
        }

        if (phone) {
            const phoneSnap = await db.collection(collectionName)
                .where("phone", "==", phone)
                .limit(3)
            .get();
            const phoneMatch = pickQueryMatch(phoneSnap.docs);
            if (phoneMatch) {
                return { id: phoneMatch.id, ref: phoneMatch.ref, data: phoneMatch.data() || {} };
            }
        }
    }

    return null;
}

module.exports = {
    lookupCallableStaffData,
};
