const admin = require('firebase-admin');
admin.initializeApp({ projectId: 'mddprod-2954f' });
const db = admin.firestore();

async function run() {
  const snap = await db.collection('Orders')
    .where('Order_type', '==', 'Delivery')
    .where('status', '==', 'pending')
    .limit(1)
    .get();
  
  if (snap.empty) {
    console.log('No pending delivery orders found to test.');
    process.exit(1);
  }
  
  const order = snap.docs[0];
  console.log('Found order to test:', order.id);
  
  // Simulate Admin App's exact writes:
  // 1. pos_service.dart transitionKdsOrder (writes preparing + autoAssignStarted in transaction)
  await order.ref.update({
    status: 'preparing',
    orderStatus: 'preparing',
    autoAssignStarted: admin.firestore.FieldValue.serverTimestamp(),
    lastAssignmentUpdate: admin.firestore.FieldValue.serverTimestamp()
  });
  console.log('Order updated to preparing + autoAssignStarted by client.');
  
  // 2. Client then immediately calls riderAssignmentAction (start_auto)
  // We can simulate what the callable does:
  setTimeout(async () => {
    await order.ref.update({
      status: 'needs_rider_assignment',
      orderStatus: 'needs_rider_assignment',
      autoAssignStarted: admin.firestore.FieldValue.serverTimestamp(),
      assignmentStatus: 'searching'
    });
    console.log('Simulated riderAssignmentAction (start_auto) overwrite complete.');
  }, 500); // 500ms delay to simulate network call
}
run();
