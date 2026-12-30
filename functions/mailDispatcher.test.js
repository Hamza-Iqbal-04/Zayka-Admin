'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  isValidEmailAddress,
  normalizeRecipientList,
  isAllowedAttachmentUrl,
  formatFromAddress,
  extractSenderLabelFromDoc,
  extractBranchIdFromMailDoc,
  extractReplyTo,
  resolveAttachments,
} = require('./mailDispatcher');

test('email validation and recipient normalization', () => {
  assert.equal(isValidEmailAddress('sales.ingridtech@gmail.com'), true);
  assert.equal(isValidEmailAddress('bad-email'), false);
  assert.deepEqual(
    normalizeRecipientList('Alice@Test.com, alice@test.com, invalid, bob@test.com'),
    ['alice@test.com', 'bob@test.com']
  );
  assert.deepEqual(
    normalizeRecipientList(['sales@a.com', 'sales@a.com', 'ops@b.com']),
    ['sales@a.com', 'ops@b.com']
  );
});

test('attachment URL allowlist blocks SSRF hosts and non-HTTPS', () => {
  assert.equal(
    isAllowedAttachmentUrl(
      'https://firebasestorage.googleapis.com/v0/b/qa-chowking.firebasestorage.app/o/po.pdf?alt=media'
    ),
    true
  );
  assert.equal(
    isAllowedAttachmentUrl('https://storage.googleapis.com/bucket/po.pdf'),
    true
  );
  assert.equal(
    isAllowedAttachmentUrl('http://firebasestorage.googleapis.com/o/po.pdf'),
    false
  );
  assert.equal(
    isAllowedAttachmentUrl('https://169.254.169.254/latest/meta-data'),
    false
  );
  assert.equal(
    isAllowedAttachmentUrl('https://evil.example.com/file.pdf'),
    false
  );
});

test('formatFromAddress includes branch name cleanly without duplicating Qore', () => {
  assert.equal(
    formatFromAddress({
      senderEmail: 'sales.ingridtech@gmail.com',
      brandOrBranchName: 'Chowking Al Mansoura',
    }),
    '"Chowking Al Mansoura via Qore ERP" <sales.ingridtech@gmail.com>'
  );
  assert.equal(
    formatFromAddress({
      senderEmail: 'sales.ingridtech@gmail.com',
      brandOrBranchName: 'Qore ERP',
    }),
    '"Qore ERP" <sales.ingridtech@gmail.com>'
  );
});

test('extractSenderLabelFromDoc combines brand and branch cleanly', () => {
  assert.equal(
    extractSenderLabelFromDoc({}, { brand: 'Chowking', name: 'Al Mansoura' }),
    'Chowking Al Mansoura'
  );
  assert.equal(
    extractSenderLabelFromDoc({}, { brand: 'Chowking', name: 'Chowking Dar Al Salam Mall' }),
    'Chowking Dar Al Salam Mall'
  );
  assert.equal(
    extractSenderLabelFromDoc({ fromName: 'Custom Branch' }, { brand: 'Chowking', name: 'Other' }),
    'Custom Branch'
  );
  assert.equal(extractSenderLabelFromDoc({}, null), 'Qore ERP');
});

test('extractBranchIdFromMailDoc and extractReplyTo resolve cleanly', () => {
  assert.equal(
    extractBranchIdFromMailDoc({ branchIds: ['Dar_Al_Salam_Mall'] }),
    'Dar_Al_Salam_Mall'
  );
  assert.equal(
    extractReplyTo({ replyTo: 'manager@chowking.com', requestedByEmail: 'john@email.com' }),
    'manager@chowking.com'
  );
  assert.equal(
    extractReplyTo({ requestedByEmail: 'john@email.com' }),
    'john@email.com'
  );
  assert.equal(extractReplyTo({}), null);
});

test('resolveAttachments skips disallowed URLs and fetches allowed ones', async () => {
  const fetched = [];
  const fakeFetch = async (url) => {
    fetched.push(url);
    return { data: Buffer.from('PDFBYTES') };
  };
  const out = await resolveAttachments(
    [
      {
        filename: 'po.pdf',
        contentType: 'application/pdf',
        path: 'https://firebasestorage.googleapis.com/v0/b/qa-chowking.firebasestorage.app/o/po.pdf?alt=media',
      },
      {
        filename: 'bad.pdf',
        path: 'https://evil.example.com/bad.pdf',
      },
    ],
    fakeFetch
  );
  assert.equal(out.length, 1);
  assert.equal(out[0].filename, 'po.pdf');
  assert.equal(out[0].content.toString(), 'PDFBYTES');
  assert.equal(fetched.length, 1);
});
