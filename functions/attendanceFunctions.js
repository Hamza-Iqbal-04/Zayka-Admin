const { DateTime } = require("luxon");
const { Timestamp } = require("firebase-admin/firestore");

function registerAttendanceFunctions(exports, deps) {
    const {
        db,
        FieldValue,
        HttpsError,
        onCall,
        logger,
        GCP_LOCATION,
        loadCallableStaffData,
        normalizeStaffRole,
        hasTruthyPermission,
    } = deps;

    const runtimeOptions = Object.freeze({
        region: GCP_LOCATION || "us-central1",
        maxInstances: 20,
    });

    function isTruthyFlag(val) {
        if (val === true) return true;
        if (typeof val === "number") return val !== 0;
        if (typeof val === "string") {
            return /^(true|yes|1)$/i.test(val.trim());
        }
        return false;
    }

    function getStaffBranchList(data = {}) {
        const ids = new Set();
        for (const field of ["branchIds", "assignedBranchIds", "branchId"]) {
            const raw = data[field];
            const values = Array.isArray(raw) ? raw : [raw];
            for (const v of values) {
                const s = String(v ?? "").trim();
                if (s) ids.add(s);
            }
        }
        return [...ids];
    }

    function getStaffRoleNormalized(data = {}) {
        return normalizeStaffRole(data.role || data.roleNormalized || data.staffType);
    }

    async function getCallerStaff(request) {
        if (!request.auth) {
            throw new HttpsError("unauthenticated", "Authentication is required.");
        }
        const staff = await loadCallableStaffData(request.auth);
        if (!staff || !staff.data || !isTruthyFlag(staff.data.isActive)) {
            throw new HttpsError("permission-denied", "Staff profile is inactive or not found.");
        }
        return staff;
    }

    function isCallerSuperAdmin(staff) {
        if (!staff || !staff.data) return false;
        const role = getStaffRoleNormalized(staff.data);
        return ["super_admin", "superadmin", "dev_admin", "devadmin", "admin", "developer", "master"].includes(role);
    }

    function isCallerBranchManager(staff, branchId) {
        if (!staff || !staff.data) return false;
        if (isCallerSuperAdmin(staff)) return true;
        const role = getStaffRoleNormalized(staff.data);
        const isManagerRole = ["branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager", "admin"].includes(role);
        const hasPerm = hasTruthyPermission(staff.data, ["canManageAttendance", "canManageStaff"]);
        if (!isManagerRole && !hasPerm) return false;

        const branchIds = getStaffBranchList(staff.data);
        if (branchIds.includes("all") || branchIds.includes("*")) return true;
        return branchId ? branchIds.includes(String(branchId)) : false;
    }

    function calculateHaversineDistanceMeters(lat1, lon1, lat2, lon2) {
        const R = 6371e3; // metres
        const phi1 = (lat1 * Math.PI) / 180;
        const phi2 = (lat2 * Math.PI) / 180;
        const deltaPhi = ((lat2 - lat1) * Math.PI) / 180;
        const deltaLambda = ((lon2 - lon1) * Math.PI) / 180;

        const a =
            Math.sin(deltaPhi / 2) * Math.sin(deltaPhi / 2) +
            Math.cos(phi1) * Math.cos(phi2) * Math.sin(deltaLambda / 2) * Math.sin(deltaLambda / 2);
        const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
        return R * c;
    }

    function safeDocIdSegment(val) {
        return (val || "")
            .toString()
            .trim()
            .toLowerCase()
            .replace(/[^a-z0-9@._-]/g, "_");
    }

    function parseShiftMinutes(timeStr) {
        if (!timeStr || typeof timeStr !== "string") return null;
        const parts = timeStr.trim().split(":");
        if (parts.length < 2) return null;
        const h = parseInt(parts[0], 10);
        const m = parseInt(parts[1], 10);
        if (isNaN(h) || isNaN(m)) return null;
        return h * 60 + m;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 1. CLOCK IN
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceClockIn = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        if (!callerStaff) {
            throw new HttpsError("permission-denied", "Staff record not found for authenticated user.");
        }

        const data = request.data || {};
        const targetStaffId = (data.staffId || callerStaff.id || "").toString().trim();
        const callerUid = request.auth.uid;
        const callerEmail = request.auth.token?.email || "";

        const isSelf =
            targetStaffId === callerStaff.id ||
            targetStaffId === callerUid ||
            (callerEmail && targetStaffId.toLowerCase() === callerEmail.toLowerCase());

        const requestedBranchId = (data.branchId || (Array.isArray(data.branchIds) ? data.branchIds[0] : "") || "").toString().trim();
        if (!requestedBranchId) {
            throw new HttpsError("invalid-argument", "A valid branchId must be specified for clock-in.");
        }

        let targetStaffData = callerStaff.data;
        if (!isSelf) {
            if (!isCallerBranchManager(callerStaff, requestedBranchId)) {
                throw new HttpsError("permission-denied", "You are not authorized to clock in on behalf of another staff member.");
            }
            const snap = await db.collection("staff").doc(targetStaffId).get();
            if (!snap.exists) {
                throw new HttpsError("not-found", `Staff member ${targetStaffId} does not exist.`);
            }
            targetStaffData = snap.data() || {};
        }

        const staffBranchIds = getStaffBranchList(targetStaffData);
        if (
            !staffBranchIds.includes(requestedBranchId) &&
            !staffBranchIds.includes("all") &&
            !staffBranchIds.includes("*")
        ) {
            throw new HttpsError("failed-precondition", `Staff member is not assigned to branch ${requestedBranchId}.`);
        }

        // Load attendance config
        let cfg = {
            grace_period_minutes: 10,
            early_arrival_minutes: 15,
            overtime_trigger_minutes: 10,
            auto_absent_after_minutes: 30,
            very_late_threshold_minutes: 60,
            max_hours_per_day: 16,
            allow_unscheduled: true,
            allow_split_shifts: true,
            geofence_validation_mode: "lenient",
            geofence_radius_meters: 100,
            geofence_grace_band_meters: 50,
        };

        try {
            const branchCfgSnap = await db.collection("attendance_config").doc(requestedBranchId).get();
            if (branchCfgSnap.exists) {
                cfg = { ...cfg, ...(branchCfgSnap.data() || {}) };
            } else {
                const defCfgSnap = await db.collection("attendance_config").doc("default").get();
                if (defCfgSnap.exists) {
                    cfg = { ...cfg, ...(defCfgSnap.data() || {}) };
                }
            }
        } catch (err) {
            logger.warn("[attendanceClockIn] Failed to load config, using fallbacks:", err);
        }

        // Geofencing verification (accept both latitude/longitude and legacy lat/lng)
        const lat = typeof data.latitude === "number"
            ? data.latitude
            : (typeof data.lat === "number" ? data.lat : null);
        const lng = typeof data.longitude === "number"
            ? data.longitude
            : (typeof data.lng === "number" ? data.lng : null);
        let locationAudit = null;

        if (cfg.geofence_validation_mode === "strict" || cfg.geofence_validation_mode === "strict_geofence") {
            if (data.isMocked === true) {
                throw new HttpsError("failed-precondition", "Mock location detected. Attendance action blocked.");
            }
            if (lat === null || lng === null) {
                throw new HttpsError("failed-precondition", "Geolocation is strictly required to clock in at this branch. Please enable GPS permissions.");
            }

            // Lookup branch coordinates
            let branchLat = null;
            let branchLng = null;
            const bSnap = await db.collection("Branch").doc(requestedBranchId).get();
            if (bSnap.exists) {
                const bd = bSnap.data() || {};
                const geo = bd.address?.geolocation || bd.geolocation;
                if (geo) {
                    branchLat = parseFloat(geo.latitude || geo.lat);
                    branchLng = parseFloat(geo.longitude || geo.lng);
                }
            }

            if (branchLat !== null && branchLng !== null && !isNaN(branchLat) && !isNaN(branchLng)) {
                const dist = calculateHaversineDistanceMeters(lat, lng, branchLat, branchLng);
                const allowedRadius = (cfg.geofence_radius_meters || 100) + (cfg.geofence_grace_band_meters || 50);
                const isInside = dist <= allowedRadius;

                locationAudit = {
                    lat,
                    lng,
                    accuracy: typeof data.accuracy === "number" ? data.accuracy : null,
                    distanceMeters: Math.round(dist),
                    allowedRadiusMeters: Math.round(allowedRadius),
                    isInsideGeofence: isInside,
                    validatedAt: FieldValue.serverTimestamp(),
                };

                if (!isInside) {
                    const distFormatted = dist >= 1000
                        ? `${(dist / 1000).toFixed(1)}km`
                        : `${Math.round(dist)}m`;
                    throw new HttpsError(
                        "failed-precondition",
                        `You are ${distFormatted} from the branch. Move closer to clock in. (Max allowed: ${Math.round(allowedRadius)}m)`
                    );
                }
            }
        } else if (lat !== null && lng !== null) {
            locationAudit = {
                lat,
                lng,
                accuracy: typeof data.accuracy === "number" ? data.accuracy : null,
                validatedAt: FieldValue.serverTimestamp(),
            };
        }

        const nowQatar = DateTime.now().setZone("Asia/Qatar");
        const todayDateStr = nowQatar.toFormat("yyyy-MM-dd");
        const docId = `attendance_${safeDocIdSegment(targetStaffId)}_${todayDateStr}`;
        const docRef = db.collection("attendance").doc(docId);

        // Schedule lookup
        const dayOfWeek = nowQatar.weekday; // 1 (Mon) to 7 (Sun)
        const shiftsSnap = await db.collection("shifts")
            .where("staffId", "==", targetStaffId)
            .where("dayOfWeek", "==", dayOfWeek)
            .where("isOff", "==", false)
            .get();

        let matchedShift = null;
        const currentMins = nowQatar.hour * 60 + nowQatar.minute;

        for (const sDoc of shiftsSnap.docs) {
            const sd = sDoc.data() || {};
            const startMins = parseShiftMinutes(sd.startTime);
            const endMins = parseShiftMinutes(sd.endTime);
            if (startMins !== null && endMins !== null) {
                const earlyWindow = cfg.early_arrival_minutes || 15;
                const lateWindow = cfg.very_late_threshold_minutes || 60;
                if (currentMins >= startMins - earlyWindow && currentMins <= startMins + lateWindow) {
                    matchedShift = { id: sDoc.id, ...sd };
                    break;
                }
                if (!matchedShift) {
                    matchedShift = { id: sDoc.id, ...sd };
                }
            }
        }

        let status = "present";
        let lateMinutes = 0;
        const hasSchedule = Boolean(matchedShift && matchedShift.startTime);

        if (!hasSchedule) {
            const allowUnscheduled = cfg.allow_unscheduled !== undefined
                ? Boolean(cfg.allow_unscheduled)
                : (cfg.allow_unscheduled_clock_in !== undefined ? Boolean(cfg.allow_unscheduled_clock_in) : true);
            if (!allowUnscheduled) {
                throw new HttpsError("failed-precondition", "Staff member is not scheduled for today and unscheduled arrivals are disabled.");
            }
            status = "unscheduled_present";
        } else {
            const startMins = parseShiftMinutes(matchedShift.startTime);
            const gracePeriod = cfg.grace_period_minutes || 10;
            const earlyArrival = cfg.early_arrival_minutes || 15;
            const diff = currentMins - startMins;

            if (diff < -earlyArrival) {
                status = "early";
            } else if (diff <= gracePeriod) {
                status = "present";
            } else if (diff <= (cfg.very_late_threshold_minutes || 60)) {
                status = "late";
                lateMinutes = Math.max(0, diff - gracePeriod);
            } else {
                status = "very_late";
                lateMinutes = Math.max(0, diff - gracePeriod);
            }
        }

        await db.runTransaction(async (transaction) => {
            const existing = await transaction.get(docRef);
            if (existing.exists) {
                const ed = existing.data() || {};
                if (ed.payrollLocked === true) {
                    throw new HttpsError("failed-precondition", "This attendance date is locked by payroll and cannot be modified.");
                }
                if (ed.status === "approved_leave" || ed.status === "unpaid_leave") {
                    throw new HttpsError("failed-precondition", "Approved leave exists for this date. Cancel the leave before clocking in.");
                }
                if (ed.clockIn && !ed.clockOut && ed.status !== "absent" && ed.status !== "rejected") {
                    throw new HttpsError("already-exists", "Staff member is already clocked in.");
                }
                if (ed.clockIn && ed.clockOut && ed.status !== "rejected") {
                    if (!cfg.allow_split_shifts) {
                        throw new HttpsError("failed-precondition", "A completed attendance record already exists for today. Split shifts are disabled.");
                    }
                    // Handle split shift session append
                    const sessions = Array.isArray(ed.sessions) ? [...ed.sessions] : [];
                    const newSessionIndex = sessions.length + 1;
                    sessions.push({
                        sessionIndex: newSessionIndex,
                        clockIn: Timestamp.fromDate(nowQatar.toJSDate()),
                        clockOut: null,
                        totalHoursWorked: 0.0,
                        lateMinutes,
                        earlyLeaveMinutes: 0,
                        overtimeMinutes: 0,
                        status,
                        branchId: requestedBranchId,
                    });

                    transaction.update(docRef, {
                        clockOut: null,
                        status,
                        isSplitShift: true,
                        activeSessionIndex: newSessionIndex,
                        activeClockIn: FieldValue.serverTimestamp(),
                        sessions,
                        isOnBreak: false,
                        lastUpdated: FieldValue.serverTimestamp(),
                        branchIds: FieldValue.arrayUnion(requestedBranchId),
                        ...(locationAudit ? { lastClockInLocation: locationAudit } : {}),
                    });
                    return;
                }
            }

            const staffName = targetStaffData.name || targetStaffData.fullName || targetStaffId;
            const staffEmail = targetStaffData.email || "";

            const record = {
                staffId: targetStaffId,
                staffEmail,
                staffName,
                branchIds: [requestedBranchId],
                branchId: requestedBranchId,
                date: todayDateStr,
                clockIn: FieldValue.serverTimestamp(),
                clockOut: null,
                status,
                lateMinutes,
                earlyLeaveMinutes: 0,
                overtimeMinutes: 0,
                totalHoursWorked: 0.0,
                scheduledStart: matchedShift ? (matchedShift.startTime || "") : "",
                scheduledEnd: matchedShift ? (matchedShift.endTime || "") : "",
                shiftId: matchedShift ? (matchedShift.id || "") : "",
                isApproved: hasSchedule,
                approvedBy: null,
                approvedAt: null,
                isAutoAbsent: false,
                isOnBreak: false,
                breaks: [],
                totalBreakMinutes: 0,
                sessions: [
                    {
                        sessionIndex: 1,
                        clockIn: Timestamp.fromDate(nowQatar.toJSDate()),
                        clockOut: null,
                        totalHoursWorked: 0.0,
                        lateMinutes,
                        earlyLeaveMinutes: 0,
                        overtimeMinutes: 0,
                        status,
                        branchId: requestedBranchId,
                    },
                ],
                payrollLocked: false,
                createdAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
                lastUpdated: FieldValue.serverTimestamp(),
                ...(locationAudit ? { lastClockInLocation: locationAudit } : {}),
            };

            transaction.set(docRef, record, { merge: true });
        });

        return { success: true, docId, status, date: todayDateStr };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 2. CLOCK OUT
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceClockOut = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        if (!callerStaff) {
            throw new HttpsError("permission-denied", "Staff record not found.");
        }

        const data = request.data || {};
        const docId = (data.attendanceDocId || data.docId || "").toString().trim();
        if (!docId) {
            throw new HttpsError("invalid-argument", "attendanceDocId is required for clock-out.");
        }

        const docRef = db.collection("attendance").doc(docId);
        const notes = (data.notes || "").toString().trim();

        // [BUG-ATT-1 FIX] Load config so we can use max_hours_per_day instead of hardcoding 16
        let clockOutCfg = { max_hours_per_day: 16 };
        try {
            const clockOutBranchId = (data.branchId || "").toString().trim();
            const cfgTarget = clockOutBranchId || "default";
            const cfgSnap = await db.collection("attendance_config").doc(cfgTarget).get();
            if (cfgSnap.exists) {
                clockOutCfg = { ...clockOutCfg, ...(cfgSnap.data() || {}) };
            } else {
                const defCfg = await db.collection("attendance_config").doc("default").get();
                if (defCfg.exists) clockOutCfg = { ...clockOutCfg, ...(defCfg.data() || {}) };
            }
        } catch (cfgErr) {
            logger.warn("[attendanceClockOut] Config load failed, using fallback maxHours=16:", cfgErr);
        }

        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) {
                throw new HttpsError("not-found", "Attendance record not found.");
            }

            const d = snap.data() || {};
            if (d.payrollLocked === true) {
                throw new HttpsError("failed-precondition", "This record is locked by payroll.");
            }
            if (d.clockOut !== null && d.clockOut !== undefined) {
                return; // Idempotent
            }
            if (!d.clockIn) {
                throw new HttpsError("failed-precondition", "Cannot clock out a record without a clock-in time.");
            }

            const targetStaffId = d.staffId || "";
            const isSelf = targetStaffId === callerStaff.id || (callerStaff.data?.email && targetStaffId === callerStaff.data.email);
            const branchId = d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "");

            if (!isSelf && !isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "You are not authorized to clock out this staff member.");
            }

            const clockInDate = d.activeClockIn ? d.activeClockIn.toDate() : d.clockIn.toDate();
            const nowQatar = DateTime.now().setZone("Asia/Qatar");
            const clockOutDate = nowQatar.toJSDate();

            // Auto-close open break if staff clocked out while on break
            let updatedBreaks = Array.isArray(d.breaks) ? [...d.breaks] : [];
            let additionalBreakMins = 0;
            if (d.isOnBreak === true && d.currentBreakStart) {
                const bStart = d.currentBreakStart.toDate();
                additionalBreakMins = Math.max(0, Math.round((clockOutDate - bStart) / 60000));
                updatedBreaks.push({
                    start: d.currentBreakStart,
                    end: Timestamp.fromDate(clockOutDate),
                    type: d.currentBreakType || "meal",
                    durationMinutes: additionalBreakMins,
                    note: "Auto-closed at clock-out",
                });
            }

            const totalBreakMinutes = updatedBreaks.reduce((acc, b) => acc + (b.durationMinutes || 0), 0);
            const rawDiffMs = Math.max(0, clockOutDate - clockInDate);
            const rawHours = rawDiffMs / 3600000;
            const breakHours = totalBreakMinutes / 60;
            let netHours = Math.max(0, rawHours - breakHours);

            const maxHours = Math.min(Math.max(parseInt(clockOutCfg.max_hours_per_day) || 16, 8), 24);
            let isSuspicious = false;
            let suspiciousReason = null;
            if (netHours > maxHours) {
                netHours = maxHours;
                isSuspicious = true;
                suspiciousReason = `Shift duration exceeded ${maxHours} hours.`;
            } else if (clockOutDate < clockInDate) {
                isSuspicious = true;
                suspiciousReason = "Clock-out timestamp is earlier than clock-in timestamp (inverted clocks).";
            } else if (rawDiffMs < 10 * 60 * 1000) {
                // IND-03: Clock-in and clock-out within 10 minutes
                isSuspicious = true;
                suspiciousReason = "Clock-in and clock-out occurred within 10 minutes.";
            }

            // Calculate overtime and early leave based on scheduled shift
            let earlyLeaveMinutes = 0;
            let overtimeMinutes = 0;
            let updatedStatus = isSuspicious ? "suspicious" : (d.status || "present");
            const scheduledEnd = d.scheduledEnd || "";

            if (scheduledEnd && !isSuspicious) {
                const endMins = parseShiftMinutes(scheduledEnd);
                if (endMins !== null) {
                    const clockOutMins = nowQatar.hour * 60 + nowQatar.minute;
                    const diffFromEnd = clockOutMins - endMins;
                    const overtimeTrigger = 10;

                    if (diffFromEnd < 0) {
                        earlyLeaveMinutes = Math.abs(diffFromEnd);
                        const wasLate = updatedStatus === "late" || updatedStatus === "very_late";
                        updatedStatus = wasLate ? "partial_shift" : "early_leave";
                    } else if (diffFromEnd > overtimeTrigger) {
                        // Crucial fix: Deduct break time taken after shift end from overtime
                        const overtimeCandidate = diffFromEnd - overtimeTrigger;
                        overtimeMinutes = Math.max(0, overtimeCandidate - additionalBreakMins);
                        if (!isSuspicious) updatedStatus = "overtime";
                    }
                }
            }

            const outLat = typeof data.latitude === "number"
                ? data.latitude
                : (typeof data.lat === "number" ? data.lat : null);
            const outLng = typeof data.longitude === "number"
                ? data.longitude
                : (typeof data.lng === "number" ? data.lng : null);
            const updates = {
                clockOut: FieldValue.serverTimestamp(),
                totalHoursWorked: Math.round(netHours * 100) / 100,
                breaks: updatedBreaks,
                totalBreakMinutes,
                isOnBreak: false,
                isSuspicious,
                ...(suspiciousReason ? { suspiciousReason } : {}),
                earlyLeaveMinutes,
                overtimeMinutes,
                status: isSuspicious ? "suspicious" : updatedStatus,
                ...(outLat !== null && outLng !== null
                    ? {
                          lastClockOutLocation: {
                              lat: outLat,
                              lng: outLng,
                              accuracy: typeof data.accuracy === "number" ? data.accuracy : null,
                              validatedAt: FieldValue.serverTimestamp(),
                          },
                      }
                    : {}),
                lastUpdated: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            };
            if (notes) updates.notes = notes;

            transaction.update(docRef, updates);
        });

        return { success: true, docId };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 3. START / END BREAK
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceStartBreak = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.attendanceDocId || data.docId || "").toString().trim();
        const breakType = (data.breakType || "meal").toString().trim();
        const note = (data.note || "").toString().trim();

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            if (d.payrollLocked) throw new HttpsError("failed-precondition", "Record is locked by payroll.");
            if (d.clockOut) throw new HttpsError("failed-precondition", "Staff is already clocked out.");
            if (d.isOnBreak) throw new HttpsError("failed-precondition", "Staff is already on break.");

            transaction.update(docRef, {
                isOnBreak: true,
                currentBreakStart: FieldValue.serverTimestamp(),
                currentBreakType: breakType,
                ...(note ? { currentBreakNote: note } : {}),
                lastUpdated: FieldValue.serverTimestamp(),
            });
        });

        return { success: true, docId };
    });

    exports.attendanceEndBreak = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.attendanceDocId || data.docId || "").toString().trim();

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            if (d.payrollLocked) throw new HttpsError("failed-precondition", "Record is locked by payroll.");
            if (!d.isOnBreak || !d.currentBreakStart) {
                throw new HttpsError("failed-precondition", "Staff is not currently on a break.");
            }

            const now = DateTime.now().setZone("Asia/Qatar").toJSDate();
            const bStart = d.currentBreakStart.toDate();
            const durationMinutes = Math.max(1, Math.round((now - bStart) / 60000));

            const breaks = Array.isArray(d.breaks) ? [...d.breaks] : [];
            breaks.push({
                start: d.currentBreakStart,
                end: Timestamp.fromDate(now),
                type: d.currentBreakType || "meal",
                durationMinutes,
                note: d.currentBreakNote || "",
            });

            const totalBreakMinutes = breaks.reduce((acc, b) => acc + (b.durationMinutes || 0), 0);

            transaction.update(docRef, {
                isOnBreak: false,
                currentBreakStart: FieldValue.delete(),
                currentBreakType: FieldValue.delete(),
                currentBreakNote: FieldValue.delete(),
                breaks,
                totalBreakMinutes,
                lastUpdated: FieldValue.serverTimestamp(),
            });
        });

        return { success: true, docId };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 4. APPROVE / REJECT UNSCHEDULED ARRIVAL
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceApproveUnscheduled = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || "").toString().trim();
        const note = (data.note || "").toString().trim();

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            if (d.payrollLocked) throw new HttpsError("failed-precondition", "Record is locked by payroll.");

            const branchId = d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "");
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager permission required for this branch.");
            }

            const callerEmail = request.auth.token?.email || callerStaff.id;
            const updates = {
                isApproved: true,
                approvedBy: callerEmail,
                approvedAt: FieldValue.serverTimestamp(),
                status: "present",
                priorStatus: d.status || "unscheduled_present",
                lastUpdated: FieldValue.serverTimestamp(),
            };
            if (note) updates.note = note;

            transaction.update(docRef, updates);

            // Append to audit trail in subcollection AND top-level collection (IND-05)
            const auditRef = docRef.collection("audit_trail").doc();
            const auditData = {
                attendanceDocId: docId,
                staffId: d.staffId || "",
                branchId: branchId,
                action: "approve_unscheduled",
                actor: callerEmail,
                timestamp: FieldValue.serverTimestamp(),
                reason: note || "Manager approval of unscheduled attendance",
                previousStatus: d.status,
                newStatus: "present",
            };
            transaction.set(auditRef, auditData);
            const globalAuditRef = db.collection("attendance_audit_logs").doc();
            transaction.set(globalAuditRef, auditData);
        });

        return { success: true, docId };
    });

    exports.attendanceRejectUnscheduled = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || "").toString().trim();
        const note = (data.note || data.reason || "").toString().trim();

        if (!note) {
            throw new HttpsError("invalid-argument", "A reason is mandatory when rejecting unscheduled attendance.");
        }

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            if (d.payrollLocked) throw new HttpsError("failed-precondition", "Record is locked by payroll.");

            const branchId = d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "");
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager permission required for this branch.");
            }

            const callerEmail = request.auth.token?.email || callerStaff.id;
            transaction.update(docRef, {
                isApproved: false,
                rejectedBy: callerEmail,
                rejectedAt: FieldValue.serverTimestamp(),
                status: "rejected",
                priorStatus: d.status || "unscheduled_present",
                rejectionReason: note,
                totalHoursWorked: 0.0,
                overtimeMinutes: 0,
                lastUpdated: FieldValue.serverTimestamp(),
            });

            const auditRef = docRef.collection("audit_trail").doc();
            const auditData = {
                attendanceDocId: docId,
                staffId: d.staffId || "",
                branchId: branchId,
                action: "reject_unscheduled",
                actor: callerEmail,
                timestamp: FieldValue.serverTimestamp(),
                reason: note,
                previousStatus: d.status,
                newStatus: "rejected",
            };
            transaction.set(auditRef, auditData);
            const globalAuditRef = db.collection("attendance_audit_logs").doc();
            transaction.set(globalAuditRef, auditData);
        });

        return { success: true, docId };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 5. REGULARIZE ATTENDANCE RECORD
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceRegularize = onCall(runtimeOptions, async (request) => {
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || "").toString().trim();
        const reason = (data.reason || "").toString().trim();

        if (!reason) {
            throw new HttpsError("invalid-argument", "A mandatory reason must be provided to regularize an attendance record.");
        }

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const original = snap.data() || {};
            if (original.payrollLocked) {
                throw new HttpsError("failed-precondition", "This attendance record is already locked by payroll.");
            }

            const branchId = original.branchId || (Array.isArray(original.branchIds) ? original.branchIds[0] : "");
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager authorization required to regularize attendance.");
            }

            const callerEmail = request.auth.token?.email || callerStaff.id;
            const newStatus = data.newStatus || original.status || "present";
            const newHours = typeof data.newHoursWorked === "number" ? data.newHoursWorked : original.totalHoursWorked || 0.0;
            const newOvertime = typeof data.newOvertimeMinutes === "number" ? data.newOvertimeMinutes : original.overtimeMinutes || 0;
            const newLate = typeof data.newLateMinutes === "number" ? data.newLateMinutes : original.lateMinutes || 0;

            const updates = {
                status: newStatus,
                totalHoursWorked: newHours,
                overtimeMinutes: newOvertime,
                lateMinutes: newLate,
                regularizedBy: callerEmail,
                regularizedAt: FieldValue.serverTimestamp(),
                regularizationReason: reason,
                isApproved: true,
                isSuspicious: false,
                lastUpdated: FieldValue.serverTimestamp(),
            };

            if (data.newNote) updates.note = data.newNote;

            transaction.update(docRef, updates);

            // Write immutable audit trail in subcollection AND top-level collection (IND-05)
            const auditRef = docRef.collection("audit_trail").doc();
            const auditData = {
                attendanceDocId: docId,
                staffId: original.staffId || "",
                branchId: branchId,
                action: "regularize",
                actor: callerEmail,
                timestamp: FieldValue.serverTimestamp(),
                reason,
                originalValues: {
                    status: original.status,
                    totalHoursWorked: original.totalHoursWorked,
                    overtimeMinutes: original.overtimeMinutes,
                    lateMinutes: original.lateMinutes,
                },
                newValues: {
                    status: newStatus,
                    totalHoursWorked: newHours,
                    overtimeMinutes: newOvertime,
                    lateMinutes: newLate,
                },
            };
            transaction.set(auditRef, auditData);
            const globalAuditRef = db.collection("attendance_audit_logs").doc();
            transaction.set(globalAuditRef, auditData);
        });

        return { success: true, docId };
    });
}

module.exports = { registerAttendanceFunctions };
