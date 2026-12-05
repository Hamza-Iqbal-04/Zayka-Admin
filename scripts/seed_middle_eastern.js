const { initializeApp, cert, getApps } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const fs = require('fs');

const serviceAccountKeyPath = '/Users/jatinsingh/Downloads/pizzakings-a8935-firebase-adminsdk-fbsvc-6bbb87dea1.json';

if (!fs.existsSync(serviceAccountKeyPath)) {
  console.error(`Service account key not found at ${serviceAccountKeyPath}`);
  process.exit(1);
}

const serviceAccount = require(serviceAccountKeyPath);

let app;
if (!getApps().length) {
    app = initializeApp({
        credential: cert(serviceAccount),
        projectId: 'pizzakings-a8935'
    });
} else {
    app = getApps()[0];
}

const db = getFirestore(app);

async function run() {
  console.log('Fetching branches...');
  const branchesSnap = await db.collection('Branch').get();
  let branchIds = [];
  if (!branchesSnap.empty) {
      branchIds = branchesSnap.docs.map(d => d.id);
  } else {
      console.log('No branches found, using default [\'main\']');
      branchIds = ['main'];
  }
  
  console.log(`Using branchIds: ${branchIds.join(', ')}`);

  console.log('Seeding Middle Eastern Menu Data...');
  const batch = db.batch();
  
  // Create Categories
  const categories = [
    { id: 'cat_cold_mezze', name: 'Cold Mezze', sortOrder: 10 },
    { id: 'cat_hot_mezze', name: 'Hot Mezze', sortOrder: 20 },
    { id: 'cat_grills', name: 'Charcoal Grills', sortOrder: 30 },
    { id: 'cat_shawarma', name: 'Shawarma', sortOrder: 40 },
    { id: 'cat_mains', name: 'Main Courses', sortOrder: 50 },
    { id: 'cat_breads', name: 'Breads', sortOrder: 60 },
    { id: 'cat_desserts', name: 'Desserts', sortOrder: 70 },
    { id: 'cat_beverages', name: 'Beverages', sortOrder: 80 }
  ];

  for (const cat of categories) {
    const ref = db.collection('menu_categories').doc(cat.id);
    batch.set(ref, {
      id: cat.id,
      categoryId: cat.id,
      name: cat.name,
      title: cat.name,
      displayName: cat.name,
      description: `Authentic ${cat.name}`,
      branchIds,
      sortOrder: cat.sortOrder,
      isActive: true,
      active: true,
      visible: true,
      isVisible: true,
      createdAt: new Date(),
      updatedAt: new Date(),
      testData: true
    }, { merge: true });
  }

  // Ingredients
  const ingredients = [
    { id: 'ing_chickpeas', name: 'Chickpeas', category: 'dry_goods', unit: 'kg', cost: 6 },
    { id: 'ing_tahini', name: 'Tahini', category: 'dry_goods', unit: 'kg', cost: 22 },
    { id: 'ing_olive_oil', name: 'Olive Oil', category: 'dry_goods', unit: 'L', cost: 35 },
    { id: 'ing_lemon', name: 'Lemon', category: 'produce', unit: 'kg', cost: 5 },
    { id: 'ing_garlic', name: 'Garlic', category: 'produce', unit: 'kg', cost: 8 },
    { id: 'ing_eggplant', name: 'Eggplant', category: 'produce', unit: 'kg', cost: 6 },
    { id: 'ing_parsley', name: 'Parsley', category: 'produce', unit: 'bunch', cost: 2 },
    { id: 'ing_mint', name: 'Mint', category: 'produce', unit: 'bunch', cost: 2 },
    { id: 'ing_tomato', name: 'Tomato', category: 'produce', unit: 'kg', cost: 4.5 },
    { id: 'ing_cucumber', name: 'Cucumber', category: 'produce', unit: 'kg', cost: 4 },
    { id: 'ing_onion', name: 'Onion', category: 'produce', unit: 'kg', cost: 3.5 },
    { id: 'ing_lamb_mince', name: 'Lamb Mince', category: 'meat', unit: 'kg', cost: 48 },
    { id: 'ing_lamb_cubes', name: 'Lamb Cubes', category: 'meat', unit: 'kg', cost: 55 },
    { id: 'ing_chicken_breast', name: 'Chicken Breast', category: 'meat', unit: 'kg', cost: 28 },
    { id: 'ing_chicken_whole', name: 'Whole Chicken', category: 'meat', unit: 'kg', cost: 18 },
    { id: 'ing_arabic_bread', name: 'Arabic Bread', category: 'bakery', unit: 'pack', cost: 3 },
    { id: 'ing_rice', name: 'Basmati Rice', category: 'dry_goods', unit: 'kg', cost: 7 },
    { id: 'ing_pine_nuts', name: 'Pine Nuts', category: 'dry_goods', unit: 'kg', cost: 120 },
    { id: 'ing_dates', name: 'Dates', category: 'dry_goods', unit: 'kg', cost: 35 },
    { id: 'ing_yoghurt', name: 'Yoghurt', category: 'dairy', unit: 'kg', cost: 8 },
    { id: 'ing_sumac', name: 'Sumac', category: 'spices', unit: 'kg', cost: 45 },
    { id: 'ing_zaatar', name: 'Zaatar', category: 'spices', unit: 'kg', cost: 40 }
  ];

  for (const ing of ingredients) {
    const ref = db.collection('ingredients').doc(ing.id);
    const branchStocks = {};
    for (const bId of branchIds) branchStocks[bId] = 50; // default 50 units
    batch.set(ref, {
      id: ing.id,
      name: ing.name,
      category: ing.category,
      unit: ing.unit,
      costPerUnit: ing.cost,
      branchStocks,
      isActive: true,
      testData: true
    }, { merge: true });
  }

  // Recipes
  const recipes = [
    {
      id: 'rec_hummus', name: 'Hummus', prepTime: 10,
      ingredients: [
        { id: 'ing_chickpeas', qty: 0.2 }, { id: 'ing_tahini', qty: 0.05 }, { id: 'ing_lemon', qty: 0.02 }, { id: 'ing_garlic', qty: 0.01 }, { id: 'ing_olive_oil', qty: 0.02 }
      ],
      instructions: ['Blend cooked chickpeas until smooth', 'Add tahini, lemon juice, and garlic', 'Garnish with olive oil and serve']
    },
    {
      id: 'rec_mutabal', name: 'Mutabal', prepTime: 15,
      ingredients: [
        { id: 'ing_eggplant', qty: 0.3 }, { id: 'ing_tahini', qty: 0.05 }, { id: 'ing_lemon', qty: 0.02 }, { id: 'ing_garlic', qty: 0.01 }, { id: 'ing_olive_oil', qty: 0.02 }, { id: 'ing_yoghurt', qty: 0.05 }
      ],
      instructions: ['Roast eggplant on open flame', 'Peel and mash the eggplant', 'Mix with tahini, yoghurt, lemon, and garlic', 'Drizzle with olive oil']
    },
    {
      id: 'rec_tabouleh', name: 'Tabouleh', prepTime: 15,
      ingredients: [
        { id: 'ing_parsley', qty: 2 }, { id: 'ing_mint', qty: 0.5 }, { id: 'ing_tomato', qty: 0.1 }, { id: 'ing_onion', qty: 0.05 }, { id: 'ing_lemon', qty: 0.04 }, { id: 'ing_olive_oil', qty: 0.04 }
      ],
      instructions: ['Finely chop parsley, mint, tomatoes, and onions', 'Mix all ingredients together', 'Dress with lemon juice and olive oil just before serving']
    },
    {
      id: 'rec_fattoush', name: 'Fattoush', prepTime: 12,
      ingredients: [
        { id: 'ing_tomato', qty: 0.15 }, { id: 'ing_cucumber', qty: 0.15 }, { id: 'ing_onion', qty: 0.05 }, { id: 'ing_mint', qty: 0.5 }, { id: 'ing_arabic_bread', qty: 0.5 }, { id: 'ing_sumac', qty: 0.01 }, { id: 'ing_olive_oil', qty: 0.03 }
      ],
      instructions: ['Chop tomatoes, cucumbers, and onions', 'Toast or fry arabic bread pieces', 'Mix vegetables, add sumac, olive oil, and top with crispy bread']
    },
    {
      id: 'rec_lamb_kofta', name: 'Lamb Kofta', prepTime: 20,
      ingredients: [
        { id: 'ing_lamb_mince', qty: 0.25 }, { id: 'ing_parsley', qty: 0.5 }, { id: 'ing_onion', qty: 0.05 }, { id: 'ing_garlic', qty: 0.01 }
      ],
      instructions: ['Finely chop parsley and onions', 'Mix thoroughly with lamb mince and spices', 'Shape onto skewers and grill over charcoal']
    },
    {
      id: 'rec_shish_tawook', name: 'Shish Tawook', prepTime: 25,
      ingredients: [
        { id: 'ing_chicken_breast', qty: 0.25 }, { id: 'ing_garlic', qty: 0.02 }, { id: 'ing_lemon', qty: 0.02 }, { id: 'ing_yoghurt', qty: 0.05 }, { id: 'ing_olive_oil', qty: 0.01 }
      ],
      instructions: ['Cut chicken breast into cubes', 'Marinate in yoghurt, garlic, lemon, and olive oil for 4 hours', 'Skewer and grill until tender and slightly charred']
    },
    {
      id: 'rec_mixed_grill', name: 'Mixed Grill', prepTime: 30,
      ingredients: [
        { id: 'ing_lamb_mince', qty: 0.15 }, { id: 'ing_lamb_cubes', qty: 0.15 }, { id: 'ing_chicken_breast', qty: 0.15 }, { id: 'ing_garlic', qty: 0.02 }, { id: 'ing_onion', qty: 0.05 }
      ],
      instructions: ['Prepare one skewer of Kofta, one of Shish Tawook, and one of Lamb Tikka', 'Grill all skewers over charcoal', 'Serve with garlic sauce and grilled vegetables']
    },
    {
      id: 'rec_chicken_shawarma_wrap', name: 'Chicken Shawarma Wrap', prepTime: 10,
      ingredients: [
        { id: 'ing_chicken_whole', qty: 0.2 }, { id: 'ing_garlic', qty: 0.02 }, { id: 'ing_arabic_bread', qty: 1 }
      ],
      instructions: ['Shave marinated chicken from the spit', 'Spread garlic paste generousy on arabic bread', 'Add chicken, wrap tightly, and toast on a press']
    },
    {
      id: 'rec_lamb_machboos', name: 'Lamb Machboos', prepTime: 45,
      ingredients: [
        { id: 'ing_lamb_cubes', qty: 0.25 }, { id: 'ing_rice', qty: 0.2 }, { id: 'ing_onion', qty: 0.1 }, { id: 'ing_tomato', qty: 0.1 }, { id: 'ing_pine_nuts', qty: 0.01 }
      ],
      instructions: ['Boil lamb until tender with whole spices', 'Fry onions and tomatoes, add the lamb broth and rice', 'Cook until rice is tender and garnish with roasted pine nuts']
    },
    {
      id: 'rec_zaatar_manakeesh', name: 'Zaatar Manakeesh', prepTime: 15,
      ingredients: [
        { id: 'ing_zaatar', qty: 0.05 }, { id: 'ing_olive_oil', qty: 0.03 }, { id: 'ing_arabic_bread', qty: 1 }
      ],
      instructions: ['Mix zaatar with olive oil to form a paste', 'Spread on flatbread dough', 'Bake in a hot oven until crispy edges form']
    }
  ];

  for (const rec of recipes) {
    const ref = db.collection('recipes').doc(rec.id);
    const totalCost = rec.ingredients.reduce((acc, i) => {
      const ing = ingredients.find(x => x.id === i.id);
      return acc + (ing.cost * i.qty);
    }, 0);

    const mappedIngredients = rec.ingredients.map(i => {
      const ing = ingredients.find(x => x.id === i.id);
      return {
        id: ing.id,
        ingredientId: ing.id,
        ingredientName: ing.name,
        name: ing.name,
        quantity: i.qty,
        qty: i.qty,
        unit: ing.unit,
        costPerUnit: ing.cost,
        lineCost: ing.cost * i.qty,
        totalCost: ing.cost * i.qty
      };
    });

    batch.set(ref, {
      id: rec.id,
      recipeId: rec.id,
      name: rec.name,
      ingredients: mappedIngredients,
      instructions: rec.instructions,
      prepTimeMinutes: rec.prepTime,
      totalCost,
      costOfDish: totalCost,
      costPerServing: totalCost,
      yield: "1 portion",
      branchIds,
      testData: true
    }, { merge: true });
  }

  // Menu Items
  const menuItems = [
    { id: 'menu_hummus', name: 'Hummus', cat: 'cat_cold_mezze', rec: 'rec_hummus', price: 22, isVeg: true, isPopular: true },
    { id: 'menu_mutabal', name: 'Mutabal', cat: 'cat_cold_mezze', rec: 'rec_mutabal', price: 24, isVeg: true, isPopular: false },
    { id: 'menu_tabouleh', name: 'Tabouleh', cat: 'cat_cold_mezze', rec: 'rec_tabouleh', price: 26, isVeg: true, isPopular: true },
    { id: 'menu_fattoush', name: 'Fattoush', cat: 'cat_cold_mezze', rec: 'rec_fattoush', price: 26, isVeg: true, isPopular: true },
    { id: 'menu_lamb_kofta', name: 'Lamb Kofta', cat: 'cat_grills', rec: 'rec_lamb_kofta', price: 55, isVeg: false, isPopular: true },
    { id: 'menu_shish_tawook', name: 'Shish Tawook', cat: 'cat_grills', rec: 'rec_shish_tawook', price: 48, isVeg: false, isPopular: true },
    { id: 'menu_mixed_grill', name: 'Mixed Grill', cat: 'cat_grills', rec: 'rec_mixed_grill', price: 85, isVeg: false, isPopular: true },
    { id: 'menu_chicken_shawarma', name: 'Chicken Shawarma Wrap', cat: 'cat_shawarma', rec: 'rec_chicken_shawarma_wrap', price: 18, isVeg: false, isPopular: true },
    { id: 'menu_lamb_machboos', name: 'Lamb Machboos', cat: 'cat_mains', rec: 'rec_lamb_machboos', price: 65, isVeg: false, isPopular: false },
    { id: 'menu_zaatar_manakeesh', name: 'Zaatar Manakeesh', cat: 'cat_breads', rec: 'rec_zaatar_manakeesh', price: 15, isVeg: true, isPopular: true }
  ];

  for (const item of menuItems) {
    const ref = db.collection('menu_items').doc(item.id);
    const rec = recipes.find(x => x.id === item.rec);
    const cat = categories.find(x => x.id === item.cat);
    
    batch.set(ref, {
      id: item.id,
      menuItemId: item.id,
      name: item.name,
      description: `Authentic ${item.name} prepared fresh daily.`,
      price: item.price,
      finalPrice: item.price,
      categoryId: cat.id,
      categoryName: cat.name,
      recipeId: rec.id,
      recipeName: rec.name,
      prepTimeMinutes: rec.prepTime,
      isAvailable: true,
      available: true,
      isPopular: item.isPopular,
      isVeg: item.isVeg,
      branchIds,
      createdAt: new Date(),
      updatedAt: new Date(),
      testData: true
    }, { merge: true });
  }

  await batch.commit();
  console.log('Seeded Middle Eastern menu successfully!');
}

run().catch(console.error);
