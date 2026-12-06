"""Render and exercise the real app locally with an in-memory family fixture."""
import argparse
import re
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]


def app_markup():
    source = (ROOT / "app/index.html").read_text()
    # Strip production client initialization, boot, and external assets before execution.
    source = re.sub(r"^<(?:link|script) [^\n]*https?://[^\n]*\n", "", source, flags=re.M)
    source = re.sub(r"^const (?:SB_URL|SB_KEY|PUSH_FN|VAPID_PUBLIC)=.*\n", "", source, flags=re.M)
    source = re.sub(r"^const sb=.*\n", "let sb;\n", source, flags=re.M)
    return source.replace("\nboot();", "\n")


FIXTURE = """() => {
  const fakeId = () => URL.createObjectURL(new Blob()).split('/').pop();
  const kid = {id:fakeId(),role:'child',display_name:'테스트아이',emoji:'🐣'};
  const parent = {id:fakeId(),role:'dad',display_name:'테스트아빠',emoji:'🧑'};
  const item = {id:fakeId(),emoji:'📱',name:'휴대폰 1시간',cost:2,weekend_only:true,timer_minutes:60};
  const stampEvents = [];
  const notifications = [];
  Object.defineProperty(Notification,'permission',{value:'granted'});
  Date.now = () => Date.parse('2026-12-06T01:00:00Z');
  USERS=[kid,parent]; KIDS=[kid]; PARENTS=[parent];
  Object.assign(STATE, {
    items:[item], allItems:[item], balances:{[kid.id]:20}, golds:[{child_id:kid.id,delta:1}],
    tickets:Array.from({length:2}, () => ({
      id:fakeId(),child_id:kid.id,item_id:item.id,item_name:item.name,item_emoji:item.emoji,
      status:'used',purchased_at:'2026-12-06T00:00:00Z',used_by:parent.id,
    })),
  });
  sb = {from(table) {
    return {
      insert(row) {
        if (table==='fam_extra_phone_hours') {
          return {select:() => ({single:() => new Promise(resolve => {
            window.finishRequest = () => resolve({data:{...row,id:fakeId()}});
          })})};
        }
        if (table==='fam_stamp_events') {
          stampEvents.push(row);
          STATE.balances[kid.id]+=row.delta;
          return {};
        }
        if (table==='fam_tickets') {
          STATE.tickets.unshift({status:'unused',purchased_at:new Date(Date.now()).toISOString(),...row,id:fakeId()});
          return {select:async () => ({data:[STATE.tickets[0]]})};
        }
        throw new Error('Unexpected fixture insert');
      },
      select() {
        if (table==='fam_stamp_events') return {eq:() => ({data:[{delta:STATE.balances[kid.id]}]})};
        return {eq:() => ({eq:() => ({count:0})})};
      },
      update(patch) {
        if (table!=='fam_extra_phone_hours') throw new Error('Unexpected fixture update');
        return {eq:(_,id) => ({eq:(_,status) => ({select:async () => {
          const row=STATE.extraPhoneHours.find(r=>r.id===id&&r.status===status);
          return {data:row?[Object.assign(row,patch)]:[]};
        }})})};
      },
    };
  }};
  refresh = async () => { updateCoin(); render(); };
  notifyParents = async () => {};
  notify = async (...args) => notifications.push(args);
  window.fixture = {
    show(role) {
      $('toastWrap').replaceChildren();
      ME=role==='child'?kid:parent;
      $('loginView').classList.add('hide');
      $('appView').classList.remove('hide');
      $('meEm').textContent=ME.emoji;
      $('meNm').textContent=ME.display_name;
      buildNav(); updateCoin(); go(role==='child'?'shop':'home');
    },
    stampEvents, notifications,
  };
  fixture.show('child');
}"""


def check_card(page, card, label, controls):
    card_rect = card.bounding_box()
    assert card_rect and card_rect["x"] >= 0 and card_rect["x"] + card_rect["width"] <= 390
    assert card_rect["y"] >= 0 and card_rect["y"] + card_rect["height"] <= 844
    assert page.evaluate("document.documentElement.scrollWidth") == 390
    px = []
    for name in controls:
        button = card.get_by_role("button", name=name, exact=True)
        assert button.evaluate("""button => {
          const r=button.getBoundingClientRect();
          return r.height>=44 && r.width>=44 &&
            button.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));
        }"""), name
        px.append(button.bounding_box())
    if len(px) == 2:
        assert px[1]["x"] - px[0]["x"] - px[0]["width"] >= 7.99
        assert abs(px[1]["y"] - px[0]["y"]) <= 1
    print(f"PASS {label} layout and {len(controls)} action targets")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shots", type=Path, default=ROOT.parent / "shots")
    parser.add_argument("--chromium", default="/usr/bin/google-chrome")
    args = parser.parse_args()
    args.shots.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.chromium, args=["--no-sandbox"])
        page = browser.new_page(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True)
        traffic, errors = [], []
        page.route("**/*", lambda route: (traffic.append(route.request.url), route.abort()))
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.set_content(app_markup())
        page.evaluate(FIXTURE)
        card = page.locator(".extraPhoneCard")

        check_card(page, card, "kid at cap", ["1시간 더 허락 요청"])
        expect(page.locator(".shopItem .buyBtn")).to_be_disabled()
        expect(page.get_by_role("button", name="골드로 바꾸기", exact=False)).to_be_visible()
        page.screenshot(path=args.shots / "kid-at-cap-request.png")
        card.get_by_role("button", name="1시간 더 허락 요청").tap()
        expect(card.get_by_role("status")).to_have_text("엄마 아빠 확인을 기다리고 있어요.")
        expect(card.get_by_role("button")).to_have_count(0)
        check_card(page, card, "kid pending before response", [])
        page.screenshot(path=args.shots / "kid-pending.png")
        page.evaluate("finishRequest()")
        page.wait_for_function("!BUSY")
        page.evaluate("fixture.show('dad')")
        expect(card).to_contain_text("120분 구매 · 현재 한도 120분")
        expect(card).to_contain_text("승인하면 오늘 한도가 180분이에요.")
        check_card(page, card, "parent review", ["승인", "거절"])
        page.screenshot(path=args.shots / "parent-approve.png")

        card.get_by_role("button", name="거절", exact=True).tap()
        expect(card).to_have_count(0)
        page.wait_for_function("!BUSY")
        page.evaluate("fixture.show('child')")
        card.get_by_role("button", name="1시간 더 허락 요청").tap()
        page.evaluate("finishRequest()")
        page.wait_for_function("!BUSY")
        page.evaluate("fixture.show('dad')")
        card.get_by_role("button", name="승인", exact=True).tap()
        expect(card).to_have_count(0)
        page.wait_for_function("!BUSY")
        page.evaluate("fixture.show('child')")
        expect(card).to_have_count(0)
        assert page.evaluate("weekendBlock(STATE.items[0])") is None
        buy_button = page.locator(".shopItem .buyBtn")
        expect(buy_button).to_be_enabled()
        page.once("dialog", lambda dialog: dialog.accept())
        buy_button.tap()
        expect(card.get_by_role("button", name="1시간 더 허락 요청")).to_be_visible()
        assert page.evaluate("fixture.stampEvents.map(r=>r.delta)") == [-2]
        assert page.evaluate("fixture.notifications.length") == 2
        assert not traffic and not errors, f"{len(traffic)} external requests, {len(errors)} page errors"
        print("PASS request, deny, request again, approve, spend stamps, and request at the raised cap")
        print("Browser: 4 passed, 0 failed")
        browser.close()


if __name__ == "__main__":
    main()
