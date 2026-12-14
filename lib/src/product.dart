///
/// Build with `--dart-define=PRODUCT_NAME=<name>`; `tool/package.dart` passes
/// the same value to the Windows and Linux runners and the installer. The
/// confirms it.
const productName = String.fromEnvironment(
  'PRODUCT_NAME',
  defaultValue: 'XEasyStudio',
);

/// Where a user writes for help (sign-in problems, a blocked account, a refund).
/// The owner's main mailbox (decision 2026-11-10).
const supportEmail = 'xeasystudio@gmail.com';

/// The public documentation (spec 045: the site and its setup guide are live
/// at this address; a build can point elsewhere with the define).
const documentationBaseUrl = String.fromEnvironment(
  'DOCUMENTATION_BASE_URL',
  defaultValue: 'https://xeasystudio.vercel.app',
);
