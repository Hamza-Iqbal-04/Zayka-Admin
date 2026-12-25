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
        requireServerFunctionFeature,
    } = deps;

    async function guardFeature(actionName) {
        if (typeof requireServerFunctionFeature === "function") {
            await requireServerFunctionFeature(actionName);
        }
    }

    const runtimeOptions = Object.freeze({
        region: GCP_LOCATION || "us-central1",
        maxInstances: 20,
    });

    const DEFAULT_ATTENDANCE_CONFIG = Object.freeze({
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
    });

    const ALLOWLISTED_ATTENDANCE_STATUSES = new Set([
        "present",
        "early",
        "late",
        "very_late",
        "early_leave",
        "partial_shift",
        "overtime",
        "absent",
        "unscheduled_present",
        "approved_leave",
        "unpaid_leave",
        "half_day",
        "remote",
        "holiday",
        "off",
        "rest_day",
        "sick_leave",
        "rejected",
        "regularized",
        "suspicious",
        "auto_closed",
    ]);

    const NON_LOCKING_PAYROLL_STATUSES = new Set([
        "cancelled",
        "voided",
        "deleted",
        "reopened",
        "unlocked",
        "draft",
    ]);

    const LOCKING_PAYROLL_STATUSES = new Set([
        "approved",
        "locked",
        "paid",
        "finalized",
        "completed",
        "manager_review_required",
    ]);

    function isTruthyFlag(val) {
        if (val === true) return true;
        if (typeof val === "number") return val !== 0;
        if (typeof val === "string") {
            return /^(true|yes|1)$/i.test(val.trim());
        }
        return false;
    }

    function numCfg(val, fallback) {
        if (val === undefined || val === null || val === "") return fallback;
        const n = Number(val);
        return Number.isFinite(n) ? n : fallback;
    }

    function parseCoord(val) {
        if (val === undefined || val === null || val === "") return null;
        const n = Number(val);
        return Number.isFinite(n) ? n : NaN;
    }

    function isPayrollLockedData(data) {
        if (!data) return false;
        if (data.payrollLocked === true) return true;
        const runId = (data.payrollRunId || "").toString().trim();
        const periodKey = (data.payrollPeriodKey || "").toString().trim();
        return runId.length > 0 || periodKey.length > 0;
    }

    async function assertNotPayrollLocked(transaction, recordData, dateStr, branchId) {
        if (isPayrollLockedData(recordData)) {
            throw new HttpsError(
                "failed-precondition",
                "This attendance record is locked by payroll and cannot be modified."
            );
        }
        const normalizedDate = (dateStr || "").toString().trim().split("T")[0];
        const normalizedBranch = (branchId || "").toString().trim();
        if (!normalizedDate || !normalizedBranch) return;

        const runsQuery = db
            .collection("payroll_runs")
            .where("branchIds", "array-contains-any", [normalizedBranch, "all", "*"])
            .limit(200);
        const runsSnap = await transaction.get(runsQuery);
        for (const runDoc of runsSnap.docs) {
            const rd = runDoc.data() || {};
            const st = (rd.status || "").toString().toLowerCase().trim();
            if (NON_LOCKING_PAYROLL_STATUSES.has(st)) continue;
            const isLockedRun = rd.isLocked === true || LOCKING_PAYROLL_STATUSES.has(st);
            if (!isLockedRun) continue;
            const startDate = (rd.startDate || "").toString().trim().split("T")[0];
            const endDate = (rd.endDate || "").toString().trim().split("T")[0];
            if (startDate && endDate && normalizedDate >= startDate && normalizedDate <= endDate) {
                throw new HttpsError(
                    "failed-precondition",
                    `Attendance date ${normalizedDate} is covered by locked payroll run ${runDoc.id}. Reopen that payroll run before making changes.`
                );
            }
        }
    }

    async function loadBranchAttendanceConfig(branchId, transaction = null) {
        const cfg = { ...DEFAULT_ATTENDANCE_CONFIG };
        const cleanBranchId = (branchId || "").toString().trim();
        try {
            if (cleanBranchId) {
                const branchRef = db.collection("attendance_config").doc(cleanBranchId);
                const branchSnap = transaction ? await transaction.get(branchRef) : await branchRef.get();
                if (branchSnap.exists) {
                    return { ...cfg, ...(branchSnap.data() || {}) };
                }
            }
            const defRef = db.collection("attendance_config").doc("default");
            const defSnap = transaction ? await transaction.get(defRef) : await defRef.get();
            if (defSnap.exists) {
                return { ...cfg, ...(defSnap.data() || {}) };
            }
        } catch (err) {
            logger.warn("[attendance] Failed to load config, using defaults:", err);
        }
        return cfg;
    }

    function parseDateTimeInput(raw, zone = "Asia/Qatar") {
        if (raw === undefined || raw === null || raw === "") return null;
        let dt = null;
        if (typeof raw.toDate === "function") {
            dt = DateTime.fromJSDate(raw.toDate()).setZone(zone);
        } else if (raw instanceof Date) {
            dt = DateTime.fromJSDate(raw).setZone(zone);
        } else if (typeof raw === "number") {
            if (!Number.isFinite(raw)) return null;
            dt = DateTime.fromMillis(raw).setZone(zone);
        } else if (typeof raw === "string") {
            const trimmed = raw.trim();
            if (!trimmed) return null;
            dt = DateTime.fromISO(trimmed, { zone });
            if (!dt.isValid) {
                const asNum = Number(trimmed);
                if (Number.isFinite(asNum)) {
                    dt = DateTime.fromMillis(asNum).setZone(zone);
                } else {
                    const jsDate = new Date(trimmed);
                    if (!Number.isNaN(jsDate.getTime())) {
                        dt = DateTime.fromJSDate(jsDate).setZone(zone);
                    }
                }
            }
        }
        return dt && dt.isValid ? dt : null;
    }

    function isSelfForRecord(callerStaff, auth, targetStaffId) {
        const cleanTarget = (targetStaffId || "").toString().trim();
        if (!cleanTarget) return false;
        const targetLower = cleanTarget.toLowerCase();
        const callerUid = (auth?.uid || "").toString().trim();
        const tokenEmail = (auth?.token?.email || "").toString().trim().toLowerCase();
        const staffEmail = (callerStaff?.data?.email || "").toString().trim().toLowerCase();
        return (
            cleanTarget === callerStaff?.id ||
            (callerUid && cleanTarget === callerUid) ||
            (tokenEmail && targetLower === tokenEmail) ||
            (staffEmail && targetLower === staffEmail)
        );
    }

    function assertFiniteInRange(value, min, max, fieldName) {
        if (typeof value !== "number" || !Number.isFinite(value) || value < min || value > max) {
            throw new HttpsError(
                "invalid-argument",
                `${fieldName} must be a finite number between ${min} and ${max}.`
            );
        }
        return value;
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
        return ["super_admin", "superadmin", "dev_admin", "devadmin", "admin", "owner", "developer", "master"].includes(role);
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
        if (isNaN(h) || isNaN(m) || h < 0 || h > 23 || m < 0 || m > 59) return null;
        return h * 60 + m;
    }

    function isOvernightShift(startTimeStr, endTimeStr) {
        const startMins = parseShiftMinutes(startTimeStr);
        const endMins = parseShiftMinutes(endTimeStr);
        if (startMins === null || endMins === null) return false;
        return endMins < startMins;
    }

    function timeOnDate(refDt, timeStr) {
        const mins = parseShiftMinutes(timeStr);
        if (mins === null || !refDt || !refDt.isValid) return null;
        return refDt.set({ hour: Math.floor(mins / 60), minute: mins % 60, second: 0, millisecond: 0 });
    }

    function shiftEndOnDate(clockInDt, scheduledStart, scheduledEnd) {
        let shiftEnd = timeOnDate(clockInDt, scheduledEnd);
        if (!shiftEnd) return null;
        const startMins = parseShiftMinutes(scheduledStart);
        const endMins = parseShiftMinutes(scheduledEnd);
        if (startMins !== null && endMins !== null && endMins < startMins) {
            const clockInMins = clockInDt.hour * 60 + clockInDt.minute;
            // If clock-in already occurred after midnight in the tail of the overnight shift,
            // shiftEnd is on the same calendar date as clockInDt (do not add +1 day).
            if (clockInMins < startMins && clockInMins <= endMins + 180) {
                return shiftEnd;
            }
            shiftEnd = shiftEnd.plus({ days: 1 });
        }
        return shiftEnd;
    }

    function shiftStartOnDate(clockInDt, scheduledStart, scheduledEnd) {
        let shiftStart = timeOnDate(clockInDt, scheduledStart);
        if (!shiftStart) return null;
        const startMins = parseShiftMinutes(scheduledStart);
        const endMins = parseShiftMinutes(scheduledEnd);
        if (startMins !== null && endMins !== null && endMins < startMins) {
            const clockInMins = clockInDt.hour * 60 + clockInDt.minute;
            if (clockInMins < startMins && clockInMins <= endMins + 180) {
                shiftStart = shiftStart.minus({ days: 1 });
            }
        }
        return shiftStart;
    }

    function parseBoundedOfflinePunchTime(raw, serverNowQatar, fieldName = "offlineQueuedPunchTime") {
        if (raw === undefined || raw === null || raw === "") return null;
        const parsedPunch = parseDateTimeInput(raw, "Asia/Qatar");
        if (!parsedPunch) {
            throw new HttpsError("invalid-argument", `${fieldName} must be a valid ISO timestamp or epoch milliseconds.`);
        }
        if (parsedPunch > serverNowQatar.plus({ minutes: 5 })) {
            throw new HttpsError("failed-precondition", "Offline punch timestamp cannot be more than 5 minutes in the future.");
        }
        if (parsedPunch < serverNowQatar.minus({ hours: 72 })) {
            throw new HttpsError("failed-precondition", "Offline punch timestamp is older than 72 hours and requires manager regularization.");
        }
        return parsedPunch;
    }

    function computeScheduleMetrics({ clockInDt, clockOutDt, scheduledStart, scheduledEnd, cfg, breakMinutes = 0 }) {
        const gracePeriod = numCfg(cfg.grace_period_minutes, 10);
        const earlyArrival = numCfg(cfg.early_arrival_minutes, 15);
        const veryLateThreshold = numCfg(cfg.very_late_threshold_minutes, 60);
        const overtimeTrigger = numCfg(cfg.overtime_trigger_minutes, 10);

        let lateMinutes = 0;
        let earlyLeaveMinutes = 0;
        let overtimeMinutes = 0;
        let status = "present";
        const shiftStart = scheduledStart && clockInDt
            ? shiftStartOnDate(clockInDt, scheduledStart, scheduledEnd)
            : null;

        if (shiftStart) {
            const diffIn = Math.round(clockInDt.diff(shiftStart, "minutes").minutes);
            if (diffIn < -earlyArrival) {
                status = "early";
            } else if (diffIn <= gracePeriod) {
                status = "present";
            } else if (diffIn <= veryLateThreshold) {
                status = "late";
                lateMinutes = Math.max(0, diffIn - gracePeriod);
            } else {
                status = "very_late";
                lateMinutes = Math.max(0, diffIn - gracePeriod);
            }
        }

        if (scheduledEnd && clockInDt && clockOutDt) {
            const shiftEnd = shiftEndOnDate(clockInDt, scheduledStart, scheduledEnd);
            if (shiftEnd) {
                const diffFromEnd = Math.round(clockOutDt.diff(shiftEnd, "minutes").minutes);
                if (diffFromEnd < 0) {
                    earlyLeaveMinutes = Math.abs(diffFromEnd);
                    const wasLate = status === "late" || status === "very_late";
                    status = wasLate ? "partial_shift" : "early_leave";
                } else if (diffFromEnd > overtimeTrigger) {
                    const overtimeCandidate = diffFromEnd - overtimeTrigger;
                    if (shiftStart) {
                        const scheduledDurationMinutes = Math.max(0, Math.round(shiftEnd.diff(shiftStart, "minutes").minutes));
                        const actualWorkedMinutes = Math.max(0, Math.round(clockOutDt.diff(clockInDt, "minutes").minutes) - numCfg(breakMinutes, 0));
                        const netExcessMinutes = actualWorkedMinutes - scheduledDurationMinutes;
                        if (netExcessMinutes > 0) {
                            overtimeMinutes = Math.min(overtimeCandidate, netExcessMinutes);
                            status = "overtime";
                        }
                    } else {
                        overtimeMinutes = overtimeCandidate;
                        status = "overtime";
                    }
                }
            }
        }

        return { lateMinutes, earlyLeaveMinutes, overtimeMinutes, status };
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 1. CLOCK IN
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceClockIn = onCall(runtimeOptions, async (request) => {
        await guardFeature("attendanceClockIn");
        const callerStaff = await getCallerStaff(request);
        if (!callerStaff) {
            throw new HttpsError("permission-denied", "Staff record not found for authenticated user.");
        }

        const data = request.data || {};
        const rawTargetStaffId = (data.staffId || callerStaff.id || "").toString().trim();
        const isSelf = isSelfForRecord(callerStaff, request.auth, rawTargetStaffId);
        // Canonicalize self clock-in to callerStaff.id so doc IDs cannot fragment across UID/email/docId
        const targetStaffId = isSelf ? callerStaff.id : rawTargetStaffId;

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
            if (!isTruthyFlag(targetStaffData.isActive)) {
                throw new HttpsError("failed-precondition", "Cannot clock in an inactive staff member.");
            }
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
        const cfg = await loadBranchAttendanceConfig(requestedBranchId);

        // Offline replay handling (bounded: reject future > 5m or stale > 72h)
        const serverNowQatar = DateTime.now().setZone("Asia/Qatar");
        const parsedOfflinePunch = parseBoundedOfflinePunchTime(
            data.offlineQueuedPunchTime,
            serverNowQatar,
            "offlineQueuedPunchTime"
        );
        const isOfflineReplay = Boolean(parsedOfflinePunch);
        const nowQatar = parsedOfflinePunch || serverNowQatar;

        // Validate optional terminal & photo audit metadata (reject oversized/malformed values)
        const terminalDeviceId = typeof data.terminalDeviceId === "string"
            ? data.terminalDeviceId.trim().slice(0, 128)
            : "";
        let photoAuditUrl = "";
        if (data.photoAuditUrl !== undefined && data.photoAuditUrl !== null && String(data.photoAuditUrl).trim() !== "") {
            const candidateUrl = String(data.photoAuditUrl).trim();
            if (candidateUrl.length > 1024 || (!candidateUrl.startsWith("https://") && !candidateUrl.startsWith("gs://"))) {
                throw new HttpsError("invalid-argument", "photoAuditUrl must be a valid https:// or gs:// URL.");
            }
            photoAuditUrl = candidateUrl;
        }

        // Geofencing verification (accept both latitude/longitude and legacy lat/lng)
        const rawLat = data.latitude !== undefined ? data.latitude : data.lat;
        const rawLng = data.longitude !== undefined ? data.longitude : data.lng;
        const lat = parseCoord(rawLat);
        const lng = parseCoord(rawLng);
        if (Number.isNaN(lat) || Number.isNaN(lng)) {
            throw new HttpsError("invalid-argument", "Latitude and longitude must be finite numbers.");
        }
        if ((lat === null) !== (lng === null)) {
            throw new HttpsError("invalid-argument", "Both latitude and longitude must be provided together.");
        }
        if (lat !== null && (lat < -90 || lat > 90)) {
            throw new HttpsError("invalid-argument", "Latitude must be between -90 and 90.");
        }
        if (lng !== null && (lng < -180 || lng > 180)) {
            throw new HttpsError("invalid-argument", "Longitude must be between -180 and 180.");
        }

        let accuracy = null;
        if (data.accuracy !== undefined && data.accuracy !== null && data.accuracy !== "") {
            const parsedAcc = Number(data.accuracy);
            if (!Number.isFinite(parsedAcc) || parsedAcc < 0) {
                throw new HttpsError("invalid-argument", "GPS accuracy must be a non-negative finite number.");
            }
            accuracy = parsedAcc;
        }

        const isStrictGeofence =
            cfg.geofence_validation_mode === "strict" ||
            cfg.geofence_validation_mode === "strict_geofence";
        let locationAudit = null;

        if (isStrictGeofence) {
            if (data.isMocked === true) {
                throw new HttpsError("failed-precondition", "Mock location detected. Attendance action blocked.");
            }
            if (lat === null || lng === null) {
                throw new HttpsError("failed-precondition", "Geolocation is strictly required to clock in at this branch. Please enable GPS permissions.");
            }
            if (accuracy !== null && accuracy > 150) {
                throw new HttpsError("failed-precondition", `GPS accuracy is too low (${Math.round(accuracy)}m). Move to an open area and retry (max 150m).`);
            }

            // Lookup branch coordinates (fail closed in strict mode if missing/invalid)
            const bSnap = await db.collection("Branch").doc(requestedBranchId).get();
            if (!bSnap.exists) {
                throw new HttpsError("failed-precondition", "Branch record not found for strict geofence validation.");
            }
            const bd = bSnap.data() || {};
            const geo = bd.address?.geolocation || bd.geolocation;
            const branchLat = parseCoord(geo?.latitude ?? geo?.lat);
            const branchLng = parseCoord(geo?.longitude ?? geo?.lng);

            if (
                branchLat === null ||
                branchLng === null ||
                Number.isNaN(branchLat) ||
                Number.isNaN(branchLng) ||
                branchLat < -90 ||
                branchLat > 90 ||
                branchLng < -180 ||
                branchLng > 180
            ) {
                throw new HttpsError(
                    "failed-precondition",
                    "Branch geofence coordinates are missing or invalid. Strict geofencing is enabled — contact an administrator."
                );
            }

            const dist = calculateHaversineDistanceMeters(lat, lng, branchLat, branchLng);
            const radiusMeters = numCfg(cfg.geofence_radius_meters, 100);
            const graceBandMeters = numCfg(cfg.geofence_grace_band_meters, 50);
            const allowedRadius = radiusMeters + graceBandMeters;
            const isInside = dist <= allowedRadius;

            locationAudit = {
                lat,
                lng,
                accuracy,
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
        } else if (lat !== null && lng !== null) {
            locationAudit = {
                lat,
                lng,
                accuracy,
                validatedAt: FieldValue.serverTimestamp(),
            };
        }

        // Schedule lookup (include previousDow for overnight shifts crossing midnight)
        const dayOfWeek = nowQatar.weekday; // 1 (Mon) to 7 (Sun)
        const previousDow = dayOfWeek === 1 ? 7 : dayOfWeek - 1;
        const shiftsSnap = await db.collection("shifts")
            .where("staffId", "==", targetStaffId)
            .where("dayOfWeek", "in", [dayOfWeek, previousDow])
            .where("isOff", "==", false)
            .get();

        const gracePeriod = numCfg(cfg.grace_period_minutes, 10);
        const earlyArrival = numCfg(cfg.early_arrival_minutes, 15);
        const veryLateThreshold = numCfg(cfg.very_late_threshold_minutes, 60);
        const currentMins = nowQatar.hour * 60 + nowQatar.minute;

        let matchedShift = null;
        let matchedShiftDate = nowQatar.startOf("day");

        // 1. First check previousDow overnight shifts still in progress
        for (const sDoc of shiftsSnap.docs) {
            const sd = sDoc.data() || {};
            if (sd.dayOfWeek !== previousDow) continue;
            if (!isOvernightShift(sd.startTime, sd.endTime)) continue;
            const prevDay = nowQatar.startOf("day").minus({ days: 1 });
            const prevEnd = shiftEndOnDate(prevDay, sd.startTime, sd.endTime);
            if (prevEnd && nowQatar <= prevEnd.plus({ minutes: Math.max(60, veryLateThreshold) })) {
                const shiftBranches = Array.isArray(sd.branchIds) ? sd.branchIds.map(String) : [];
                if (shiftBranches.length > 0 && !shiftBranches.includes(requestedBranchId)) {
                    if (!matchedShift) {
                        matchedShift = { id: sDoc.id, ...sd };
                        matchedShiftDate = prevDay;
                    }
                    continue;
                }
                matchedShift = { id: sDoc.id, ...sd };
                matchedShiftDate = prevDay;
                break;
            }
        }

        // 2. Otherwise check today's shifts
        if (!matchedShift) {
            for (const sDoc of shiftsSnap.docs) {
                const sd = sDoc.data() || {};
                if (sd.dayOfWeek !== dayOfWeek) continue;
                const startMins = parseShiftMinutes(sd.startTime);
                const endMins = parseShiftMinutes(sd.endTime);
                if (startMins === null || endMins === null) continue;
                if (currentMins >= startMins - earlyArrival && currentMins <= startMins + veryLateThreshold) {
                    matchedShift = { id: sDoc.id, ...sd };
                    matchedShiftDate = nowQatar.startOf("day");
                    break;
                }
                if (!matchedShift) {
                    matchedShift = { id: sDoc.id, ...sd };
                    matchedShiftDate = nowQatar.startOf("day");
                }
            }
        }

        const todayDateStr = matchedShiftDate.toFormat("yyyy-MM-dd");
        const docId = `attendance_${safeDocIdSegment(targetStaffId)}_${todayDateStr}`;
        const docRef = db.collection("attendance").doc(docId);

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
            const shiftStartDt = timeOnDate(matchedShiftDate, matchedShift.startTime);
            const diff = shiftStartDt
                ? Math.round(nowQatar.diff(shiftStartDt, "minutes").minutes)
                : currentMins - parseShiftMinutes(matchedShift.startTime);

            if (diff < -earlyArrival) {
                status = "early";
            } else if (diff <= gracePeriod) {
                status = "present";
            } else if (diff <= veryLateThreshold) {
                status = "late";
                lateMinutes = Math.max(0, diff - gracePeriod);
            } else {
                status = "very_late";
                lateMinutes = Math.max(0, diff - gracePeriod);
            }
        }

        const punchTimestamp = Timestamp.fromDate(nowQatar.toJSDate());
        const clockInValue = isOfflineReplay ? punchTimestamp : FieldValue.serverTimestamp();

        await db.runTransaction(async (transaction) => {
            const existing = await transaction.get(docRef);
            const existingData = existing.exists ? (existing.data() || {}) : null;
            await assertNotPayrollLocked(transaction, existingData, todayDateStr, requestedBranchId);

            if (existing.exists) {
                const ed = existingData;
                if (ed.status === "approved_leave" || ed.status === "unpaid_leave") {
                    throw new HttpsError("failed-precondition", "Approved leave exists for this date. Cancel the leave before clocking in.");
                }
                if (ed.clockIn && !ed.clockOut && ed.status !== "absent" && ed.status !== "rejected") {
                    throw new HttpsError("already-exists", "Staff member is already clocked in.");
                }
                if (ed.clockIn && ed.clockOut && ed.status !== "absent" && ed.status !== "rejected") {
                    if (!cfg.allow_split_shifts) {
                        throw new HttpsError("failed-precondition", "A completed attendance record already exists for today. Split shifts are disabled.");
                    }
                    // Handle split shift session append
                    const sessions = Array.isArray(ed.sessions) ? ed.sessions.map((s) => ({ ...s })) : [];
                    const newSessionIndex = sessions.length + 1;
                    sessions.push({
                        sessionIndex: newSessionIndex,
                        clockIn: punchTimestamp,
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
                        activeClockIn: clockInValue,
                        sessions,
                        isOnBreak: false,
                        isSuspicious: false,
                        suspiciousReason: FieldValue.delete(),
                        rejectionReason: FieldValue.delete(),
                        rejectedBy: FieldValue.delete(),
                        rejectedAt: FieldValue.delete(),
                        requiresReview: false,
                        isAutoClosed: false,
                        autoClosedAt: FieldValue.delete(),
                        autoCloseReason: FieldValue.delete(),
                        lastUpdated: FieldValue.serverTimestamp(),
                        updatedAt: FieldValue.serverTimestamp(),
                        branchIds: FieldValue.arrayUnion(requestedBranchId),
                        ...(isOfflineReplay ? {
                            receivedAt: FieldValue.serverTimestamp(),
                            isOfflineReplay: true,
                            offlineQueuedPunchTime: punchTimestamp,
                        } : {}),
                        ...(locationAudit ? { lastClockInLocation: locationAudit } : {}),
                        ...(terminalDeviceId ? { terminalDeviceId } : {}),
                        ...(photoAuditUrl ? { photoAuditUrl } : {}),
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
                clockIn: clockInValue,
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
                isAutoClosed: false,
                isSuspicious: false,
                requiresReview: false,
                // Clear any stale fields when overwriting absent/rejected records
                rejectionReason: FieldValue.delete(),
                rejectedBy: FieldValue.delete(),
                rejectedAt: FieldValue.delete(),
                suspiciousReason: FieldValue.delete(),
                autoClosedAt: FieldValue.delete(),
                autoCloseReason: FieldValue.delete(),
                priorStatus: FieldValue.delete(),
                isOnBreak: false,
                breaks: [],
                totalBreakMinutes: 0,
                sessions: [
                    {
                        sessionIndex: 1,
                        clockIn: punchTimestamp,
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
                ...(isOfflineReplay ? {
                    receivedAt: FieldValue.serverTimestamp(),
                    isOfflineReplay: true,
                    offlineQueuedPunchTime: punchTimestamp,
                } : {}),
                ...(locationAudit ? { lastClockInLocation: locationAudit } : {}),
                ...(terminalDeviceId ? { terminalDeviceId } : {}),
                ...(photoAuditUrl ? { photoAuditUrl } : {}),
            };

            transaction.set(docRef, record, { merge: true });
        });

        return { success: true, docId, status, date: todayDateStr, isOfflineReplay };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 2. CLOCK OUT
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceClockOut = onCall(runtimeOptions, async (request) => {
        await guardFeature("attendanceClockOut");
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
        const notes = (data.notes || data.note || "").toString().trim();

        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) {
                throw new HttpsError("not-found", "Attendance record not found.");
            }

            const d = snap.data() || {};
            const branchId = (d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "") || "").toString().trim();

            if (d.clockOut !== null && d.clockOut !== undefined) {
                return; // Idempotent
            }
            if (!d.clockIn) {
                throw new HttpsError("failed-precondition", "Cannot clock out a record without a clock-in time.");
            }

            const targetStaffId = d.staffId || "";
            const isSelf = isSelfForRecord(callerStaff, request.auth, targetStaffId);

            if (!isSelf && !isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "You are not authorized to clock out this staff member.");
            }

            // Read config from record's branchId and check payroll lock inside transaction (all reads before writes)
            const clockOutCfg = await loadBranchAttendanceConfig(branchId, transaction);
            await assertNotPayrollLocked(transaction, d, d.date || "", branchId);

            const activeClockInRaw = d.activeClockIn || d.clockIn;
            const clockInDate = typeof activeClockInRaw.toDate === "function"
                ? activeClockInRaw.toDate()
                : new Date(activeClockInRaw);
            const clockInDt = DateTime.fromJSDate(clockInDate).setZone("Asia/Qatar");
            const serverNowQatar = DateTime.now().setZone("Asia/Qatar");
            const parsedOfflineOut = parseBoundedOfflinePunchTime(
                data.offlineQueuedPunchTime !== undefined ? data.offlineQueuedPunchTime : data.clockOutAt,
                serverNowQatar,
                "offlineQueuedPunchTime"
            );
            const isOfflineReplay = Boolean(parsedOfflineOut);
            const nowQatar = parsedOfflineOut || serverNowQatar;
            const clockOutDate = nowQatar.toJSDate();
            const clockOutTs = Timestamp.fromDate(clockOutDate);

            // Auto-close open break if staff clocked out while on break
            let updatedBreaks = Array.isArray(d.breaks) ? d.breaks.map((b) => ({ ...b })) : [];
            let autoClosedBreakMins = 0;
            if (d.isOnBreak === true && d.currentBreakStart) {
                const bStart = typeof d.currentBreakStart.toDate === "function"
                    ? d.currentBreakStart.toDate()
                    : new Date(d.currentBreakStart);
                autoClosedBreakMins = Math.max(0, Math.round((clockOutDate - bStart) / 60000));
                updatedBreaks.push({
                    start: d.currentBreakStart,
                    end: clockOutTs,
                    type: d.currentBreakType || "meal",
                    durationMinutes: autoClosedBreakMins,
                    note: "Auto-closed at clock-out",
                });
            }

            // Deduct only this session's breaks (for split-shift accuracy)
            const sessionStartMs = clockInDate.getTime();
            let sessionBreakMinutes = 0;
            for (const b of updatedBreaks) {
                const dur = numCfg(b.durationMinutes, 0);
                if (b.start) {
                    const bStartDate = typeof b.start.toDate === "function" ? b.start.toDate() : new Date(b.start);
                    if (bStartDate.getTime() >= sessionStartMs - 60000) {
                        sessionBreakMinutes += dur;
                    }
                } else if (!d.isSplitShift) {
                    sessionBreakMinutes += dur;
                }
            }
            const totalBreakMinutes = updatedBreaks.reduce((acc, b) => acc + numCfg(b.durationMinutes, 0), 0);

            const signedDiffMs = clockOutDate - clockInDate;
            const rawDiffMs = Math.max(0, signedDiffMs);
            const rawHours = rawDiffMs / 3600000;
            const sessionNetHours = Math.max(0, Math.round((rawHours - sessionBreakMinutes / 60) * 100) / 100);

            const maxHours = Math.min(Math.max(numCfg(clockOutCfg.max_hours_per_day, 16), 8), 24);
            let isSuspicious = false;
            let suspiciousReason = null;
            if (signedDiffMs < 0) {
                isSuspicious = true;
                suspiciousReason = "Clock-out timestamp is earlier than clock-in timestamp (inverted clocks).";
            } else if (rawDiffMs < 10 * 60 * 1000) {
                // IND-03: Clock-in and clock-out within 10 minutes
                isSuspicious = true;
                suspiciousReason = "Clock-in and clock-out occurred within 10 minutes.";
            }

            // Calculate overtime and early leave using midnight-aware DateTime diffs
            let earlyLeaveMinutes = 0;
            let overtimeMinutes = 0;
            let updatedStatus = isSuspicious ? "suspicious" : (d.status || "present");
            const scheduledEnd = d.scheduledEnd || "";
            const scheduledStart = d.scheduledStart || "";

            if (scheduledEnd && !isSuspicious) {
                const shiftEndDt = shiftEndOnDate(clockInDt, scheduledStart, scheduledEnd);
                if (shiftEndDt) {
                    const diffFromEnd = Math.round(nowQatar.diff(shiftEndDt, "minutes").minutes);
                    const overtimeTrigger = numCfg(clockOutCfg.overtime_trigger_minutes, 10);

                    if (diffFromEnd < 0) {
                        earlyLeaveMinutes = Math.abs(diffFromEnd);
                        const wasLate = updatedStatus === "late" || updatedStatus === "very_late";
                        updatedStatus = wasLate ? "partial_shift" : "early_leave";
                    } else if (diffFromEnd > overtimeTrigger) {
                        // Gate overtime by net hours worked vs scheduled duration so late arrivals cannot earn fake OT
                        const shiftStartDt = shiftStartOnDate(clockInDt, scheduledStart, scheduledEnd);
                        const overtimeCandidate = Math.max(0, diffFromEnd - overtimeTrigger - autoClosedBreakMins);
                        if (shiftStartDt) {
                            const scheduledDurationMinutes = Math.max(0, Math.round(shiftEndDt.diff(shiftStartDt, "minutes").minutes));
                            const actualWorkedMinutes = Math.round(sessionNetHours * 60);
                            const netExcessMinutes = actualWorkedMinutes - scheduledDurationMinutes;
                            if (netExcessMinutes > 0 && overtimeCandidate > 0) {
                                overtimeMinutes = Math.min(overtimeCandidate, netExcessMinutes);
                                updatedStatus = "overtime";
                            }
                        } else if (overtimeCandidate > 0) {
                            overtimeMinutes = overtimeCandidate;
                            updatedStatus = "overtime";
                        }
                    }
                }
            }

            // Close active entry in sessions[] (shallow copy preserves Firestore Timestamps)
            let updatedSessions = Array.isArray(d.sessions) ? d.sessions.map((s) => ({ ...s })) : [];
            let cumulativeHours = sessionNetHours;
            if (updatedSessions.length > 0) {
                let activeIdx = -1;
                if (typeof d.activeSessionIndex === "number" && d.activeSessionIndex >= 1 && d.activeSessionIndex <= updatedSessions.length) {
                    const candidateIdx = d.activeSessionIndex - 1;
                    if (!updatedSessions[candidateIdx]?.clockOut) {
                        activeIdx = candidateIdx;
                    }
                }
                if (activeIdx === -1) {
                    for (let i = updatedSessions.length - 1; i >= 0; i--) {
                        if (!updatedSessions[i]?.clockOut) {
                            activeIdx = i;
                            break;
                        }
                    }
                }
                if (activeIdx !== -1) {
                    updatedSessions[activeIdx] = {
                        ...updatedSessions[activeIdx],
                        clockOut: clockOutTs,
                        totalHoursWorked: Math.min(sessionNetHours, maxHours),
                        totalBreakMinutes: sessionBreakMinutes,
                        earlyLeaveMinutes,
                        overtimeMinutes,
                        status: updatedStatus,
                    };
                }
                cumulativeHours = Math.round(
                    updatedSessions.reduce(
                        (acc, s) => acc + (typeof s?.totalHoursWorked === "number" && Number.isFinite(s.totalHoursWorked) ? s.totalHoursWorked : 0),
                        0
                    ) * 100
                ) / 100;
            }

            if (cumulativeHours > maxHours || sessionNetHours > maxHours) {
                cumulativeHours = maxHours;
                isSuspicious = true;
                suspiciousReason = `Shift duration exceeded ${maxHours} hours.`;
            }

            const rawOutLat = data.latitude !== undefined ? data.latitude : data.lat;
            const rawOutLng = data.longitude !== undefined ? data.longitude : data.lng;
            const outLat = parseCoord(rawOutLat);
            const outLng = parseCoord(rawOutLng);
            if (Number.isNaN(outLat) || Number.isNaN(outLng)) {
                throw new HttpsError("invalid-argument", "Clock-out latitude and longitude must be finite numbers.");
            }

            // Sum cumulative metrics across all split-shift sessions
            const cumulativeOvertimeMinutes = updatedSessions.length > 0
                ? updatedSessions.reduce((acc, s) => acc + numCfg(s?.overtimeMinutes, 0), 0)
                : overtimeMinutes;
            const cumulativeEarlyLeaveMinutes = updatedSessions.length > 0
                ? updatedSessions.reduce((acc, s) => acc + numCfg(s?.earlyLeaveMinutes, 0), 0)
                : earlyLeaveMinutes;
            const cumulativeLateMinutes = updatedSessions.length > 0
                ? updatedSessions.reduce((acc, s) => acc + numCfg(s?.lateMinutes, 0), 0)
                : numCfg(d.lateMinutes, 0);

            const updates = {
                clockOut: isOfflineReplay ? clockOutTs : FieldValue.serverTimestamp(),
                totalHoursWorked: cumulativeHours,
                netHoursWorked: cumulativeHours,
                breaks: updatedBreaks,
                totalBreakMinutes,
                isOnBreak: false,
                currentBreakStart: FieldValue.delete(),
                currentBreakType: FieldValue.delete(),
                currentBreakNote: FieldValue.delete(),
                activeClockIn: FieldValue.delete(),
                activeSessionIndex: FieldValue.delete(),
                isSuspicious,
                ...(suspiciousReason ? { suspiciousReason } : { suspiciousReason: FieldValue.delete() }),
                lateMinutes: cumulativeLateMinutes,
                earlyLeaveMinutes: cumulativeEarlyLeaveMinutes,
                overtimeMinutes: isSuspicious ? 0 : cumulativeOvertimeMinutes,
                status: isSuspicious ? "suspicious" : updatedStatus,
                ...(updatedSessions.length > 0 ? { sessions: updatedSessions } : {}),
                ...(isOfflineReplay ? {
                    receivedAt: FieldValue.serverTimestamp(),
                    isOfflineReplay: true,
                    offlineQueuedPunchTime: clockOutTs,
                } : {}),
                ...(outLat !== null && outLng !== null
                    ? {
                          lastClockOutLocation: {
                              lat: outLat,
                              lng: outLng,
                              accuracy: typeof data.accuracy === "number" && Number.isFinite(data.accuracy) ? data.accuracy : null,
                              validatedAt: FieldValue.serverTimestamp(),
                          },
                      }
                    : {}),
                lastUpdated: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            };
            if (notes) {
                updates.note = notes;
                updates.notes = notes;
            }

            transaction.update(docRef, updates);
        });

        return { success: true, docId };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 3. START / END BREAK
    // ─────────────────────────────────────────────────────────────────────────
    exports.attendanceStartBreak = onCall(runtimeOptions, async (request) => {
        await guardFeature("attendanceStartBreak");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.attendanceDocId || data.docId || "").toString().trim();
        if (!docId) {
            throw new HttpsError("invalid-argument", "attendanceDocId is required to start a break.");
        }
        const breakType = (data.breakType || "meal").toString().trim();
        const note = (data.note || "").toString().trim();
        const serverNowQatar = DateTime.now().setZone("Asia/Qatar");
        const parsedBreakStart = parseBoundedOfflinePunchTime(
            data.offlineQueuedPunchTime !== undefined ? data.offlineQueuedPunchTime : data.breakStartAt,
            serverNowQatar,
            "breakStartAt"
        );

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            const branchId = (d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "") || "").toString().trim();
            const isSelf = isSelfForRecord(callerStaff, request.auth, d.staffId || "");
            if (!isSelf && !isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "You are not authorized to start a break on this attendance record.");
            }
            await assertNotPayrollLocked(transaction, d, d.date || "", branchId);
            if (d.clockOut) throw new HttpsError("failed-precondition", "Staff is already clocked out.");
            if (d.isOnBreak) throw new HttpsError("failed-precondition", "Staff is already on break.");

            transaction.update(docRef, {
                isOnBreak: true,
                currentBreakStart: parsedBreakStart
                    ? Timestamp.fromDate(parsedBreakStart.toJSDate())
                    : FieldValue.serverTimestamp(),
                currentBreakType: breakType,
                ...(note ? { currentBreakNote: note } : {}),
                ...(parsedBreakStart ? { isOfflineReplay: true, receivedAt: FieldValue.serverTimestamp() } : {}),
                lastUpdated: FieldValue.serverTimestamp(),
            });
        });

        return { success: true, docId };
    });

    exports.attendanceEndBreak = onCall(runtimeOptions, async (request) => {
        await guardFeature("attendanceEndBreak");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.attendanceDocId || data.docId || "").toString().trim();
        if (!docId) {
            throw new HttpsError("invalid-argument", "attendanceDocId is required to end a break.");
        }
        const serverNowQatar = DateTime.now().setZone("Asia/Qatar");
        const parsedBreakEnd = parseBoundedOfflinePunchTime(
            data.offlineQueuedPunchTime !== undefined ? data.offlineQueuedPunchTime : data.breakEndAt,
            serverNowQatar,
            "breakEndAt"
        );

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};
            const branchId = (d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "") || "").toString().trim();
            const isSelf = isSelfForRecord(callerStaff, request.auth, d.staffId || "");
            if (!isSelf && !isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "You are not authorized to end a break on this attendance record.");
            }
            await assertNotPayrollLocked(transaction, d, d.date || "", branchId);
            if (!d.isOnBreak || !d.currentBreakStart) {
                throw new HttpsError("failed-precondition", "Staff is not currently on a break.");
            }

            const now = (parsedBreakEnd || serverNowQatar).toJSDate();
            const bStart = typeof d.currentBreakStart.toDate === "function"
                ? d.currentBreakStart.toDate()
                : new Date(d.currentBreakStart);
            const durationMinutes = Math.max(1, Math.min(720, Math.round(Math.max(0, now - bStart) / 60000)));

            const breaks = Array.isArray(d.breaks) ? d.breaks.map((b) => ({ ...b })) : [];
            breaks.push({
                start: d.currentBreakStart,
                end: Timestamp.fromDate(now),
                type: d.currentBreakType || "meal",
                durationMinutes,
                note: d.currentBreakNote || "",
            });

            const totalBreakMinutes = breaks.reduce((acc, b) => acc + numCfg(b.durationMinutes, 0), 0);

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
        await guardFeature("attendanceApproveUnscheduled");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || data.attendanceDocId || "").toString().trim();
        if (!docId) {
            throw new HttpsError("invalid-argument", "docId is required.");
        }
        const note = (data.note || "").toString().trim();
        const retroShiftStart = data.retroShiftStart !== undefined && data.retroShiftStart !== null
            ? String(data.retroShiftStart).trim()
            : "";
        const retroShiftEnd = data.retroShiftEnd !== undefined && data.retroShiftEnd !== null
            ? String(data.retroShiftEnd).trim()
            : "";
        const retroShiftId = data.retroShiftId !== undefined && data.retroShiftId !== null
            ? String(data.retroShiftId).trim()
            : "";

        if (retroShiftStart && parseShiftMinutes(retroShiftStart) === null) {
            throw new HttpsError("invalid-argument", "retroShiftStart must be in HH:mm format.");
        }
        if (retroShiftEnd && parseShiftMinutes(retroShiftEnd) === null) {
            throw new HttpsError("invalid-argument", "retroShiftEnd must be in HH:mm format.");
        }

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};

            const branchId = (d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "") || "").toString().trim();
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager permission required for this branch.");
            }
            if (!isCallerSuperAdmin(callerStaff) && isSelfForRecord(callerStaff, request.auth, d.staffId || "")) {
                throw new HttpsError("permission-denied", "You cannot approve your own unscheduled attendance.");
            }

            await assertNotPayrollLocked(transaction, d, d.date || "", branchId);
            const cfg = (retroShiftStart || retroShiftEnd)
                ? await loadBranchAttendanceConfig(branchId, transaction)
                : DEFAULT_ATTENDANCE_CONFIG;

            const callerEmail = request.auth.token?.email || callerStaff.id;
            let newStatus = "present";
            const updates = {
                isApproved: true,
                approvedBy: callerEmail,
                approvedAt: FieldValue.serverTimestamp(),
                priorStatus: d.status || "unscheduled_present",
                requiresReview: false,
                lastUpdated: FieldValue.serverTimestamp(),
            };

            if (retroShiftStart || retroShiftEnd) {
                const effStart = retroShiftStart || d.scheduledStart || "";
                const effEnd = retroShiftEnd || d.scheduledEnd || "";
                updates.scheduledStart = effStart;
                updates.scheduledEnd = effEnd;
                if (retroShiftId) updates.shiftId = retroShiftId;

                const clockInDt = parseDateTimeInput(d.clockIn, "Asia/Qatar");
                const clockOutDt = parseDateTimeInput(d.clockOut, "Asia/Qatar");
                if (clockInDt) {
                    const metrics = computeScheduleMetrics({
                        clockInDt,
                        clockOutDt,
                        scheduledStart: effStart,
                        scheduledEnd: effEnd,
                        cfg,
                    });
                    newStatus = metrics.status;
                    updates.lateMinutes = metrics.lateMinutes;
                    updates.earlyLeaveMinutes = metrics.earlyLeaveMinutes;
                    updates.overtimeMinutes = metrics.overtimeMinutes;
                }
            } else if (retroShiftId) {
                updates.shiftId = retroShiftId;
            }

            updates.status = newStatus;
            if (note) {
                updates.note = note;
                updates.notes = note;
            }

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
                newStatus,
                ...(retroShiftStart ? { retroShiftStart } : {}),
                ...(retroShiftEnd ? { retroShiftEnd } : {}),
                ...(retroShiftId ? { retroShiftId } : {}),
            };
            transaction.set(auditRef, auditData);
            const globalAuditRef = db.collection("attendance_audit_logs").doc();
            transaction.set(globalAuditRef, auditData);
        });

        return { success: true, docId };
    });

    exports.attendanceRejectUnscheduled = onCall(runtimeOptions, async (request) => {
        await guardFeature("attendanceRejectUnscheduled");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || data.attendanceDocId || "").toString().trim();
        if (!docId) {
            throw new HttpsError("invalid-argument", "docId is required.");
        }
        const note = (data.note || data.reason || "").toString().trim();

        if (!note) {
            throw new HttpsError("invalid-argument", "A reason is mandatory when rejecting unscheduled attendance.");
        }

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const d = snap.data() || {};

            const branchId = (d.branchId || (Array.isArray(d.branchIds) ? d.branchIds[0] : "") || "").toString().trim();
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager permission required for this branch.");
            }
            if (!isCallerSuperAdmin(callerStaff) && isSelfForRecord(callerStaff, request.auth, d.staffId || "")) {
                throw new HttpsError("permission-denied", "You cannot reject your own attendance record.");
            }

            await assertNotPayrollLocked(transaction, d, d.date || "", branchId);

            const callerEmail = request.auth.token?.email || callerStaff.id;
            transaction.update(docRef, {
                isApproved: false,
                rejectedBy: callerEmail,
                rejectedAt: FieldValue.serverTimestamp(),
                status: "rejected",
                priorStatus: d.status || "unscheduled_present",
                rejectionReason: note,
                note,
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
        await guardFeature("attendanceRegularize");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const docId = (data.docId || data.attendanceDocId || "").toString().trim();
        const reason = (data.reason || "").toString().trim();

        if (!docId) {
            throw new HttpsError("invalid-argument", "docId is required.");
        }
        if (!reason) {
            throw new HttpsError("invalid-argument", "A mandatory reason must be provided to regularize an attendance record.");
        }

        const hasNewStatus = data.newStatus !== undefined && data.newStatus !== null && String(data.newStatus).trim() !== "";
        const requestedStatus = hasNewStatus ? String(data.newStatus).trim().toLowerCase() : null;
        if (requestedStatus !== null && !ALLOWLISTED_ATTENDANCE_STATUSES.has(requestedStatus)) {
            throw new HttpsError("invalid-argument", `Status '${requestedStatus}' is not an allowed attendance status.`);
        }

        const newScheduledStart = data.newScheduledStart !== undefined && data.newScheduledStart !== null
            ? String(data.newScheduledStart).trim()
            : undefined;
        const newScheduledEnd = data.newScheduledEnd !== undefined && data.newScheduledEnd !== null
            ? String(data.newScheduledEnd).trim()
            : undefined;
        if (newScheduledStart !== undefined && newScheduledStart !== "" && parseShiftMinutes(newScheduledStart) === null) {
            throw new HttpsError("invalid-argument", "newScheduledStart must be in HH:mm format.");
        }
        if (newScheduledEnd !== undefined && newScheduledEnd !== "" && parseShiftMinutes(newScheduledEnd) === null) {
            throw new HttpsError("invalid-argument", "newScheduledEnd must be in HH:mm format.");
        }

        const parsedNewClockIn = (data.newClockIn !== undefined && data.newClockIn !== null && data.newClockIn !== "")
            ? parseDateTimeInput(data.newClockIn, "Asia/Qatar")
            : undefined;
        if (parsedNewClockIn === null) {
            throw new HttpsError("invalid-argument", "newClockIn must be a valid ISO string or epoch milliseconds.");
        }

        const parsedNewClockOut = (data.newClockOut !== undefined && data.newClockOut !== null && data.newClockOut !== "")
            ? parseDateTimeInput(data.newClockOut, "Asia/Qatar")
            : undefined;
        if (parsedNewClockOut === null) {
            throw new HttpsError("invalid-argument", "newClockOut must be a valid ISO string or epoch milliseconds.");
        }

        const clockOutNextDay = data.clockOutNextDay === true;

        const docRef = db.collection("attendance").doc(docId);
        await db.runTransaction(async (transaction) => {
            const snap = await transaction.get(docRef);
            if (!snap.exists) throw new HttpsError("not-found", "Record not found.");
            const original = snap.data() || {};

            const branchId = (original.branchId || (Array.isArray(original.branchIds) ? original.branchIds[0] : "") || "").toString().trim();
            if (!isCallerBranchManager(callerStaff, branchId)) {
                throw new HttpsError("permission-denied", "Manager authorization required to regularize attendance.");
            }
            if (!isCallerSuperAdmin(callerStaff) && isSelfForRecord(callerStaff, request.auth, original.staffId || "")) {
                throw new HttpsError("permission-denied", "You cannot regularize your own attendance record.");
            }

            await assertNotPayrollLocked(transaction, original, original.date || "", branchId);
            const cfg = await loadBranchAttendanceConfig(branchId, transaction);
            const maxHours = Math.min(Math.max(numCfg(cfg.max_hours_per_day, 16), 8), 24);

            // Validate explicit numeric overrides when supplied
            if (data.newHoursWorked !== undefined && data.newHoursWorked !== null) {
                assertFiniteInRange(data.newHoursWorked, 0, maxHours, "newHoursWorked");
            }
            if (data.newOvertimeMinutes !== undefined && data.newOvertimeMinutes !== null) {
                assertFiniteInRange(data.newOvertimeMinutes, 0, 1440, "newOvertimeMinutes");
            }
            if (data.newLateMinutes !== undefined && data.newLateMinutes !== null) {
                assertFiniteInRange(data.newLateMinutes, 0, 1440, "newLateMinutes");
            }

            const hasTimeOrScheduleChange =
                parsedNewClockIn !== undefined ||
                parsedNewClockOut !== undefined ||
                newScheduledStart !== undefined ||
                newScheduledEnd !== undefined ||
                clockOutNextDay;

            let newStatus = requestedStatus || original.status || "present";
            let newHours = data.newHoursWorked !== undefined && data.newHoursWorked !== null
                ? Math.round(data.newHoursWorked * 100) / 100
                : numCfg(original.totalHoursWorked, 0.0);
            let newOvertime = data.newOvertimeMinutes !== undefined && data.newOvertimeMinutes !== null
                ? Math.round(data.newOvertimeMinutes)
                : numCfg(original.overtimeMinutes, 0);
            let newLate = data.newLateMinutes !== undefined && data.newLateMinutes !== null
                ? Math.round(data.newLateMinutes)
                : numCfg(original.lateMinutes, 0);
            let newEarlyLeave = numCfg(original.earlyLeaveMinutes, 0);

            const callerEmail = request.auth.token?.email || callerStaff.id;
            const updates = {
                regularizedBy: callerEmail,
                regularizedAt: FieldValue.serverTimestamp(),
                regularizationReason: reason,
                isApproved: true,
                isSuspicious: false,
                suspiciousReason: FieldValue.delete(),
                requiresReview: false,
                lastUpdated: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
            };

            if (hasTimeOrScheduleChange) {
                const effClockInDt = parsedNewClockIn !== undefined
                    ? parsedNewClockIn
                    : parseDateTimeInput(original.clockIn, "Asia/Qatar");
                let effClockOutDt = parsedNewClockOut !== undefined
                    ? parsedNewClockOut
                    : parseDateTimeInput(original.clockOut, "Asia/Qatar");
                const effSchedStart = newScheduledStart !== undefined
                    ? newScheduledStart
                    : (original.scheduledStart || "");
                const effSchedEnd = newScheduledEnd !== undefined
                    ? newScheduledEnd
                    : (original.scheduledEnd || "");

                if (clockOutNextDay && effClockInDt && effClockOutDt && effClockOutDt <= effClockInDt) {
                    effClockOutDt = effClockOutDt.plus({ days: 1 });
                }

                if (effClockInDt && effClockOutDt && effClockOutDt < effClockInDt) {
                    throw new HttpsError("invalid-argument", "Regularized clock-out time cannot be earlier than clock-in time.");
                }

                if (parsedNewClockIn !== undefined) {
                    updates.clockIn = Timestamp.fromDate(effClockInDt.toJSDate());
                }
                if (parsedNewClockOut !== undefined || (clockOutNextDay && effClockOutDt)) {
                    updates.clockOut = Timestamp.fromDate(effClockOutDt.toJSDate());
                }
                if (newScheduledStart !== undefined) updates.scheduledStart = effSchedStart;
                if (newScheduledEnd !== undefined) updates.scheduledEnd = effSchedEnd;

                // Recompute hours, late, earlyLeave, overtime server-side
                const totalBreakMinutes = numCfg(original.totalBreakMinutes, 0);
                if (effClockInDt && effClockOutDt) {
                    const rawHours = Math.max(0, effClockOutDt.diff(effClockInDt, "hours").hours);
                    const netHours = Math.max(0, rawHours - totalBreakMinutes / 60);
                    newHours = Math.min(maxHours, Math.round(netHours * 100) / 100);
                }

                const metrics = computeScheduleMetrics({
                    clockInDt: effClockInDt,
                    clockOutDt: effClockOutDt,
                    scheduledStart: effSchedStart,
                    scheduledEnd: effSchedEnd,
                    cfg,
                    breakMinutes: totalBreakMinutes,
                });
                newLate = Math.min(1440, metrics.lateMinutes);
                newEarlyLeave = Math.min(1440, metrics.earlyLeaveMinutes);
                newOvertime = Math.min(1440, metrics.overtimeMinutes);
                if (requestedStatus === null && effClockInDt) {
                    newStatus = metrics.status;
                }

                // Keep single-session records consistent
                if (Array.isArray(original.sessions) && original.sessions.length === 1) {
                    const s0 = { ...original.sessions[0] };
                    if (effClockInDt) s0.clockIn = Timestamp.fromDate(effClockInDt.toJSDate());
                    if (effClockOutDt) s0.clockOut = Timestamp.fromDate(effClockOutDt.toJSDate());
                    s0.totalHoursWorked = newHours;
                    s0.lateMinutes = newLate;
                    s0.earlyLeaveMinutes = newEarlyLeave;
                    s0.overtimeMinutes = newOvertime;
                    s0.status = newStatus;
                    updates.sessions = [s0];
                }
            }

            updates.status = newStatus;
            updates.totalHoursWorked = newHours;
            updates.overtimeMinutes = newOvertime;
            updates.lateMinutes = newLate;
            updates.earlyLeaveMinutes = newEarlyLeave;

            if (data.newNote !== undefined && data.newNote !== null && String(data.newNote).trim() !== "") {
                const cleanNote = String(data.newNote).trim();
                updates.note = cleanNote;
                updates.notes = cleanNote;
            }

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
                    earlyLeaveMinutes: original.earlyLeaveMinutes ?? 0,
                    scheduledStart: original.scheduledStart || "",
                    scheduledEnd: original.scheduledEnd || "",
                },
                newValues: {
                    status: newStatus,
                    totalHoursWorked: newHours,
                    overtimeMinutes: newOvertime,
                    lateMinutes: newLate,
                    earlyLeaveMinutes: newEarlyLeave,
                    ...(newScheduledStart !== undefined ? { scheduledStart: newScheduledStart } : {}),
                    ...(newScheduledEnd !== undefined ? { scheduledEnd: newScheduledEnd } : {}),
                    ...(parsedNewClockIn !== undefined ? { clockIn: parsedNewClockIn.toISO() } : {}),
                    ...(parsedNewClockOut !== undefined ? { clockOut: parsedNewClockOut.toISO() } : {}),
                    ...(clockOutNextDay ? { clockOutNextDay: true } : {}),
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
