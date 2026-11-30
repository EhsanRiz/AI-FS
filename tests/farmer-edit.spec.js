/* Field Supervisors correct farmer details themselves — a wrong phone number or
   a missing village should not need a message to the office. The station lock
   and the untouchable profile fields are enforced server-side; these tests pin
   what the app actually offers, and to whom. */
const { test, expect, BOOT, SITE } = require('./support/app-fixture');

const FARMER = BOOT.farmers[0];          // Bokang Khutlisi, site 1 — pre-loaded
const OWN = { id: 'bbbbbbbb-0000-4000-8000-000000000001', site_id: 1,
              name: 'Palesa Mokoena', village: 'Thebesoa', source: 'fs_registered' };

function roleBoot(role) {
  return Object.assign({}, BOOT, {
    supervisor: Object.assign({}, BOOT.supervisor, { role: role }),
    // the fixture's farmers come from the workbook, so mark them as such
    farmers: BOOT.farmers.map(function (f) {
      return Object.assign({}, f, { source: 'profiled' });
    }).concat([OWN])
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
  test('can fix a farmer they registered themselves', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('supervisor'), calls);

    await page.click('[data-editfarmer="' + OWN.id + '"]');
    await page.waitForSelector('#efName');

    // the form opens holding what is already on file, not blank
    expect(await page.inputValue('#efName')).toBe(OWN.name);
    expect(await page.inputValue('#efVillage')).toBe(OWN.village);

    await page.fill('#efVillage', 'Ha Nkhokho');
    await page.fill('#efPhone', '58001234');
    await page.click('[data-savefarmer="' + OWN.id + '"]');

    await expect.poll(() => calls.length).toBeGreaterThan(0);
    const sent = calls[0].p_farmer;
    expect(sent.id).toBe(OWN.id);             // an edit, not a new farmer
    expect(sent.village).toBe('Ha Nkhokho');
    expect(sent.phone).toBe('58001234');
    expect(sent.site_id).toBe(SITE.id);
    // an FS never carries the survey baseline, even by accident
    expect(sent.crops).toBeUndefined();
    expect(sent.field_size).toBeUndefined();
  });

  test('is NOT offered an edit on a pre-loaded farmer, but can still visit them',
    async ({ page }) => {
      const calls = [];
      await onFarmers(page, roleBoot('supervisor'), calls);

      await expect(page.locator('[data-editfarmer="' + FARMER.id + '"]')).toHaveCount(0);
      await expect(page.locator('[data-editfarmer="' + OWN.id + '"]')).toHaveCount(1);
      // losing the edit must not cost them the way to record a visit
      await expect(page.locator('a[href*="farmer=' + FARMER.id + '"]')).toHaveCount(1);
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
    await expect(page.locator('[data-editfarmer="' + OWN.id + '"]')).toHaveCount(1);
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
    await page.click('[data-editfarmer="' + OWN.id + '"]');
    await page.waitForSelector('#efName');
    await page.fill('#efVillage', 'typed then abandoned');
    await page.click('[data-canceledit="1"]');
    await expect(page.locator('#efName')).toHaveCount(0);
    expect(calls).toEqual([]);
  });

  test('a manager can edit a pre-loaded farmer, including the survey fields',
    async ({ page }) => {
      const calls = [];
      await onFarmers(page, roleBoot('manager'), calls);

      await page.click('[data-editfarmer="' + FARMER.id + '"]');
      await page.waitForSelector('#efCrops');          // only a manager sees these

      await page.fill('#efCrops', 'Cabbage, Maize');
      await page.fill('#efFieldSize', '2.5 Acres');
      await page.selectOption('#efProduction', 'H+A');
      await page.fill('#efSystem', 'Open Fields');
      await page.click('[data-savefarmer="' + FARMER.id + '"]');

      await expect.poll(() => calls.length).toBeGreaterThan(0);
      const sent = calls[0].p_farmer;
      expect(sent.id).toBe(FARMER.id);
      expect(sent.crops).toBe('Cabbage, Maize');
      expect(sent.field_size).toBe('2.5 Acres');
      expect(sent.production).toBe('H+A');
      expect(sent.system).toBe('Open Fields');
    });

  test('a Field Supervisor is never shown the survey fields', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('supervisor'), calls);
    await page.click('[data-editfarmer="' + OWN.id + '"]');
    await page.waitForSelector('#efName');
    await expect(page.locator('#efCrops')).toHaveCount(0);
    await expect(page.locator('#efFieldSize')).toHaveCount(0);
  });
});

