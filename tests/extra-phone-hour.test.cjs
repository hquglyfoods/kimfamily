const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const vm = require('node:vm');
const test = require('node:test');

const html = readFileSync(new URL('../app/index.html', 'file://' + __filename), 'utf8');
const helpers = html.slice(html.indexOf('const WEEKEND_CAP_MIN'), html.indexOf('/* ===== 티켓 타이머'));
const parentRole = html.match(/^function isParent.*$/m)[0];
const guard = html.slice(html.indexOf('async function guard('), html.indexOf('async function giveStamp('));
const pendingCopy = '엄마 아빠 확인을 기다리고 있어요.';
const item = { id: 'phone', weekend_only: true, timer_minutes: 60 };

function client(now = '2026-12-06T01:00:00Z', { noSchool, role = 'child', minutes = 120, settings } = {}) {
  const kid = { id: 'kid', role, settings, display_name: '테스트아이' };
  const parent = { id: 'parent', role: 'dad', display_name: '테스트아빠' };
  const mom = { id: 'mom', role: 'mom' };
  const gran = { id: 'gran', role: 'gran' };
  const messages = [], notifications = [], renders = [], inserts = [];
  const context = vm.createContext({
    Date: class extends Date { static now() { return Date.parse(now); } },
    BUSY: false, OFFLINE: false,
    ME: kid, USERS: [kid, parent, mom, gran], PARENTS: [parent, mom, gran], item,
    STATE: {
      tickets: Array.from({ length: minutes / 60 }, () => ({
        child_id: kid.id, item_id: item.id, purchased_at: now,
      })),
      items: [item],
      extraPhoneHours: [],
      noSchoolDays: noSchool ? [{ day_date: noSchool, status: 'approved' }] : [],
    },
    esc: String,
    nameOf: () => kid.display_name,
    toast: (_, message) => messages.push(message),
    render: () => renders.push(run('childExtraPhoneCard()')),
    notify: async (...notification) => notifications.push(notification),
    refresh: async () => {},
    sb: { from(table) {
      assert.equal(table, 'fam_extra_phone_hours');
      return { insert(row) {
        inserts.push(row);
        return { select: () => ({ single: async () => ({ data: { ...row, id: 'request' } }) }) };
      } };
    } },
  });
  const run = code => vm.runInContext(code, context);
  run(parentRole + helpers + guard);
  return { run, context, messages, notifications, renders, inserts, parent };
}

for (const [label, now, options, expectedDay] of [
  ['Saturday after UTC midnight', '2026-12-06T01:00:00Z', {}, '2026-12-05'],
  ['Sunday', '2026-12-06T15:00:00Z', {}, '2026-12-06'],
  ['Friday from 6 PM NY in EST', '2026-12-04T23:00:00Z', {}, '2026-12-04'],
  ['Friday from 6 PM NY in EDT', '2026-07-10T22:00:00Z', {}, '2026-07-10'],
  ['approved No School Day', '2026-12-08T15:00:00Z', { noSchool: '2026-12-08' }, '2026-12-08'],
  ['custom cap already reached', '2026-12-06T01:00:00Z', { minutes: 60, settings: { daily_cap_min: 60 } }, '2026-12-05'],
]) {
  test(`request allowed on ${label}`, async () => {
    const { run, notifications, inserts } = client(now, options);
    assert.match(run('childExtraPhoneCard()'), /1시간 더 허락 요청/);
    await run('requestExtraPhoneHour()');
    assert.deepEqual({ ...inserts[0] }, {
      child_id: 'kid', requested_by: 'kid', status: 'pending', day_date: expectedDay,
    });
    assert.equal(notifications.length, 1);
    assert.deepEqual(Array.from(notifications[0][0]), ['parent', 'mom']);
    assert.ok(run('childExtraPhoneCard()').includes(pendingCopy));
  });
}

for (const [label, now, options] of [
  ['below cap', '2026-12-06T01:00:00Z', { minutes: 60 }],
  ['before Friday cutoff', '2026-12-04T22:59:59Z', {}],
  ['unapproved weekday even with purchase exception', '2026-12-08T15:00:00Z', { settings: { weekday_ok: true } }],
  ['parent profile', '2026-12-06T01:00:00Z', { role: 'mom' }],
]) {
  test(`request refused for ${label}`, async () => {
    const { run, inserts } = client(now, options);
    assert.equal(run('childExtraPhoneCard()'), '');
    await run('requestExtraPhoneHour()');
    assert.equal(inserts.length, 0);
  });
}

