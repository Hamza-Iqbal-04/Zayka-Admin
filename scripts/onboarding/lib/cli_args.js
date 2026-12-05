'use strict';

/**
 * CLI Argument Parser
 * Parses and normalises command-line arguments for the provisioning script.
 */

function parseArgs(argv) {
  const args = {
    help:             false,
    dryRun:           false,
    verbose:          false,
    name:             null,
    projectId:        null,
    adminEmail:       null,
    adminName:        null,
    adminPhone:       null,
    adminPassword:    null,
    branchName:       'Main Branch',
    branchPhone:      null,
    branchAddress:    null,
    branchCity:       null,
    branchCountry:    'QA',
    tier:             'elite',
    subscriptionDays: 365,
    currency:         'QAR',
    recaptchaKey:     null,   // Optional: reCAPTCHA v3 site key for Firebase App Check
    rulesDeployOnly:  false,
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const next = argv[i + 1];

    const consume = () => { i++; return next; };

    switch (arg) {
      case '--help':     case '-h':  args.help     = true; break;
      case '--dry-run':  case '-n':  args.dryRun   = true; break;
      case '--verbose':  case '-v':  args.verbose  = true; break;
      case '--rules-deploy-only':    args.rulesDeployOnly = true; break;

      case '--name':             args.name             = consume(); break;
      case '--project-id':       args.projectId        = consume(); break;
      case '--admin-email':      args.adminEmail       = consume(); break;
      case '--admin-name':       args.adminName        = consume(); break;
      case '--admin-phone':      args.adminPhone       = consume(); break;
      case '--admin-password':   args.adminPassword    = consume(); break;
      case '--branch-name':      args.branchName       = consume(); break;
      case '--branch-phone':     args.branchPhone      = consume(); break;
      case '--branch-address':   args.branchAddress    = consume(); break;
      case '--branch-city':      args.branchCity       = consume(); break;
      case '--branch-country':   args.branchCountry    = consume(); break;
      case '--tier':             args.tier             = consume()?.toLowerCase(); break;
      case '--currency':         args.currency         = consume()?.toUpperCase(); break;
      case '--recaptcha-key':    args.recaptchaKey     = consume(); break;
      case '--subscription-days':
        args.subscriptionDays = parseInt(consume(), 10);
        break;
      default:
        if (arg.startsWith('--')) {
          console.warn(`[warn] Unknown flag: ${arg}`);
        }
    }
  }

  // Normalise
  if (args.projectId) args.projectId = args.projectId.trim().toLowerCase();
  if (args.adminEmail) args.adminEmail = args.adminEmail.trim().toLowerCase();
  if (args.name) args.name = args.name.trim();
  if (args.adminName) args.adminName = args.adminName.trim();

  return args;
}

module.exports = { parseArgs };