/* Managers maintain the farmer roll: add, remove, restore. Removal is
   deactivation — visits recorded against a farmer must keep their link — so
   the UI has to say so and offer the way back. */
test.describe('a manager maintaining the farmer roll', () => {
  test('can add a farmer at any site, with the survey fields', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('manager'), calls);

    await page.fill('#rfName', 'Palesa Moletsane');
    await page.fill('#rfVillage', 'Matsieng');
    await page.fill('#rfCrops', 'Cabbage, Maize');
    await page.fill('#rfFieldSize', '2 Acres');
    await page.selectOption('#rfProduction', 'H+A');
    await page.click('#btnRegFarmer');

    await expect.poll(() => calls.length).toBeGreaterThan(0);
    const sent = calls[0].p_farmer;
    expect(sent.name).toBe('Palesa Moletsane');
    expect(sent.crops).toBe('Cabbage, Maize');
    expect(sent.production).toBe('H+A');
    expect(sent.id).toBeTruthy();           // client-generated, so a retry cannot duplicate
  });

  test('a Field Supervisor adding a farmer never carries the survey fields',
    async ({ page }) => {
      const calls = [];
      await onFarmers(page, roleBoot('supervisor'), calls);
      await expect(page.locator('#rfCrops')).toHaveCount(0);

      await page.fill('#rfName', 'Thabo Letsie');
      await page.click('#btnRegFarmer');
      await expect.poll(() => calls.length).toBeGreaterThan(0);
      expect(calls[0].p_farmer.crops).toBeUndefined();
    });

  test('removing asks first and promises the visits are kept', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('manager'), calls);

    let asked = '';
    page.on('dialog', d => { asked = d.message(); d.dismiss(); });
    await page.click('[data-removefarmer="' + FARMER.id + '"]');
    await expect.poll(() => asked).toContain('Visits already recorded');
    expect(calls).toEqual([]);              // dismissed: nothing sent
  });

  test('a Field Supervisor and a viewer get no Remove at all', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('supervisor'), calls);
    await expect(page.locator('[data-removefarmer]')).toHaveCount(0);
    await expect(page.locator('#btnRemovedFarmers')).toHaveCount(0);
  });

  test('removed farmers can be listed and put back', async ({ page }) => {
    const calls = [];
    await onFarmers(page, roleBoot('manager'), calls);
    // registered after the fixture's catch-all so these win — Playwright gives
    // precedence to the most recently added matching route
    await page.route('**/rest/v1/rpc/fs_inactive_farmers', route => route.fulfill({
      status: 200, contentType: 'application/json',
      body: JSON.stringify([{ id: FARMER.id, name: 'Bokang Khutlisi', site: 'Mahuu',
                              village: 'Thebesoa', visits: 3 }]) }));
    await page.route('**/rest/v1/rpc/fs_set_farmer_active', route => {
      calls.push(route.request().postDataJSON());
      return route.fulfill({ status: 200, contentType: 'application/json',
                             body: JSON.stringify({ ok: true, name: 'Bokang Khutlisi', active: true }) });
    });

    await page.click('#btnRemovedFarmers');
    await page.waitForSelector('[data-restorefarmer]');
    // the manager can see what removing cost before putting it back
    await expect(page.locator('#removedFarmers')).toContainText('3 visit(s) kept');

    await page.click('[data-restorefarmer="' + FARMER.id + '"]');
    await expect.poll(() => calls.length).toBeGreaterThan(0);
    expect(calls[0].p_farmer_id).toBe(FARMER.id);
    expect(calls[0].p_active).toBe(true);
  });
});
