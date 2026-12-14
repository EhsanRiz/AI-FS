/* The manager dashboard is where programme decisions get made, so each test
   pins one way it could mislead: a stale or capped number shown as current, a
   ranking without its reason, a blank screen in a meeting with no signal. */
const base = require('@playwright/test');
const { expect } = base;

const DAY = 86400000;
const ago = d => new Date(Date.now() - d * DAY).toISOString();

const MANAGER = {
  id: '00000000-0000-0000-0000-000000000001', name: 'Mpho Manager', phone: null,
  role: 'manager', username: 'mpho', assigned_site_ids: []
};
const SITES = [
  { id: 1, rc: 'Rothe', sub_area: 'Mahuu', district: 'Maseru', zone: 'Lowlands', farmers: 10, lat: -29.5, lon: 27.4, is_validation_site: false },
  { id: 2, rc: 'Kolo', sub_area: 'Kolo', district: 'Mafeteng', zone: 'Lowlands', farmers: 10, lat: -29.6, lon: 27.5, is_validation_site: true }
];
const BOOT = { supervisor: MANAGER, sites: SITES, farms: [], farmers: [], progress: { sites: [] } };

const PROGRESS = {
  targets: { validation_sites: 1, validation_farms: 3, readings_per_farm: 21 },
  totals: { visits: 40, farmers: 20, farmers_engaged: 12, ai_visits: 25, issues: 3,
            farms_complete: 1, readings: 30, samples: 2 },
  sites: [
    { site_id: 1, sub_area: 'Mahuu', is_validation_site: false, farmers_total: 10, farmers_engaged: 9, visits: 30 },
    { site_id: 2, sub_area: 'Kolo', is_validation_site: true, farmers_total: 10, farmers_engaged: 3, visits: 10,
      readings_done: 30, readings_target: 63, farms_complete: 1 }
  ],
  supervisors: [
    { id: 'a', name: 'Ana Mokoena', role: 'supervisor', active: true, visits: 30, visits_7d: 4, ai_visits: 20, last_synced_at: ago(1) },
    { id: 'b', name: 'Ben Thabo', role: 'supervisor', active: true, visits: 10, visits_7d: 0, ai_visits: 5, last_synced_at: ago(20) },
    { id: 'c', name: 'Cal Lebo', role: 'supervisor', active: true, visits: 0, visits_7d: 0, ai_visits: 0, last_synced_at: null }
  ]
};
const ACTIVITY = {
  visits: [
    { id: 'v1', supervisor: 'Ana Mokoena', site: 'Mahuu', farmer: 'F1', ai_administered: true,
      issue: '=cmd|pests', started_at: ago(2), synced_at: ago(1), gps_lat: -29.5, gps_flag: false, out_of_range: 0 }
  ],
  team: [
    { id: 'a', name: 'Ana Mokoena', role: 'supervisor', active: true, station: 'Mahuu', visits: 30, last_synced_at: ago(1) },
    { id: 'b', name: 'Ben Thabo', role: 'supervisor', active: true, station: 'Kolo', visits: 10, last_synced_at: ago(20) },
    { id: 'c', name: 'Cal Lebo', role: 'supervisor', active: true, station: 'Mahuu', visits: 0, last_synced_at: null }
  ]
};

