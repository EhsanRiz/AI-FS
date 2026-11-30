/* v11: a deactivated account's sign-in refusal arrives as data ({error: …})
   so the server can commit its alert log. The client must show it exactly
   like a raised error and must not half-sign-in. */
const { test, expect } = require('./support/app-fixture');

test('an {error} response from fs_login shows the red box and stores no token',
  async ({ page }) => {
    await page.route('**/rest/v1/rpc/**', async route => {
      const fn = route.request().url().split('/rpc/')[1].split('?')[0];
      const body = fn === 'fs_login' ? { error: 'Invalid name/phone or PIN' } : {};
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
    });
    await page.route(/^https:\/\/(fonts|.*tile)\./, route => route.abort());

    await page.goto('/index.html#/login');
    await page.fill('#phone', 'mantsatsi');
    await page.fill('#pin', '5678');
    await page.click('#btnLogin');

    await expect(page.locator('#loginError')).toContainText('Invalid name/phone or PIN');
    expect(await page.evaluate(() => localStorage.getItem('fsm_token'))).toBeNull();
    expect(await page.evaluate(() => localStorage.getItem('fsm_me'))).toBeNull();
    // the form recovers for another try
    await expect(page.locator('#btnLogin')).toBeEnabled();
  });
