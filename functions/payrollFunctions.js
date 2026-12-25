const { DateTime } = require("luxon");

function registerPayrollFunctions(exports, deps) {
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
        maxInstances: 10,
    });

    async function commitWriteOpsInChunks(writeOps, chunkSize = 400) {
        if (!Array.isArray(writeOps) || writeOps.length === 0) return;
        for (let i = 0; i < writeOps.length; i += chunkSize) {
            const batch = db.batch();
            const chunk = writeOps.slice(i, i + chunkSize);
            for (const op of chunk) {
                if (op.type === "set") {
                    batch.set(op.ref, op.data, op.options || {});
                } else if (op.type === "update") {
                    batch.update(op.ref, op.data);
                } else if (op.type === "delete") {
                    batch.delete(op.ref);
                }
            }
            await batch.commit();
        }
    }

    const ALLOWED_PAYROLL_AUDIT_EVENTS = new Set([
        "payslip_pdf_downloaded",
        "payslip_downloaded",
        "payslip_printed",
        "wps_file_exported",
        "payroll_run_saved",
        "payroll_run_unlocked",
        "payroll_run_exported",
        "payroll_adjustment_removed",
        "payroll_pdf_exported",
        "payroll_csv_exported",
        "payroll_sif_exported",
        "payroll_report_exported",
        "payroll_run_viewed",
    ]);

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
        if (!staff?.data || !isTruthyFlag(staff.data.isActive)) {
            throw new HttpsError("permission-denied", "Staff profile is inactive or not found.");
        }
        return staff;
    }

    function isCallerSuperAdmin(staff) {
        if (!staff || !staff.data) return false;
        const role = getStaffRoleNormalized(staff.data);
        return ["super_admin", "superadmin", "dev_admin", "devadmin", "owner"].includes(role);
    }

    function isCallerAuthorizedForBranches(staff, branchIds) {
        if (isCallerSuperAdmin(staff)) return true;
        if (!Array.isArray(branchIds) || branchIds.length === 0) return false;
        const role = getStaffRoleNormalized(staff.data);
        const hasRole = ["owner", "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager", "admin"].includes(role);
        const hasPerm = hasTruthyPermission(staff.data, ["canManagePayroll", "canManageStaff"]);
        if (!hasRole && !hasPerm) return false;

        const staffBranches = getStaffBranchList(staff.data);
        if (staffBranches.includes("all") || staffBranches.includes("*")) return true;
        return branchIds.every((b) => staffBranches.includes(String(b)));
    }

    function parseNonNegativeFinite(val, fieldName, staffLabel) {
        if (val === undefined || val === null || val === "") return 0;
        const n = typeof val === "number" ? val : Number(val);
        if (!Number.isFinite(n) || n < 0) {
            throw new HttpsError(
                "invalid-argument",
                `Invalid ${fieldName} for ${staffLabel}: must be a finite non-negative number.`
            );
        }
        return n;
    }

    function buildPayrollRunId(startDateStr, endDateStr, branchIds) {
        const sortedBranches = [...branchIds].sort().join("_");
        return `payroll_${startDateStr}_${endDateStr}_${sortedBranches}`.replace(/[^a-zA-Z0-9_-]/g, "_");
    }

    function isValidIbanChecksum(iban) {
        const clean = (iban || "").toString().replace(/\s+/g, "").toUpperCase();
        if (clean.length < 15 || clean.length > 34) return false;
        if (!/^[A-Z]{2}\d{2}[A-Z0-9]+$/.test(clean)) return false;
        const rearranged = clean.slice(4) + clean.slice(0, 4);
        let numericStr = "";
        for (let i = 0; i < rearranged.length; i++) {
            const code = rearranged.charCodeAt(i);
            if (code >= 65 && code <= 90) {
                numericStr += (code - 55).toString();
            } else {
                numericStr += rearranged[i];
            }
        }
        try {
            return BigInt(numericStr) % 97n === 1n;
        } catch (_) {
            return false;
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 1. FINALIZE PAYROLL RUN (Atomic Server Commit + Attendance Lock)
    // ─────────────────────────────────────────────────────────────────────────
    exports.finalizePayrollRun = onCall(runtimeOptions, async (request) => {
        await guardFeature("finalizePayrollRun");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};

        const startDateStr = (data.startDate || "").toString().trim().split("T")[0];
        const endDateStr = (data.endDate || "").toString().trim().split("T")[0];
        const branchIds = Array.isArray(data.branchIds)
            ? data.branchIds.map((b) => String(b).trim()).filter(Boolean)
            : [];
        const forceRegenerate = data.forceRegenerate === true;

        if (!startDateStr || !endDateStr || branchIds.length === 0) {
            throw new HttpsError("invalid-argument", "startDate, endDate, and branchIds are required to finalize payroll.");
        }

        if (!isCallerAuthorizedForBranches(callerStaff, branchIds)) {
            throw new HttpsError("permission-denied", "You do not have authorization to finalize payroll for the selected branches.");
        }

        const callerEmail = request.auth.token?.email || callerStaff.id;
        const runDocId = (data.existingRunId || "").toString().trim() || buildPayrollRunId(startDateStr, endDateStr, branchIds);
        const runRef = db.collection("payroll_runs").doc(runDocId);

        // 1. Check existing payroll run & block regeneration when disbursements exist
        const existingRunSnap = await runRef.get();
        if (existingRunSnap.exists) {
            const existingData = existingRunSnap.data() || {};
            const st = (existingData.status || "").toLowerCase().trim();
            if (st === "manager_review_required") {
                throw new HttpsError(
                    "failed-precondition",
                    `Payroll run ${runDocId} requires manager review and cannot be regenerated.`
                );
            }
            if (!forceRegenerate && st !== "reopened" && st !== "unlocked" && st !== "cancelled" && st !== "voided") {
                throw new HttpsError(
                    "failed-precondition",
                    `Payroll run ${runDocId} is already approved and locked. Reopen or adjust it instead of regenerating.`
                );
            }

            // Always block overwriting a run with recorded disbursements — even on forceRegenerate
            const existingExpenseId = (existingData.linkedExpenseId || `payroll_${runDocId}`).toString().trim();
            const existingExpenseSnap = await db.collection("expenses").doc(existingExpenseId).get();
            if (existingExpenseSnap.exists) {
                const expData = existingExpenseSnap.data() || {};
                const payments = Array.isArray(expData.paymentHistory) ? expData.paymentHistory : [];
                const paidTotal = payments.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                    (parseFloat(expData.paidAmount) || 0);
                const payableSt = (expData.payableStatus || "").toLowerCase().trim();
                if (paidTotal > 0.01 || ["paid", "partial", "completed"].includes(payableSt)) {
                    throw new HttpsError(
                        "failed-precondition",
                        `Cannot finalize or regenerate payroll run ${runDocId} because disbursements (${paidTotal.toFixed(2)}) have already been recorded.`
                    );
                }
            }
        }

        // 2. Fetch and validate attendance records in the target date range
        // [MED-1 FIX] Filter server-side by branchIds (chunked for Firestore 30-value limit)
        const matchingAttendanceDocs = [];
        const branchChunks = [];
        if (branchIds.length > 0) {
            for (let i = 0; i < branchIds.length; i += 30) {
                branchChunks.push(branchIds.slice(i, i + 30));
            }
        } else {
            // "All branches" run — no branch filter, scan by date only
            branchChunks.push(null);
        }

        const seenDocIds = new Set();
        for (const chunk of branchChunks) {
            let q = db.collection("attendance")
                .where("date", ">=", startDateStr)
                .where("date", "<=", endDateStr);
            if (chunk !== null) {
                q = q.where("branchIds", "array-contains-any", chunk);
            }
            const attSnap = await q.get();
            for (const doc of attSnap.docs) {
                if (seenDocIds.has(doc.id)) continue; // deduplicate across chunks
                seenDocIds.add(doc.id);
                const ad = doc.data() || {};
                const adBranches = Array.isArray(ad.branchIds)
                    ? ad.branchIds.map(String)
                    : ad.branchId ? [String(ad.branchId)] : [];
                const overlapsBranch = branchIds.length === 0 || adBranches.some((b) => branchIds.includes(b));
                if (!overlapsBranch) continue;

                // Check if already locked by a different run
                if (ad.payrollLocked === true && ad.payrollRunId && ad.payrollRunId !== runDocId) {
                    throw new HttpsError(
                        "failed-precondition",
                        `Attendance record for ${ad.staffName || ad.staffId} on ${ad.date} is already locked by run ${ad.payrollRunId}.`
                    );
                }

                // Reject open sessions (clocked in without clock-out) in payroll period
                const status = (ad.status || "").toLowerCase();
                if (ad.clockIn !== null && ad.clockIn !== undefined && (ad.clockOut === null || ad.clockOut === undefined) && status !== "absent") {
                    throw new HttpsError(
                        "failed-precondition",
                        `Cannot finalize payroll: Open attendance session for ${ad.staffName || ad.staffId} on ${ad.date} has no clock-out time. Close or regularize it before running payroll.`
                    );
                }

                // Check for unreviewed / suspicious / auto-closed records
                const isApproved = ad.isApproved === true || ad.approved === true;
                if ((status === "suspicious" || status === "auto_closed" || ad.requiresReview === true || status === "unscheduled_present") && !isApproved) {
                    throw new HttpsError(
                        "failed-precondition",
                        `Cannot finalize payroll: Record for ${ad.staffName || ad.staffId} on ${ad.date} is flagged as '${ad.status}' and is not approved. Please regularize or approve it before running payroll.`
                    );
                }

                matchingAttendanceDocs.push(doc);
            }
        }

        // 3. Summaries payload validation & anomaly checks against staff docs
        const summaries = Array.isArray(data.summaries) ? data.summaries : [];
        if (summaries.length === 0) {
            throw new HttpsError("invalid-argument", "Payroll summaries are required to finalize the payroll run.");
        }

        const staffIdsToVerify = [...new Set(
            summaries.map((s) => (s?.staffId || "").toString().trim()).filter(Boolean)
        )];
        const staffDocMap = new Map();
        for (let i = 0; i < staffIdsToVerify.length; i += 100) {
            const refs = staffIdsToVerify.slice(i, i + 100).map((sid) => db.collection("staff").doc(sid));
            const snaps = await db.getAll(...refs);
            for (const snap of snaps) {
                if (snap.exists) {
                    staffDocMap.set(snap.id, snap.data() || {});
                }
            }
        }

        let totalNetPay = 0;
        let totalGrossPay = 0;
        let totalDeductions = 0;
        let totalBasePayRounded = 0;
        let totalAllowanceRounded = 0;
        let totalOvertimeRounded = 0;

        for (const s of summaries) {
            const sid = (s?.staffId || s?.staffEmail || "").toString().trim();
            if (!sid) {
                throw new HttpsError("invalid-argument", "Each payroll summary must include a non-empty staffId or staffEmail.");
            }
            const netPay = parseNonNegativeFinite(s.netPay, "netPay", sid);
            const grossEarnings = parseNonNegativeFinite(s.totalGrossEarnings, "totalGrossEarnings", sid);
            const deductions = parseNonNegativeFinite(s.totalDeductions, "totalDeductions", sid);
            const grossBasePay = parseNonNegativeFinite(s.grossBasePay, "grossBasePay", sid);
            const allowancePay = parseNonNegativeFinite(s.totalAllowancePay, "totalAllowancePay", sid);
            const overtimePay = parseNonNegativeFinite(s.overtimePay, "overtimePay", sid);

            if (netPay > 1000000) {
                throw new HttpsError(
                    "failed-precondition",
                    `Anomalous netPay (${netPay.toFixed(2)}) detected for ${sid}. Exceeds maximum single-employee sanity cap (1,000,000).`
                );
            }

            const staffDoc = staffDocMap.get((s?.staffId || "").toString().trim());
            if (!staffDoc) {
                logger.warn(`[finalizePayrollRun] Summary references staffId '${sid}' not found in staff collection for run ${runDocId}.`);
            } else {
                const rawBaseSalary = Number(staffDoc.baseSalary ?? staffDoc.basicSalary ?? staffDoc.monthlySalary ?? 0);
                if (Number.isFinite(rawBaseSalary) && rawBaseSalary > 0) {
                    const hardCap = Math.max(50000, rawBaseSalary * 10);
                    if (netPay > hardCap) {
                        throw new HttpsError(
                            "failed-precondition",
                            `Anomalous netPay (${netPay.toFixed(2)}) for ${sid} exceeds 10x recorded base salary (${rawBaseSalary.toFixed(2)}).`
                        );
                    }
                    if (netPay > rawBaseSalary * 3) {
                        logger.warn(
                            `[finalizePayrollRun] High netPay sanity warning for ${sid}: netPay=${netPay.toFixed(2)} vs baseSalary=${rawBaseSalary.toFixed(2)} in run ${runDocId}.`
                        );
                    }
                }
            }

            totalNetPay += netPay;
            totalGrossPay += grossEarnings;
            totalDeductions += deductions;
            totalBasePayRounded += grossBasePay;
            totalAllowanceRounded += allowancePay;
            totalOvertimeRounded += overtimePay;
        }

        // Derive metadata that must be stored for queries
        const month = data.month || (summaries[0] && summaries[0].month) || null;
        const year = data.year || (summaries[0] && summaries[0].year) || null;
        const scopeKey = data.scopeKey || [...branchIds].sort().join("_") || "all";

        // 4. Chunked batch commit (>500 op safe)
        const writeOps = [];

        const runRecord = {
            startDate: startDateStr,
            endDate: endDateStr,
            branchIds,
            status: "approved",
            isLocked: true,
            lockedAt: FieldValue.serverTimestamp(),
            lockedBy: callerEmail,
            attendanceLockStatus: "complete",
            totalNetPay: Math.round(totalNetPay * 100) / 100,
            totalGrossPay: Math.round(totalGrossPay * 100) / 100,
            totalDeductions: Math.round(totalDeductions * 100) / 100,
            staffCount: summaries.length,
            configSnapshot: data.configSnapshot || {},
            linkedExpenseId: `payroll_${runDocId}`,
            updatedAt: FieldValue.serverTimestamp(),
            // [BUG-CF-2 FIX] Fields required by getPayrollRunsStream ordering
            // and getHRAnalyticsSnapshot month/year queries
            runAt: FieldValue.serverTimestamp(),
            runBy: callerEmail,
            ...(month != null ? { month } : {}),
            ...(year != null ? { year } : {}),
            scopeKey,
            summaries: summaries.length <= 80
                ? summaries
                : summaries.map(s => {
                    const copy = { ...s };
                    delete copy.attendanceSnapshot;
                    return copy;
                }),
            ...(existingRunSnap.exists
                ? { revision: FieldValue.increment(1) }
                : { createdAt: FieldValue.serverTimestamp(), revision: 1 }),
        };

        writeOps.push({ type: "set", ref: runRef, data: runRecord, options: { merge: true } });

        // Save summaries subcollection
        for (const summary of summaries) {
            const sid = (summary.staffId || summary.staffEmail || "").toString().trim();
            if (sid) {
                const sRef = runRef.collection("summaries").doc(sid);
                writeOps.push({
                    type: "set",
                    ref: sRef,
                    data: {
                        ...summary,
                        computedAt: FieldValue.serverTimestamp(),
                        updatedAt: FieldValue.serverTimestamp(),
                    },
                    options: { merge: true },
                });
            }
        }

        // Linked expense
        const expenseRef = db.collection("expenses").doc(`payroll_${runDocId}`);
        const totalGrossPayRounded = Math.round(totalGrossPay * 100) / 100;
        const totalDeductionsRounded = Math.round(totalDeductions * 100) / 100;
        const expenseTitle = `Payroll Run: ${startDateStr} to ${endDateStr}`;

        writeOps.push({
            type: "set",
            ref: expenseRef,
            data: {
                // [BUG-CF-1 FIX] Full expense schema — mirrors _buildLinkedPayrollExpenseData in payroll_service.dart
                title: expenseTitle,
                description: `System-generated salary expense linked to payroll run ${runDocId}.`,
                category: "salaries",
                frequency: "oneTime",
                amount: Math.round(totalNetPay * 100) / 100,
                basePayrollAmount: Math.round(totalNetPay * 100) / 100,
                grossPayrollAmount: totalGrossPayRounded,
                payrollDeductionsAmount: totalDeductionsRounded,
                payrollBasePayAmount: Math.round(totalBasePayRounded * 100) / 100,
                payrollAllowanceAmount: Math.round(totalAllowanceRounded * 100) / 100,
                payrollOvertimeAmount: Math.round(totalOvertimeRounded * 100) / 100,
                payrollStaffCount: summaries.length,
                payrollBreakdown: {
                    staffCount: summaries.length,
                    grossPay: totalGrossPayRounded,
                    netPay: Math.round(totalNetPay * 100) / 100,
                    adjustedNetPay: Math.round(totalNetPay * 100) / 100,
                    basePay: Math.round(totalBasePayRounded * 100) / 100,
                    allowances: Math.round(totalAllowanceRounded * 100) / 100,
                    overtimePay: Math.round(totalOvertimeRounded * 100) / 100,
                    deductions: totalDeductionsRounded,
                },
                runId: runDocId,
                linkedPayrollRunId: runDocId,
                branchIds,
                status: "active",
                payableStatus: "payable",
                payableSource: "payroll",
                sourceType: "payroll",
                paidAmount: 0.0,
                balanceDue: Math.round(totalNetPay * 100) / 100,
                paymentHistory: [],
                vendorName: "Staff Payroll",
                vendorContact: null,
                tags: [
                    "payroll",
                    ...(year != null && month != null ? [`${year}-${String(month).padStart(2, "0")}`] : []),
                ],
                isRecurring: false,
                isSystemGenerated: true,
                ...(month != null ? { payrollMonth: month } : {}),
                ...(year != null ? { payrollYear: year } : {}),
                scopeKey,
                payrollScopeKey: scopeKey,
                ...(existingRunSnap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
                updatedAt: FieldValue.serverTimestamp(),
            },
            options: { merge: true },
        });

        // Lock all attendance records
        for (const doc of matchingAttendanceDocs) {
            writeOps.push({
                type: "update",
                ref: doc.ref,
                data: {
                    payrollLocked: true,
                    payrollRunId: runDocId,
                    payrollLockedAt: FieldValue.serverTimestamp(),
                    payrollLockedBy: callerEmail,
                    lastUpdated: FieldValue.serverTimestamp(),
                },
            });
        }

        // Append server audit event
        const auditRef = db.collection("payroll_audit_events").doc();
        writeOps.push({
            type: "set",
            ref: auditRef,
            data: {
                type: "payroll_run_finalized",
                runId: runDocId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    staffCount: summaries.length,
                    totalNetPay: Math.round(totalNetPay * 100) / 100,
                    branchIds,
                    startDate: startDateStr,
                    endDate: endDateStr,
                    lockedAttendanceCount: matchingAttendanceDocs.length,
                },
            },
        });

        await commitWriteOpsInChunks(writeOps);

        logger.info(`[finalizePayrollRun] Successfully finalized payroll run ${runDocId} for ${summaries.length} staff, locked ${matchingAttendanceDocs.length} attendance records.`);

        return {
            success: true,
            runDocId,
            staffCount: summaries.length,
            lockedAttendanceCount: matchingAttendanceDocs.length,
            totalNetPay: Math.round(totalNetPay * 100) / 100,
        };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 2. CANCEL PAYROLL RUN (Disbursement Check + Attendance Lock Protection)
    // ─────────────────────────────────────────────────────────────────────────
    exports.cancelPayrollRun = onCall(runtimeOptions, async (request) => {
        await guardFeature("cancelPayrollRun");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const runId = (data.runId || "").toString().trim();
        const reason = (data.reason || "Payroll run was cancelled.").toString().trim();

        if (!runId) {
            throw new HttpsError("invalid-argument", "runId is required to cancel payroll.");
        }

        const runRef = db.collection("payroll_runs").doc(runId);
        const runSnap = await runRef.get();
        if (!runSnap.exists) {
            throw new HttpsError("not-found", `Payroll run ${runId} does not exist.`);
        }

        const runData = runSnap.data() || {};
        const branchIds = Array.isArray(runData.branchIds) ? runData.branchIds.map(String) : [];
        if (!isCallerAuthorizedForBranches(callerStaff, branchIds)) {
            throw new HttpsError("permission-denied", "You do not have authorization to cancel this payroll run.");
        }

        const currentStatus = (runData.status || "").toLowerCase().trim();
        if (["cancelled", "voided", "deleted"].includes(currentStatus)) {
            return { success: true, message: "Payroll run is already cancelled." };
        }

        const linkedExpenseId = (runData.linkedExpenseId || `payroll_${runId}`).toString().trim();
        const expenseRef = db.collection("expenses").doc(linkedExpenseId);
        const expenseSnap = await expenseRef.get();
        const expenseData = expenseSnap.exists ? expenseSnap.data() || {} : {};

        const paymentHistory = Array.isArray(expenseData.paymentHistory) ? expenseData.paymentHistory : [];
        const paidTotal = paymentHistory.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                          (parseFloat(expenseData.paidAmount) || 0);

        const callerEmail = request.auth.token?.email || callerStaff.id;
        const batch = db.batch();
        const auditRef = db.collection("payroll_audit_events").doc();

        // CRITICAL AUDIT FIX: If money was paid or partially disbursed, DO NOT unlock attendance!
        if (paidTotal > 0.01 || ["paid", "partial", "completed"].includes(expenseData.payableStatus)) {
            batch.update(runRef, {
                status: "manager_review_required",
                cancellationStatus: "manager_review_required",
                cancellationReason: reason,
                cancelledAt: FieldValue.serverTimestamp(),
                cancelledBy: callerEmail,
                updatedAt: FieldValue.serverTimestamp(),
            });

            if (expenseSnap.exists) {
                batch.update(expenseRef, {
                    payableStatus: "manager_review_required",
                    sourceCancellationStatus: "manager_review_required",
                    sourceCancellationReason: reason,
                    sourceCancelledAt: FieldValue.serverTimestamp(),
                    sourceCancelledBy: callerEmail,
                    updatedAt: FieldValue.serverTimestamp(),
                });
            }

            batch.set(auditRef, {
                type: "payroll_cancellation_manager_review_required",
                runId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    reason,
                    paidTotal,
                    attendanceUnlocked: false,
                    warning: "Attendance records kept permanently locked due to recorded payments.",
                },
            });

            await batch.commit();
            return {
                success: true,
                status: "manager_review_required",
                attendanceUnlocked: false,
                message: "Payroll run requires manager review due to recorded disbursements. Attendance records remain locked.",
            };
        }

        // Un-disbursed run: safe to cancel and unlock attendance
        batch.update(runRef, {
            status: "cancelled",
            cancelledAt: FieldValue.serverTimestamp(),
            cancelledBy: callerEmail,
            cancelReason: reason,
            isLocked: false,
            updatedAt: FieldValue.serverTimestamp(),
        });

        if (expenseSnap.exists) {
            batch.update(expenseRef, {
                status: "cancelled",
                payableStatus: "cancelled",
                balanceDue: 0.0,
                cancelledAt: FieldValue.serverTimestamp(),
                cancelledBy: callerEmail,
                voidReason: reason,
                updatedAt: FieldValue.serverTimestamp(),
            });
        }

        // Unlock attendance records locked by this run in chunks (>500 op safe)
        const attSnap = await db.collection("attendance")
            .where("payrollRunId", "==", runId)
            .get();

        await batch.commit();

        const attOps = attSnap.docs.map((doc) => ({
            type: "update",
            ref: doc.ref,
            data: {
                payrollLocked: false,
                payrollRunId: null,
                unlockedAt: FieldValue.serverTimestamp(),
                unlockedBy: callerEmail,
                lastUpdated: FieldValue.serverTimestamp(),
            },
        }));
        attOps.push({
            type: "set",
            ref: auditRef,
            data: {
                type: "payroll_run_cancelled",
                runId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    reason,
                    attendanceUnlocked: true,
                    unlockedCount: attSnap.docs.length,
                },
            },
        });
        await commitWriteOpsInChunks(attOps);

        logger.info(`[cancelPayrollRun] Successfully cancelled run ${runId} and unlocked ${attSnap.docs.length} attendance records.`);

        return {
            success: true,
            status: "cancelled",
            attendanceUnlocked: true,
            unlockedCount: attSnap.docs.length,
        };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 3. UNLOCK / REOPEN PAYROLL RUN
    // ─────────────────────────────────────────────────────────────────────────
    exports.unlockPayrollRun = onCall(runtimeOptions, async (request) => {
        await guardFeature("unlockPayrollRun");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const runId = (data.runId || "").toString().trim();
        const reason = (data.reason || "").toString().trim();

        if (!runId) {
            throw new HttpsError("invalid-argument", "runId is required to unlock payroll run.");
        }
        if (!reason) {
            throw new HttpsError("invalid-argument", "A mandatory reason is required to unlock an approved payroll run.");
        }

        const runRef = db.collection("payroll_runs").doc(runId);
        const runSnap = await runRef.get();
        if (!runSnap.exists) {
            throw new HttpsError("not-found", `Payroll run ${runId} does not exist.`);
        }

        const runData = runSnap.data() || {};
        const branchIds = Array.isArray(runData.branchIds) ? runData.branchIds.map(String) : [];
        if (!isCallerAuthorizedForBranches(callerStaff, branchIds)) {
            throw new HttpsError("permission-denied", "You do not have authorization to unlock this payroll run.");
        }

        const currentStatus = (runData.status || "").toLowerCase().trim();
        if (["cancelled", "voided", "deleted"].includes(currentStatus)) {
            throw new HttpsError("failed-precondition", "Cannot unlock a cancelled or voided payroll run.");
        }
        if (currentStatus === "reopened" || currentStatus === "unlocked") {
            return { success: true, message: "Payroll run is already reopened." };
        }

        const linkedExpenseId = (runData.linkedExpenseId || `payroll_${runId}`).toString().trim();
        const expenseRef = db.collection("expenses").doc(linkedExpenseId);
        const expenseSnap = await expenseRef.get();
        const expenseData = expenseSnap.exists ? expenseSnap.data() || {} : {};

        const paymentHistory = Array.isArray(expenseData.paymentHistory) ? expenseData.paymentHistory : [];
        const paidTotal = paymentHistory.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                          (parseFloat(expenseData.paidAmount) || 0);

        if (paidTotal > 0.01 || ["paid", "partial", "completed"].includes(expenseData.payableStatus)) {
            throw new HttpsError(
                "failed-precondition",
                "Cannot unlock a payroll run with recorded disbursements or payments. " +
                "To maintain accounting reconciliation, process an adjustment via Payroll Corrections or void existing payments first."
            );
        }

        const callerEmail = request.auth.token?.email || callerStaff.id;
        const batch = db.batch();

        batch.update(runRef, {
            status: "reopened",
            isLocked: false,
            unlockedAt: FieldValue.serverTimestamp(),
            unlockedBy: callerEmail,
            unlockReason: reason,
            reopenedAt: FieldValue.serverTimestamp(),
            reopenedBy: callerEmail,
            reopenReason: reason,
            revision: FieldValue.increment(1),
            updatedAt: FieldValue.serverTimestamp(),
        });

        if (expenseSnap.exists) {
            batch.update(expenseRef, {
                status: "reopened",
                payableStatus: "reopened",
                reopenedAt: FieldValue.serverTimestamp(),
                reopenedBy: callerEmail,
                reopenReason: reason,
                updatedAt: FieldValue.serverTimestamp(),
            });
        }

        await batch.commit();

        const attSnap = await db.collection("attendance")
            .where("payrollRunId", "==", runId)
            .get();

        const attOps = attSnap.docs.map((doc) => ({
            type: "update",
            ref: doc.ref,
            data: {
                payrollLocked: false,
                payrollRunId: null,
                unlockedAt: FieldValue.serverTimestamp(),
                unlockedBy: callerEmail,
                lastUpdated: FieldValue.serverTimestamp(),
            },
        }));

        const auditRef = db.collection("payroll_audit_events").doc();
        attOps.push({
            type: "set",
            ref: auditRef,
            data: {
                type: "payroll_run_unlocked",
                runId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    reason,
                    unlockedAttendanceCount: attSnap.docs.length,
                },
            },
        });

        await commitWriteOpsInChunks(attOps);

        return {
            success: true,
            status: "reopened",
            unlockedCount: attSnap.docs.length,
        };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 4. APPLY PAYROLL ADJUSTMENT (Negative Prevention & Ghost Staff Guard)
    // ─────────────────────────────────────────────────────────────────────────
    exports.applyPayrollAdjustment = onCall(runtimeOptions, async (request) => {
        await guardFeature("applyPayrollAdjustment");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const runId = (data.runId || "").toString().trim();
        const staffId = (data.staffId || "").toString().trim();
        const type = (data.type || "").toString().trim().toLowerCase(); // "bonus" | "deduction"
        const label = (data.label || "").toString().trim();
        const amount = Number(data.amount);
        const requestedOpId = (data.operationId || "").toString().trim();

        if (!runId || !staffId) {
            throw new HttpsError("invalid-argument", "runId and staffId are required.");
        }
        if (!label || label.length > 200) {
            throw new HttpsError("invalid-argument", "Adjustment label is required (max 200 chars).");
        }
        if (!["bonus", "deduction"].includes(type)) {
            throw new HttpsError("invalid-argument", "Adjustment type must be 'bonus' or 'deduction'.");
        }
        if (!Number.isFinite(amount) || amount <= 0 || amount > 1000000) {
            throw new HttpsError("invalid-argument", "Adjustment amount must be a finite number between 0.01 and 1,000,000.");
        }

        const runRef = db.collection("payroll_runs").doc(runId);
        const callerEmail = request.auth.token?.email || callerStaff.id;

        const txResult = await db.runTransaction(async (tx) => {
            const runSnap = await tx.get(runRef);
            if (!runSnap.exists) {
                throw new HttpsError("not-found", `Payroll run ${runId} does not exist.`);
            }

            const runData = runSnap.data() || {};
            const branchIds = Array.isArray(runData.branchIds) ? runData.branchIds.map(String) : [];
            if (!isCallerAuthorizedForBranches(callerStaff, branchIds)) {
                throw new HttpsError("permission-denied", "You do not have authorization to adjust this payroll run.");
            }

            const runStatus = (runData.status || "").toString().toLowerCase().trim();
            if (["paid", "archived", "cancelled", "voided", "deleted", "manager_review_required"].includes(runStatus)) {
                throw new HttpsError(
                    "failed-precondition",
                    `Cannot apply direct adjustments to a payroll run with status '${runStatus}'.`
                );
            }

            const linkedExpenseId = (runData.linkedExpenseId || `payroll_${runId}`).toString().trim();
            const expenseRef = db.collection("expenses").doc(linkedExpenseId);
            const expenseSnap = await tx.get(expenseRef);
            if (expenseSnap.exists) {
                const expData = expenseSnap.data() || {};
                const payments = Array.isArray(expData.paymentHistory) ? expData.paymentHistory : [];
                const paidTotal = payments.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                    (parseFloat(expData.paidAmount) || 0);
                const payableSt = (expData.payableStatus || "").toLowerCase().trim();
                if (paidTotal > 0.01 || ["paid", "partial", "completed"].includes(payableSt)) {
                    throw new HttpsError(
                        "failed-precondition",
                        "Cannot directly adjust a payroll run with recorded disbursements. Process a correction payable instead."
                    );
                }
            }

            // Verify staffId is part of the run summaries (all reads before writes)
            const summaries = Array.isArray(runData.summaries) ? runData.summaries : [];
            let staffSummary = summaries.find((s) => (s.staffId || s.staffEmail || "") === staffId);
            const subRef = runRef.collection("summaries").doc(staffId);
            const subSnap = await tx.get(subRef);
            if (!staffSummary && subSnap.exists) {
                staffSummary = subSnap.data();
            }
            if (!staffSummary) {
                throw new HttpsError(
                    "invalid-argument",
                    `Staff member ${staffId} is not included in this payroll run. Adjustments cannot be applied to arbitrary staff.`
                );
            }

            const existingAdjMap = runData.adjustments || {};
            const staffExistingAdjList = Array.isArray(existingAdjMap[staffId]) ? existingAdjMap[staffId] : [];

            // Idempotency check
            if (requestedOpId) {
                const dup = staffExistingAdjList.find((a) => a.operationId === requestedOpId || a.id === requestedOpId);
                if (dup) {
                    return {
                        success: true,
                        adjustmentId: dup.id || requestedOpId,
                        adjustedTotalNetPay: parseFloat(runData.adjustedTotalNetPay) || parseFloat(runData.totalNetPay) || 0,
                        staffNetPay: parseFloat(subSnap.data()?.adjustedNetPay ?? staffSummary.netPay) || 0,
                        idempotentReplay: true,
                    };
                }
            }

            if (staffExistingAdjList.length >= 50) {
                throw new HttpsError(
                    "failed-precondition",
                    "Maximum of 50 adjustments allowed per staff member per payroll run."
                );
            }

            const staffBaseNet = parseFloat(staffSummary.netPay) || 0;
            let currentStaffNet = staffBaseNet;
            for (const a of staffExistingAdjList) {
                const aAmt = parseFloat(a.amount) || 0;
                if (a.type === "bonus") currentStaffNet += aAmt;
                else if (a.type === "deduction") currentStaffNet -= aAmt;
            }

            const roundedAmount = Math.round(amount * 100) / 100;
            if (type === "deduction" && roundedAmount > currentStaffNet) {
                throw new HttpsError(
                    "failed-precondition",
                    `Deduction amount (${roundedAmount.toFixed(2)}) cannot exceed staff member's net pay (${currentStaffNet.toFixed(2)}).`
                );
            }

            const baseTotal = parseFloat(runData.totalNetPay) || 0;
            const newAdjMap = { ...existingAdjMap };
            const adjustmentId = requestedOpId || `adj_${Date.now()}_${Math.random().toString(36).substring(2, 7)}`;
            const updatedStaffAdjList = [
                ...staffExistingAdjList,
                {
                    id: adjustmentId,
                    operationId: adjustmentId,
                    type,
                    label,
                    amount: roundedAmount,
                    addedBy: callerEmail,
                    addedAt: new Date().toISOString(),
                },
            ];
            newAdjMap[staffId] = updatedStaffAdjList;

            let newAdjustedTotal = baseTotal;
            for (const list of Object.values(newAdjMap)) {
                if (Array.isArray(list)) {
                    for (const a of list) {
                        const aAmt = parseFloat(a.amount) || 0;
                        if (a.type === "bonus") newAdjustedTotal += aAmt;
                        else if (a.type === "deduction") newAdjustedTotal -= aAmt;
                    }
                }
            }

            if (newAdjustedTotal < 0) {
                throw new HttpsError(
                    "failed-precondition",
                    `Adjustment would result in a negative payroll total (${newAdjustedTotal.toFixed(2)}).`
                );
            }

            newAdjustedTotal = Math.round(newAdjustedTotal * 100) / 100;
            const staffNewNet = Math.round((type === "bonus" ? currentStaffNet + roundedAmount : currentStaffNet - roundedAmount) * 100) / 100;

            tx.update(runRef, {
                adjustments: newAdjMap,
                adjustedTotalNetPay: newAdjustedTotal,
                updatedAt: FieldValue.serverTimestamp(),
            });

            tx.set(subRef, {
                adjustedNetPay: staffNewNet,
                updatedAt: FieldValue.serverTimestamp(),
            }, { merge: true });

            if (expenseSnap.exists) {
                const expData = expenseSnap.data() || {};
                const payments = Array.isArray(expData.paymentHistory) ? expData.paymentHistory : [];
                const paidAmount = payments.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                    (parseFloat(expData.paidAmount) || 0);
                const balanceDue = Math.max(0, Math.round((newAdjustedTotal - paidAmount) * 100) / 100);

                tx.update(expenseRef, {
                    amount: newAdjustedTotal,
                    basePayrollAmount: baseTotal,
                    "payrollBreakdown.adjustedNetPay": newAdjustedTotal,
                    balanceDue,
                    updatedAt: FieldValue.serverTimestamp(),
                });
            }

            const auditRef = db.collection("payroll_audit_events").doc();
            tx.set(auditRef, {
                type: "payroll_adjustment_applied",
                runId,
                staffId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    adjustmentId,
                    type,
                    label,
                    amount: roundedAmount,
                    previousTotal: parseFloat(runData.adjustedTotalNetPay) || baseTotal,
                    newAdjustedTotal,
                },
            });

            return {
                success: true,
                adjustmentId,
                adjustedTotalNetPay: newAdjustedTotal,
                staffNetPay: staffNewNet,
            };
        });

        return txResult;
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 5. REMOVE PAYROLL ADJUSTMENT
    // ─────────────────────────────────────────────────────────────────────────
    exports.removePayrollAdjustment = onCall(runtimeOptions, async (request) => {
        await guardFeature("removePayrollAdjustment");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const runId = (data.runId || "").toString().trim();
        const staffId = (data.staffId || "").toString().trim();
        const adjustmentId = (data.adjustmentId || "").toString().trim();

        if (!runId || !staffId || !adjustmentId) {
            throw new HttpsError("invalid-argument", "runId, staffId, and adjustmentId are required.");
        }

        const runRef = db.collection("payroll_runs").doc(runId);
        const callerEmail = request.auth.token?.email || callerStaff.id;

        const txResult = await db.runTransaction(async (tx) => {
            const runSnap = await tx.get(runRef);
            if (!runSnap.exists) {
                throw new HttpsError("not-found", "Payroll run not found.");
            }

            const runData = runSnap.data() || {};
            const branchIds = Array.isArray(runData.branchIds) ? runData.branchIds.map(String) : [];
            if (!isCallerAuthorizedForBranches(callerStaff, branchIds)) {
                throw new HttpsError("permission-denied", "You do not have authorization to modify adjustments on this payroll run.");
            }

            const runStatus = (runData.status || "").toString().toLowerCase().trim();
            if (["paid", "archived", "cancelled", "voided", "deleted", "manager_review_required"].includes(runStatus)) {
                throw new HttpsError("failed-precondition", `Cannot modify adjustments on a '${runStatus}' payroll run.`);
            }

            const linkedExpenseId = (runData.linkedExpenseId || `payroll_${runId}`).toString().trim();
            const expenseRef = db.collection("expenses").doc(linkedExpenseId);
            const expenseSnap = await tx.get(expenseRef);
            if (expenseSnap.exists) {
                const expData = expenseSnap.data() || {};
                const payments = Array.isArray(expData.paymentHistory) ? expData.paymentHistory : [];
                const paidTotal = payments.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                    (parseFloat(expData.paidAmount) || 0);
                const payableSt = (expData.payableStatus || "").toLowerCase().trim();
                if (paidTotal > 0.01 || ["paid", "partial", "completed"].includes(payableSt)) {
                    throw new HttpsError("failed-precondition", "Cannot remove adjustments from a payroll run with recorded disbursements.");
                }
            }

            const subRef = runRef.collection("summaries").doc(staffId);
            const subSnap = await tx.get(subRef);

            const existingAdjMap = runData.adjustments || {};
            const staffExistingAdjList = Array.isArray(existingAdjMap[staffId]) ? existingAdjMap[staffId] : [];
            const adjIndex = staffExistingAdjList.findIndex((a) => a.id === adjustmentId || a.operationId === adjustmentId);
            if (adjIndex === -1) {
                throw new HttpsError("not-found", "Adjustment not found on this staff member's record.");
            }

            const removedAdj = staffExistingAdjList[adjIndex];
            const updatedStaffAdjList = staffExistingAdjList.filter((_, idx) => idx !== adjIndex);
            const newAdjMap = { ...existingAdjMap };
            newAdjMap[staffId] = updatedStaffAdjList;

            const baseTotal = parseFloat(runData.totalNetPay) || 0;
            let newAdjustedTotal = baseTotal;
            for (const list of Object.values(newAdjMap)) {
                if (Array.isArray(list)) {
                    for (const a of list) {
                        const aAmt = parseFloat(a.amount) || 0;
                        if (a.type === "bonus") newAdjustedTotal += aAmt;
                        else if (a.type === "deduction") newAdjustedTotal -= aAmt;
                    }
                }
            }
            if (newAdjustedTotal < 0) {
                throw new HttpsError("failed-precondition", `Removing this adjustment would result in a negative payroll total (${newAdjustedTotal.toFixed(2)}).`);
            }
            newAdjustedTotal = Math.round(newAdjustedTotal * 100) / 100;

            tx.update(runRef, {
                adjustments: newAdjMap,
                adjustedTotalNetPay: newAdjustedTotal,
                updatedAt: FieldValue.serverTimestamp(),
            });

            if (subSnap.exists) {
                const subData = subSnap.data() || {};
                const staffBaseNet = parseFloat(subData.netPay) || 0;
                let staffUpdatedNet = staffBaseNet;
                for (const a of updatedStaffAdjList) {
                    const aAmt = parseFloat(a.amount) || 0;
                    if (a.type === "bonus") staffUpdatedNet += aAmt;
                    else if (a.type === "deduction") staffUpdatedNet -= aAmt;
                }
                tx.update(subRef, {
                    adjustedNetPay: Math.round(staffUpdatedNet * 100) / 100,
                    updatedAt: FieldValue.serverTimestamp(),
                });
            }

            if (expenseSnap.exists) {
                const expData = expenseSnap.data() || {};
                const payments = Array.isArray(expData.paymentHistory) ? expData.paymentHistory : [];
                const paidAmount = payments.reduce((sum, p) => sum + (parseFloat(p?.amount) || 0), 0) ||
                    (parseFloat(expData.paidAmount) || 0);
                const balanceDue = Math.max(0, Math.round((newAdjustedTotal - paidAmount) * 100) / 100);

                tx.update(expenseRef, {
                    amount: newAdjustedTotal,
                    basePayrollAmount: baseTotal,
                    "payrollBreakdown.adjustedNetPay": newAdjustedTotal,
                    balanceDue,
                    updatedAt: FieldValue.serverTimestamp(),
                });
            }

            const auditRef = db.collection("payroll_audit_events").doc();
            tx.set(auditRef, {
                type: "payroll_adjustment_removed",
                runId,
                staffId,
                actor: callerEmail,
                actorUid: request.auth.uid,
                timestamp: FieldValue.serverTimestamp(),
                data: {
                    removedAdjustment: removedAdj,
                    previousTotal: parseFloat(runData.adjustedTotalNetPay) || baseTotal,
                    newAdjustedTotal,
                },
            });

            return {
                success: true,
                adjustedTotalNetPay: newAdjustedTotal,
            };
        });

        return txResult;
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 6. LOG PAYROLL AUDIT EVENT (Client Export / Activity Audit Trail)
    // ─────────────────────────────────────────────────────────────────────────
    exports.logPayrollAuditEvent = onCall(runtimeOptions, async (request) => {
        await guardFeature("logPayrollAuditEvent");
        const callerStaff = await getCallerStaff(request);
        const data = request.data || {};
        const type = (data.type || "").toString().trim();
        const runId = (data.runId || "").toString().trim();

        if (!type || !runId) {
            throw new HttpsError("invalid-argument", "type and runId are required.");
        }
        if (!ALLOWED_PAYROLL_AUDIT_EVENTS.has(type)) {
            throw new HttpsError("invalid-argument", `Unsupported payroll audit event type '${type}'.`);
        }

        const runSnap = await db.collection("payroll_runs").doc(runId).get();
        if (!runSnap.exists) {
            throw new HttpsError("not-found", `Payroll run ${runId} does not exist.`);
        }
        const runData = runSnap.data() || {};
        const runBranchIds = Array.isArray(runData.branchIds)
            ? runData.branchIds.map(String).filter(Boolean)
            : (runData.branchId ? [String(runData.branchId)] : []);
        if (!isCallerAuthorizedForBranches(callerStaff, runBranchIds)) {
            throw new HttpsError("permission-denied", "You are not authorized to log audit events for this payroll run.");
        }

        const callerEmail = request.auth.token?.email || callerStaff.id;
        const auditRef = db.collection("payroll_audit_events").doc();
        await auditRef.set({
            type,
            runId,
            actor: callerEmail,
            actorUid: request.auth.uid,
            timestamp: FieldValue.serverTimestamp(),
            data: data.data && typeof data.data === "object" ? data.data : {},
        });

        return { success: true };
    });

    // ─────────────────────────────────────────────────────────────────────────
    // 7. SAVE PAYROLL EMPLOYER CREDENTIALS (WPS Compliance)
    // ─────────────────────────────────────────────────────────────────────────
    exports.savePayrollEmployerCredentials = onCall(runtimeOptions, async (request) => {
        await guardFeature("savePayrollEmployerCredentials");
        const callerStaff = await getCallerStaff(request);
        if (!isCallerSuperAdmin(callerStaff)) {
            throw new HttpsError(
                "permission-denied",
                "Only super administrators or dev administrators can configure global WPS employer credentials."
            );
        }

        const data = request.data || {};
        const estId = (data.employerEstId || "").toString().trim();
        const bic = (data.payerBankBic || "").toString().trim().toUpperCase();
        const iban = (data.payerIban || "").toString().trim().toUpperCase().replace(/\s+/g, "");

        if (!estId || !/^\d{7,15}$/.test(estId)) {
            throw new HttpsError("invalid-argument", "Employer Establishment ID must be 7-15 numeric digits.");
        }
        if (!bic || bic.length < 8 || bic.length > 11) {
            throw new HttpsError("invalid-argument", "Payer Bank BIC must be a valid 8-11 character SWIFT/BIC code.");
        }
        if (!iban.startsWith("QA") || iban.length !== 29) {
            throw new HttpsError("invalid-argument", "Payer IBAN must be a valid 29-character Qatar IBAN starting with 'QA'.");
        }
        if (!isValidIbanChecksum(iban)) {
            throw new HttpsError("invalid-argument", "Payer IBAN failed international MOD-97 checksum validation.");
        }

        const callerEmail = request.auth.token?.email || callerStaff.id;
        const configRef = db.collection("payroll_config").doc("default");

        await configRef.set({
            wpsCredentials: {
                employerEstId: estId,
                payerBankBic: bic,
                payerIban: iban,
                updatedAt: FieldValue.serverTimestamp(),
                updatedBy: callerEmail,
            },
            updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });

        const auditRef = db.collection("payroll_audit_events").doc();
        await auditRef.set({
            type: "wps_employer_credentials_updated",
            actor: callerEmail,
            actorUid: request.auth.uid,
            timestamp: FieldValue.serverTimestamp(),
            data: {
                employerEstId: estId,
                payerBankBic: bic,
                maskedIban: `${iban.substring(0, 4)}...${iban.substring(iban.length - 4)}`,
            },
        });

        return {
            success: true,
            message: "Employer WPS credentials saved successfully.",
        };
    });
}

module.exports = { registerPayrollFunctions };