test('request instantly shows pending, blocks repeated taps and restores request action on failure', async () => {
  const { run, context, notifications, messages, renders } = client();
  let resolveInsert, attempts = 0;
  context.sb.from = () => ({ insert() {
    attempts++;
    return { select: () => ({ single: () => new Promise(resolve => { resolveInsert = resolve; }) }) };
  } });
  const inFlight = run('requestExtraPhoneHour()');
  assert.ok(renders[0].includes(pendingCopy));
  assert.doesNotMatch(renders[0], /<button/);
  await run('requestExtraPhoneHour()');
  assert.equal(attempts, 1);
  resolveInsert({ error: { code: 'OTHER' } });
  await inFlight;
  assert.match(renders.at(-1), /1시간 더 허락 요청/);
  assert.match(messages.at(-1), /다시 시도/);
  assert.equal(notifications.length, 0);
});

test('duplicate pending refreshes and confirms the existing request without notifying again', async () => {
  const { run, context, messages, notifications } = client();
  context.sb.from = () => ({ insert: () => ({
    select: () => ({ single: async () => ({ error: { code: '23505' } }) }),
  }) });
  context.refresh = async () => run("STATE.extraPhoneHours=[{child_id:ME.id,day_date:nyDayKey(),status:'pending'}]");
  await run('requestExtraPhoneHour()');
  assert.equal(messages.at(-1), pendingCopy);
  assert.ok(run('childExtraPhoneCard()').includes(pendingCopy));
  assert.equal(notifications.length, 0);
});

test('approval hides the card, allows stamps again, and stacking is scoped to child and NY date', async () => {
  const { run, inserts } = client();
  assert.equal(run('weekendBlock(item).why'), 'cap');
  await run('requestExtraPhoneHour()');
  run("STATE.extraPhoneHours[0].status='approved'");
  assert.equal(run('kidRule(ME.id).cap'), 180);
  assert.equal(run('weekendBlock(item)'), null);
  assert.equal(run('childExtraPhoneCard()'), '');
  run('STATE.tickets.push({...STATE.tickets[0]})');
  assert.match(run('childExtraPhoneCard()'), /1시간 더 허락 요청/);
  await run('requestExtraPhoneHour()');
  assert.equal(inserts.length, 2);
  run("STATE.extraPhoneHours=[{id:'one',child_id:ME.id,day_date:nyDayKey(),status:'approved'},{id:'two',child_id:ME.id,day_date:nyDayKey(),status:'approved'}]");
  assert.equal(run('kidRule(ME.id).cap'), 240);
  assert.equal(run('kidRule("sibling").cap'), 120);
  assert.equal(run('kidRule(ME.id,nyDayKey("2026-12-06T04:59:59Z")).cap'), 240);
  assert.equal(run('kidRule(ME.id,nyDayKey("2026-12-06T05:00:00Z")).cap'), 120);
  run('ME.settings={daily_cap_min:90}');
  assert.equal(run('kidRule(ME.id).cap'), 210);
});

for (const role of ['dad', 'mom']) {
  test(`${role} sees dated cap and can approve or deny once, notifying only the child`, async () => {
    const { run, context, messages, notifications, parent } = client();
    run("STATE.extraPhoneHours=[{id:'request',child_id:ME.id,day_date:nyDayKey(),status:'pending'}]");
    context.ME = { ...parent, role };
    const card = run('parentExtraPhoneCard()');
    assert.match(card, /테스트아이.*2026-12-05/);
    assert.match(card, /120분 구매 · 현재 한도 120분/);
    assert.match(card, /오늘 한도가 180분/);
    assert.match(card, />승인<.*\n.*>거절</);
    const decisions = [];
    const alreadyDecided = new Set();
    context.sb.from = table => {
      assert.equal(table, 'fam_extra_phone_hours');
      return { update(decision) {
        decisions.push({ ...decision });
        return { eq(key, id) {
          assert.equal(key, 'id');
          return { eq(statusKey, status) {
            assert.deepEqual([statusKey, status], ['status', 'pending']);
            return { select: async () => {
              if (alreadyDecided.has(id)) return { data: [] };
              alreadyDecided.add(id);
              return { data: [{ child_id: 'kid', day_date: '2026-12-05' }] };
            } };
          } };
        } };
      } };
    };
    await run("decideExtraPhoneHour('request',true)");
    await run("decideExtraPhoneHour('request',true)");
    assert.match(messages.at(-1), /이미 확인한/);
    await run("decideExtraPhoneHour('next',false)");
    assert.deepEqual(decisions, [
      { status: 'approved', approved_by: 'parent' },
      { status: 'approved', approved_by: 'parent' },
      { status: 'denied', denied_by: 'parent' },
    ]);
    assert.equal(notifications.length, 2);
    assert.ok(notifications.every(([ids]) => ids.length === 1 && ids[0] === 'kid'));
    assert.match(notifications[0][3], /1시간.*스탬프/);
    assert.match(notifications[1][3], /오늘은/);
  });
}

