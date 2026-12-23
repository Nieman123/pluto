const fill = require('./flutter-input.cjs');

// Types into the app's sign-in form; callers press "Sign in" themselves.
module.exports = async function fillSignIn(page, email, password) {
  await fill(page, 'Email', email);
  await fill(page, 'Password', password);
};
