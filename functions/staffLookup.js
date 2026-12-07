"use strict";

/**
 * Shared staff document resolver for HTTPS callables and controls.
 * Runs parallel point lookups on lowercase `staff` first, falling back to
 * email queries and legacy capitalized `Staff` only when needed.
 */
async function lookupCallableStaffData(db, auth) {
    if (!auth) return null;

    const candidates = [
        auth.token?.email,
        auth.token?.phone_number,
        auth.uid,
    ]
        .filter((value) => value !== undefined && value !== null)
        .map((value) => String(value).trim())
        .filter(Boolean);

    const uniqueIds = [...new Set(candidates)];
    if (uniqueIds.length > 0) {
        const primarySnaps = await Promise.all(
            uniqueIds.map((id) => db.collection("staff").doc(id).get())
        );
        const primaryMatch = primarySnaps.find((snap) => snap.exists);
        if (primaryMatch) {
            return { id: primaryMatch.id, ref: primaryMatch.ref, data: primaryMatch.data() || {} };
        }
    }

    const email = (auth.token?.email || "").toString().trim();
    if (email) {
        const emailSnap = await db.collection("staff")
            .where("email", "==", email)
            .limit(1)
            .get();
        if (!emailSnap.empty) {
            const doc = emailSnap.docs[0];
            return { id: doc.id, ref: doc.ref, data: doc.data() || {} };
        }
    }

    if (uniqueIds.length > 0) {
        const legacySnaps = await Promise.all(
            uniqueIds.map((id) => db.collection("Staff").doc(id).get())
        );
        const legacyMatch = legacySnaps.find((snap) => snap.exists);
        if (legacyMatch) {
            return { id: legacyMatch.id, ref: legacyMatch.ref, data: legacyMatch.data() || {} };
        }
    }

    if (email) {
        const legacyEmailSnap = await db.collection("Staff")
            .where("email", "==", email)
            .limit(1)
            .get();
        if (!legacyEmailSnap.empty) {
            const doc = legacyEmailSnap.docs[0];
            return { id: doc.id, ref: doc.ref, data: doc.data() || {} };
        }
    }

    return null;
}

module.exports = {
    lookupCallableStaffData,
};