function weekly() {
  // 12 Monday-start weeks; 4 visits a week recently, 2 a week before that
  const mon = new Date(); mon.setHours(0, 0, 0, 0); mon.setDate(mon.getDate() - ((mon.getDay() + 6) % 7));
  return Array.from({ length: 12 }, (_, i) => {
    const d = new Date(mon); d.setDate(d.getDate() - (11 - i) * 7);
    const wk = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    const recent = i >= 8;
    return { wk, visits: recent ? 4 : 2, ai_visits: recent ? 3 : 1, flagged: recent ? 0 : 1, readings: 0,
             new_farmers: recent ? 1 : 0, active_fs: 1 };
  });
}
const INSIGHTS = {
  generated_at: ago(0), weeks: 12, weekly: weekly(),
  quality: { visits: 40, flagged: 6, gps_missing: 2, gps_far: 3, out_of_range: 1, no_photo: 0, no_farmer: 0,
             ai_unanswered: 0, median_lag_h: 30, p90_lag_h: 120 },
  coverage: { farmers: 20, engaged: 12, new_28d: 4, new_prev_28d: 2, lapsed: 1 },
  issues: { total: 3, last_28d: 1, recent: [{ id: 'v1', issue: 'pests', at: ago(2), site: 'Mahuu', supervisor: 'Ana Mokoena' }] },
  supervisors: [
    { id: 'a', name: 'Ana Mokoena', station: 'Mahuu', active: true, visits: 30, visits_7d: 4, visits_28d: 16,
      visits_prev_28d: 10, active_days_28d: 12, ai_visits: 20, flagged: 2, issues: 3, median_lag_h: 20,
      last_fieldwork_at: ago(1), station_farmers: 10, station_engaged: 9 },
    { id: 'b', name: 'Ben Thabo', station: 'Kolo', active: true, visits: 10, visits_7d: 0, visits_28d: 0,
      visits_prev_28d: 6, active_days_28d: 0, ai_visits: 5, flagged: 4, issues: 0, median_lag_h: 100,
      last_fieldwork_at: ago(20), station_farmers: 10, station_engaged: 3 },
    { id: 'c', name: 'Cal Lebo', station: 'Mahuu', active: true, visits: 0, visits_7d: 0, visits_28d: 0,
      visits_prev_28d: 0, active_days_28d: 0, ai_visits: 0, flagged: 0, issues: 0, median_lag_h: null,
      last_fieldwork_at: null, station_farmers: 10, station_engaged: 9 }
  ],
  sites: [
    { site_id: 1, sub_area: 'Mahuu', farmers_total: 10, farmers_engaged: 9, farmers_lapsed: 1, visits_28d: 16, issues: 3, last_fieldwork_at: ago(1) },
    { site_id: 2, sub_area: 'Kolo', farmers_total: 10, farmers_engaged: 3, farmers_lapsed: 0, visits_28d: 0, issues: 0, last_fieldwork_at: ago(20) }
  ],
  validation: { readings_done: 30, readings_28d: 12, readings_target: 63 }
};
const EXPORT = [
  { visit_id: 'v1', fieldwork_at: ago(2), synced_at: ago(1), supervisor: 'Ana Mokoena', site: 'Mahuu',
    farmer: 'Mpho, "Senior"', advisory: 'AI', issue: '=cmd|pests', gps_lat: -29.5, gps_lon: 27.4,
    quality_flag: false, readings: { ph_1: 6.2, moisture_3: 21 } }
];

const test = base.test.extend({
  rpcs: async ({ page }, use) => {
    const state = { insights: INSIGHTS, calls: [] };
    await page.route('**/rest/v1/rpc/**', async route => {
      const fn = route.request().url().split('/rpc/')[1].split('?')[0];
      state.calls.push(fn);
      const reply = (status, body) => route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) });
      if (fn === 'fs_bootstrap') return reply(200, BOOT);
      if (fn === 'fs_progress') return reply(200, PROGRESS);
      if (fn === 'fs_activity') return reply(200, ACTIVITY);
      if (fn === 'fs_insights') {
        return state.insights ? reply(200, state.insights)
          : reply(404, { code: 'PGRST202', message: 'Could not find the function public.fs_insights' });
      }
      if (fn === 'fs_export_visits') return reply(200, EXPORT);
      return reply(200, {});
    });
    await page.route(/^https:\/\/(fonts|.*tile)\./, route => route.abort());
    await page.addInitScript(boot => {
      localStorage.setItem('fsm_token', 'test-token');
      localStorage.setItem('fsm_boot', JSON.stringify(boot));
      localStorage.setItem('fsm_me', JSON.stringify(boot.supervisor));
    }, BOOT);
    await use(state);
  }
});

