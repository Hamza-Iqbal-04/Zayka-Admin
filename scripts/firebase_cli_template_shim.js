const fs = require('fs');

const originalReadFileSync = fs.readFileSync.bind(fs);

fs.readFileSync = function patchedReadFileSync(path, options) {
  const filePath = String(path || '');
  if (filePath.endsWith('/firebase-tools/lib/templates/hosting/init.js')) {
    return '/*--CONFIG--*/\n/*--EMULATORS--*/\n';
  }
  if (filePath.includes('/firebase-tools/lib/templates/')) {
    if (filePath.endsWith('.json')) return '{}\n';
    if (filePath.endsWith('.rules')) return 'rules_version = "2";\nservice cloud.firestore { match /databases/{database}/documents { match /{document=**} { allow read, write: if false; } } }\n';
    if (filePath.endsWith('.js')) return '/* template shim */\n';
    return '\n';
  }
  return originalReadFileSync(path, options);
};
