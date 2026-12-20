const { onDocumentUpdated } = require("firebase-functions/v2/firestore");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");
const { logger } = require("firebase-functions");

const db = getFirestore();
const FIRESTORE_TRIGGER_REGION = process.env.FIRESTORE_REGION || 'me-central1';

// ─── Unit conversion map (mirrors IngredientService.convertUnit in Dart) ────
const CONVERSIONS = {
    kg: { g: 1000, lb: 2.20462, oz: 35.274 },
    g: { kg: 0.001, lb: 0.00220462, oz: 0.035274 },
    lb: { kg: 0.453592, g: 453.592, oz: 16 },
    oz: { kg: 0.0283495, g: 28.3495, lb: 0.0625 },
    L: { mL: 1000, gal: 0.264172, quart: 1.05669, pint: 2.11338, cup: 4.16667, tbsp: 67.628, tsp: 202.884 },
    mL: { L: 0.001, gal: 0.000264172, quart: 0.00105669, pint: 0.00211338, cup: 0.00416667, tbsp: 0.067628, tsp: 0.202884 },
    cup: { mL: 236.588, L: 0.236588, tbsp: 16, tsp: 48 },
    tbsp: { mL: 14.7868, L: 0.0147868, cup: 0.0625, tsp: 3 },
    tsp: { mL: 4.92892, L: 0.00492892, cup: 0.0208333, tbsp: 0.333333 },
    gal: { L: 3.78541, mL: 3785.41, quart: 4, pint: 8, cup: 16 },
    quart: { L: 0.946353, mL: 946.353, gal: 0.25, pint: 2, cup: 4 },
    pint: { L: 0.473176, mL: 473.176, gal: 0.125, quart: 0.5, cup: 2 },
};

const UNIT_NORMALIZE = {
    kilogram: 'kg', kilograms: 'kg', kgs: 'kg',
    gram: 'g', grams: 'g', gm: 'g', gms: 'g',
    pound: 'lb', pounds: 'lb', lbs: 'lb',
    ounce: 'oz', ounces: 'oz', ozs: 'oz',
    liter: 'L', litre: 'L', liters: 'L', litres: 'L', lt: 'L', ltr: 'L', ltrs: 'L',
    milliliter: 'mL', millilitre: 'mL', milliliters: 'mL', millilitres: 'mL', ml: 'mL',
    gallon: 'gal', gallons: 'gal',
    tablespoon: 'tbsp', tablespoons: 'tbsp', tbs: 'tbsp',
    teaspoon: 'tsp', teaspoons: 'tsp', ts: 'tsp',
};

function normalizeUnit(unit) {
    if (!unit) return '';
    const lower = unit.toLowerCase().trim();
    return UNIT_NORMALIZE[lower] || lower;
}

function convertUnit(qty, fromRaw, toRaw) {
    const from = normalizeUnit(fromRaw);
    const to = normalizeUnit(toRaw);
    if (!from || !to || from === to) return qty;
    const factor = CONVERSIONS[from]?.[to];
    if (factor === undefined) return null; // incompatible units
    return qty * factor;
}

/**
 * Compute recipe cost from ingredient lines and a pre-fetched ingredient data map.
 * Mirrors RecipeService._computeCostFromData in Dart.
 */
function computeRecipeCost(lines, ingredientDataMap) {
    let total = 0.0;
    for (const line of (lines || [])) {
        const { ingredientId, quantity, unit: lineUnit } = line;
        if (!ingredientId || !quantity || quantity <= 0) continue;

        const data = ingredientDataMap[ingredientId];
        if (!data) continue;

        const costPerUnit = Number(data.costPerUnit) || 0;
        const ingUnit = (data.unit || '').trim();

        let qty = quantity;
        if (lineUnit && ingUnit && lineUnit !== ingUnit) {
            const converted = convertUnit(qty, lineUnit, ingUnit);
            if (converted === null) continue; // incompatible units — skip line
            qty = converted;
        }

        if (qty > 0 && isFinite(qty)) {
            const rawYield = Number(line.yieldPercent ?? data.yieldPercent) || 100.0;
            const effectiveYield = (rawYield > 0 && rawYield <= 100) ? rawYield / 100.0 : 1.0;
            total += (costPerUnit * qty) / effectiveYield;
        }
    }
    return Math.round(total * 10000) / 10000; // 4 decimal places
}