test.describe('manager decision dashboard', () => {
  test('ranks who needs follow-up first, and says why', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    const rows = page.locator('.score-row');
    await expect(rows).toHaveCount(3);
    // follow-ups before on-track; Ana (on track) last
    await expect(rows.nth(2)).toContainText('Ana Mokoena');
    await expect(rows.nth(2)).toContainText('On track');
    const ben = rows.filter({ hasText: 'Ben Thabo' });
    await expect(ben).toContainText('Follow up');
    await expect(ben).toContainText('No fieldwork for 20 days');
    await expect(ben).toContainText('40% of visits have GPS or reading problems');
    await expect(rows.filter({ hasText: 'Cal Lebo' })).toContainText('No synced visits yet');
  });

  test('re-sorts the scorecard without refetching', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    await expect(page.locator('.score-row')).toHaveCount(3);
    const before = rpcs.calls.length;
    await page.selectOption('#scoreSort', 'visits');
    await expect(page.locator('.score-row').first()).toContainText('Ana Mokoena');
    expect(rpcs.calls.length).toBe(before);
  });

  test('compares the last 4 weeks with the 4 before and forecasts from the measured pace', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    const brief = page.locator('.card', { hasText: 'Decision brief' });
    await expect(brief.locator('.stat').first()).toContainText('16');      // 4 weeks × 4 visits
    await expect(brief.locator('.stat').first()).toContainText('▲ 8');     // vs 4 × 2
    // 8 farmers remain at 4 per 4 weeks = 1/week → 8 weeks
    await expect(brief).toContainText('8 farmers remain');
    await expect(brief).toContainText('~8 weeks');
    // 33 readings remain at 12 per 4 weeks = 3/week → 11 weeks
    await expect(brief).toContainText('~11 weeks');
    await expect(page.locator('.cstack')).toHaveCount(12);
  });

  test('lists the least-covered sites first', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    const sites = page.locator('.site-cov');
    await expect(sites.first()).toContainText('Kolo');
    await expect(sites.first()).toContainText('7 never visited');
    await expect(page.getByText('1 site with no fieldwork for 14+ days')).toBeVisible();
  });

  test('says so when it can only estimate (v15 not applied yet)', async ({ page, rpcs }) => {
    rpcs.insights = null;
    await page.goto('/index.html#/home');
    await expect(page.locator('.info-box', { hasText: 'estimates from the latest 1 visits' })).toBeVisible();
    // the scorecard still works from fs_progress
    await expect(page.locator('.score-row')).toHaveCount(3);
    await expect(page.locator('.score-row', { hasText: 'Cal Lebo' })).toContainText('Follow up');
  });

  test('shows the last good numbers, dated, when there is no signal', async ({ page, rpcs, context }) => {
    await page.goto('/index.html#/home');
    await expect(page.locator('.score-row')).toHaveCount(3);
    await context.setOffline(true);
    await page.evaluate(() => { bindDash(); });   // what reopening the dashboard does
    await expect(page.locator('.dash-meta.stale')).toContainText('Offline');
    await expect(page.locator('.dash-meta')).toContainText('Data as of');
    await expect(page.locator('.score-row')).toHaveCount(3);
    await context.setOffline(false);
  });

  test('does not keep programme data on a signed-out phone', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    await expect(page.locator('.score-row')).toHaveCount(3);
    expect(await page.evaluate(() => !!localStorage.getItem('fsm_dash'))).toBe(true);
    await page.evaluate(() => doLogout());
    expect(await page.evaluate(() => localStorage.getItem('fsm_dash'))).toBeNull();
  });

  test('exports every visit as a spreadsheet-safe CSV', async ({ page, rpcs }) => {
    await page.goto('/index.html#/home');
    const [download] = await Promise.all([
      page.waitForEvent('download'),
      page.click('[data-export]')
    ]);
    expect(download.suggestedFilename()).toMatch(/^fs-visits-\d{4}-\d{2}-\d{2}\.csv$/);
    const fs = require('fs');
    const csv = fs.readFileSync(await download.path(), 'utf8');
    const [header, row] = csv.replace(/^﻿/, '').trim().split('\r\n');
    expect(header.split(',')).toEqual(expect.arrayContaining(['visit_id', 'fieldwork_at', 'advisory', 'ph_1', 'k_3']));
    expect(row).toContain('"Mpho, ""Senior"""');   // quoted, quotes doubled
    expect(row).toContain("'=cmd|pests");         // never runs as a formula
    expect(row).toContain('-29.5');               // numbers left alone
    const cols = header.split(',');
    expect(row.split(',')[cols.indexOf('ph_1') + 1]).toBe('6.2');   // +1: the farmer cell holds a comma
  });
});
