/* Field Supervisors correct farmer details themselves — a wrong phone number or
   a missing village should not need a message to the office. The station lock
   and the untouchable profile fields are enforced server-side; these tests pin
   what the app actually offers, and to whom. */
const { test, expect, BOOT, SITE } = require('./support/app-fixture');

const FARMER = BOOT.farmers[0];          // Bokang Khutlisi, site 1

function roleBoot(role) {
  return Object.assign({}, BOOT, {
    supervisor: Object.assign({}, BOOT.supervisor, { role: role })
  });
}

async function onFarmers(page, boot, calls) {
  await page.route('**/rest/v1/rpc/**', async route => {
    const fn = route.request().url().split('/rpc/')[1].split('?')[0];
    if (fn === 'fs_register_farmer') {
      calls.push(route.request().postDataJSON());
      return route.fulfill({ status: 200, contentType: 'application/json',
                             body: JSON.stringify({ ok: true, id: FARMER.id, created: false }) });
    }
    const body = fn === 'fs_bootstrap' ? boot : { sites: [], totals: {}, supervisors: [] };
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  });
  await page.route(/^https:\/\/(fonts|.*tile)\./, r => r.abort());
  await page.addInitScript(b => {
    localStorage.setItem('fsm_token', 'test-token');
    localStorage.setItem('fsm_boot', JSON.stringify(b));
    localStorage.setItem('fsm_me', JSON.stringify(b.supervisor));
  }, boot);
  await page.goto('/index.html#/farmers');
  await page.waitForSelector('.site-item');
}

test.describe('a Field Supervisor editing farmer details', () => {
  test('can open an existing farmer and change their details', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('supervisor'), calls);

    await page.click('[data-editfarmer="' + FARMER.id + '"]');
    await page.waitForSelector('#efName');

    // the form opens holding what is already on file, not blank
    expect(await page.inputValue('#efName')).toBe(FARMER.name);
    expect(await page.inputValue('#efVillage')).toBe(FARMER.village);

    await page.fill('#efVillage', 'Ha Nkhokho');
    await page.fill('#efPhone', '58001234');
    await page.click('[data-savefarmer="' + FARMER.id + '"]');

    await expect.poll(() => calls.length).toBeGreaterThan(0);
    const sent = calls[0].p_farmer;
    expect(sent.id).toBe(FARMER.id);          // an edit, not a new farmer
    expect(sent.village).toBe('Ha Nkhokho');
    expect(sent.phone).toBe('58001234');
    expect(sent.site_id).toBe(SITE.id);
  });

  test('is offered the edit only for farmers at their own station', async ({ page }) => {
    const boot = roleBoot('supervisor');
    boot.farmers = boot.farmers.concat([
      { id: 'cccccccc-0000-4000-8000-000000000001', site_id: 99,
        name: 'Someone Elsewhere', village: 'Far Away' }
    ]);
    const calls = [];
    await onFarmers(page, boot, calls);

    // the Farmers tab is scoped to the stations they capture at
    await expect(page.locator('[data-editfarmer="' + FARMER.id + '"]')).toHaveCount(1);
    await expect(page.locator('[data-editfarmer="cccccccc-0000-4000-8000-000000000001"]'))
      .toHaveCount(0);
  });

  test('a viewer gets no edit button at all', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('viewer'), calls);
    await expect(page.locator('[data-editfarmer]')).toHaveCount(0);
    await expect(page.locator('#btnRegFarmer')).toHaveCount(0);
  });

  test('cancel closes the form without sending anything', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('supervisor'), calls);
    await page.click('[data-editfarmer="' + FARMER.id + '"]');
    await page.waitForSelector('#efName');
    await page.fill('#efVillage', 'typed then abandoned');
    await page.click('[data-canceledit="1"]');
    await expect(page.locator('#efName')).toHaveCount(0);
    expect(calls).toEqual([]);
  });
});