for (const role of ['gran', 'child']) {
  test(`${role} cannot see the review card or submit either decision`, async () => {
    const { run, context, notifications } = client(undefined, { role });
    run("STATE.extraPhoneHours=[{id:'request',child_id:'kid',day_date:nyDayKey(),status:'pending'}]");
    assert.equal(run('isParent(ME)'), role === 'gran');
    let requests = 0;
    context.sb.from = () => { requests++; };
    const card = run('parentExtraPhoneCard()');
    await run("decideExtraPhoneHour('request',true)");
    await run("decideExtraPhoneHour('request',false)");
    assert.deepEqual({ card, requests }, { card: '', requests: 0 });
    assert.equal(notifications.length, 0);
  });
}

test('gran still sees and approves a No School Day from the parent card', async () => {
  const { run, context } = client(undefined, { role: 'gran' });
  run("STATE.noSchoolDays=[{id:'day',day_date:'2026-12-07',requested_by:'child',status:'pending'}]");
  assert.match(run('parentNoSchoolCard()'), /decideNoSchoolDay\('day',true\)/);
  let update;
  context.ME = { id: 'gran', role: 'gran' };
  context.KIDS = [{ id: 'child' }];
  context.sb.from = table => ({ update(decision) {
    update = { table, ...decision };
    return { eq: () => ({ eq: () => ({ select: async () => ({ data: [{ day_date: '2026-12-07' }] }) }) }) };
  } });
  await run("decideNoSchoolDay('day',true)");
  assert.deepEqual(update, { table: 'fam_no_school_days', status: 'approved', approved_by: 'gran' });
});

test('core refresh loads current approvals and historical pending reviews across NY midnight', async () => {
  const { run, context, parent } = client('2026-12-06T15:00:00Z');
  context.ME = parent;
  const current = { id: 'current', child_id: 'kid', day_date: '2026-12-06', status: 'approved' };
  const pending = { id: 'old', child_id: 'kid', day_date: '2026-12-05', status: 'pending' };
  const historic = { id: 'historic', child_id: 'kid', day_date: '2026-12-05', status: 'approved' };
  const archivedTicket = { child_id: 'kid', item_id: item.id, purchased_at: '2026-12-06T04:59:59Z' };
  const calls = [];
  const noop = () => {};
  Object.assign(context, {
    KIDS: [], INVEST_ON: false, expireOldVotes: noop, saveOffline: noop,
    updateCoin: noop, updateSticker: noop, updateBadges: noop, render: noop,
    sb: { from(table) {
      const filters = {};
      const query = { then(resolve) {
        calls.push({ table, filters });
        let data = [];
        if (table === 'fam_extra_phone_hours') data = filters.eq ? [historic] : [pending, current];
        if (table === 'fam_store_items') data = [item];
        if (table === 'fam_tickets' && filters.in) data = [
          archivedTicket, { ...archivedTicket, paid_gold: true },
          { ...archivedTicket, purchased_at: '2026-12-06T05:00:00Z' },
        ];
        resolve({ data });
      } };
      for (const method of ['select', 'order', 'limit', 'eq', 'neq', 'or', 'in', 'gte', 'lt']) {
        query[method] = (...args) => {
          filters[method] = args;
          return query;
        };
      }
      return query;
    } },
  });
  run(html.slice(html.indexOf('async function refreshCore()'), html.indexOf('/* ===== 오프라인 대응')));
  await run('refreshCore()');
  assert.equal(run('kidRule("kid").cap'), 180);
  assert.match(run('parentExtraPhoneCard()'), /60분 구매 · 현재 한도 180분/);
  assert.match(run('parentExtraPhoneCard()'), /신청 날짜의 한도가 240분/);
  const originalQuery = calls.find(({ table, filters }) => table === 'fam_extra_phone_hours' && filters.or);
  assert.deepEqual(originalQuery.filters.or, ['status.eq.pending,and(status.eq.approved,day_date.gte.2026-12-06)']);
  const historyQuery = calls.find(({ table, filters }) => table === 'fam_tickets' && filters.in);
  assert.deepEqual(historyQuery.filters.lt, ['purchased_at', '2026-12-06T06:00:00.000Z']);
});