exports.onIngredientUpdated = onDocumentUpdated({
    document: "ingredients/{ingredientId}",
    region: FIRESTORE_TRIGGER_REGION,
}, async (event) => {
    const ingredientId = event.params.ingredientId;
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();

    if (!before || !after) return;

    const oldCost = Number(before.costPerUnit) || 0;
    const newCost = Number(after.costPerUnit) || 0;

    // Skip if cost didn't actually change
    if (Math.abs(oldCost - newCost) < 0.000001) return;

    const ingredientName = after.name || 'An ingredient';
    const percentChange = oldCost > 0 ? Math.abs((newCost - oldCost) / oldCost) * 100 : 100;
    const direction = newCost > oldCost ? 'increased' : 'decreased';

    logger.info(`[onIngredientUpdated] ${ingredientName} cost ${direction} from ${oldCost} to ${newCost} (${percentChange.toFixed(1)}%)`);

    // ─── Step 1: Send alert if change is significant (>5%) ──────────────────
    if (percentChange > 5) {
        const message = `Price Alert: ${ingredientName} cost has ${direction} by ${percentChange.toFixed(1)}%. ` +
            `(From ${oldCost.toFixed(3)} to ${newCost.toFixed(3)}). ` +
            `Recipe costs have been automatically recalculated.`;
        try {
            await db.collection('app_notifications').add({
                title: `Ingredient Price ${direction === 'increased' ? 'Increase' : 'Decrease'}: ${ingredientName}`,
                body: message,
                type: 'inventory_alert',
                isRead: false,
                severity: direction === 'increased' ? 'high' : 'info',
                ingredientId,
                oldCost,
                newCost,
                percentChange: Math.round(percentChange * 10) / 10,
                timestamp: FieldValue.serverTimestamp(),
            });
        } catch (err) {
            logger.error(`[onIngredientUpdated] Failed to write alert:`, err);
        }
    }

    // ─── Step 2: Find all active recipes containing this ingredient ──────────
    // Uses the indexed ingredientIds array field on recipe documents.
    let affectedRecipes = [];
    try {
        const recipesSnap = await db.collection('recipes')
            .where('ingredientIds', 'array-contains', ingredientId)
            .where('isActive', '==', true)
            .get();
        affectedRecipes = recipesSnap.docs;
    } catch (err) {
        logger.error(`[onIngredientUpdated] Failed to query recipes:`, err);
        return;
    }

    if (affectedRecipes.length === 0) {
        logger.info(`[onIngredientUpdated] No active recipes contain ingredient ${ingredientId}. Done.`);
        return;
    }

    logger.info(`[onIngredientUpdated] Found ${affectedRecipes.length} affected recipe(s). Recalculating costs...`);

    // ─── Step 3: Gather all unique ingredient IDs across all affected recipes ─
    const allIngredientIds = new Set([ingredientId]);
    for (const recipeDoc of affectedRecipes) {
        const lines = recipeDoc.data().ingredients || [];
        for (const line of lines) {
            if (line.ingredientId) allIngredientIds.add(line.ingredientId);
        }
    }

    // ─── Step 4: Batch-fetch all ingredient data (cost + unit) ───────────────
    // Inject the already-known updated ingredient data to avoid a redundant read.
    const ingredientDataMap = {
        [ingredientId]: after,
    };
    const idsToFetch = Array.from(allIngredientIds).filter(id => id !== ingredientId);
    const chunkSize = 30;
    for (let i = 0; i < idsToFetch.length; i += chunkSize) {
        const chunk = idsToFetch.slice(i, i + chunkSize);
        try {
            const snaps = await Promise.all(chunk.map(id => db.collection('ingredients').doc(id).get()));
            for (const snap of snaps) {
                if (snap.exists) ingredientDataMap[snap.id] = snap.data();
            }
        } catch (err) {
            logger.error(`[onIngredientUpdated] Failed to fetch ingredient chunk:`, err);
        }
    }

    // ─── Step 5: Recalculate each recipe and propagate to menu items ─────────
    // Firestore batch max = 500 ops. Each recipe = 2 ops (recipe + menu_item).
    // So max 250 recipes per batch. We chunk at 200 to be safe.
    const BATCH_MAX = 200;
    let writeBatch = db.batch();
    let batchCount = 0;

    const menuItemsCol = db.collection('menu_items');
    const recipesCol = db.collection('recipes');
    const now = FieldValue.serverTimestamp();
    let totalUpdated = 0;

    const menuExistsMap = {};
    const linkedIds = [...new Set(affectedRecipes.map(d => (d.data().linkedMenuItemId || '').trim()).filter(Boolean))];
    for (let i = 0; i < linkedIds.length; i += chunkSize) {
        const chunk = linkedIds.slice(i, i + chunkSize);
        try {
            const snaps = await Promise.all(chunk.map(id => menuItemsCol.doc(id).get()));
            for (const snap of snaps) {
                menuExistsMap[snap.id] = snap.exists;
            }
        } catch (err) {
            logger.error(`[onIngredientUpdated] Failed to check linked menu_items:`, err);
        }
    }

    for (const recipeDoc of affectedRecipes) {
        const recipe = recipeDoc.data();
        const lines = recipe.ingredients || [];

        const newCostCalc = computeRecipeCost(lines, ingredientDataMap);
        const oldRecipeCost = Number(recipe.totalCost) || 0;

        // Skip write if cost hasn't actually changed (floating point safe)
        if (Math.abs(newCostCalc - oldRecipeCost) < 0.0001) continue;

        writeBatch.update(recipesCol.doc(recipeDoc.id), {
            totalCost: newCostCalc,
            updatedAt: now,
        });
        batchCount++;

        const linkedMenuItemId = (recipe.linkedMenuItemId || '').trim();
        if (linkedMenuItemId && menuExistsMap[linkedMenuItemId]) {
            writeBatch.update(
                menuItemsCol.doc(linkedMenuItemId),
                { dishCost: newCostCalc, recipeId: recipeDoc.id },
            );
            batchCount++;
        }

        totalUpdated++;

        if (batchCount >= BATCH_MAX) {
            await writeBatch.commit();
            writeBatch = db.batch();
            batchCount = 0;
        }
    }

    if (batchCount > 0) {
        await writeBatch.commit();
    }

    logger.info(`[onIngredientUpdated] Done. Updated ${totalUpdated} recipe(s) for ingredient "${ingredientName}".`);
});
