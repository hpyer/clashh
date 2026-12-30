import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

const read = file => readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8');
const code = read('common/PageTransition').replace(/^import .*;|^@Observed/gm, '').replace(/export /g, '');
const operations = { PUSH: 1, POP: 2, REPLACE: 3 };
const curve = { EaseInOut: 'ease' };
const { PageFade, PAGE_FADE_MS } = new Function('NavigationOperation', 'Curve',
  stripTypeScriptTypes(code) + ';return {PageFade,PAGE_FADE_MS};')(operations, curve);

test('push and back fade only the upper destination, and finish with the system animation', () => {
  const fade = new PageFade();
  const navBar = { index: -1 };
  const settings = { index: 0, name: 'settings' };
  const about = { index: 1, name: 'about' };
  for (const [lower, upper] of [[navBar, settings], [settings, about]]) {
    for (const entering of [true, false]) {
      let finished = false, finish;
      const context = { animateTo(options, apply) {
        assert.ok(options.duration >= 300);
        assert.equal(options.curve, curve.EaseInOut);
        assert.equal(fade.opacityFor(upper.name), entering ? 0 : 1);
        assert.equal(fade.opacityFor(lower.name), 1);
        apply();
        finish = options.onFinish;
      }};
      const transition = entering ? fade.create(context, lower, upper, operations.PUSH) :
        fade.create(context, upper, lower, operations.POP);
      transition.transition({ finishTransition() { finished = true; } });
      assert.equal(fade.opacityFor(upper.name), entering ? 1 : 0);
      assert.equal(fade.opacityFor(lower.name), 1);
      assert.equal(finished, false);
      finish();
      assert.equal(finished, true);
      transition.onTransitionEnd(true);
      assert.equal(fade.opacityFor(upper.name), 1);
    }
  }
  assert.equal(fade.create({}, settings, about, operations.REPLACE), undefined);
});

test('rapid tab changes across all 4 tabs ignore delayed completion of the previous fade', () => {
  const page = read('pages/Index');
  const method = page.slice(page.indexOf('  private switchTab('), page.indexOf('  /** 使用系统 Symbol'));
  const Fixture = new Function('Curve', 'PAGE_FADE_MS', stripTypeScriptTypes('class Fixture {' + method + '}') +
    ';return Fixture;')(curve, PAGE_FADE_MS);
  const callbacks = [];
  const instance = Object.assign(new Fixture(), { currentIndex: 0, paintedIndex: 0, outgoingIndex: -1, switchEpoch: 0,
    getUIContext: () => ({ animateTo(options, apply) { callbacks.push(options.onFinish); apply(); } }) });
  instance.switchTab(2);
  instance.switchTab(3);
  instance.switchTab(3);
  assert.equal(callbacks.length, 2);
  callbacks[0]();
  assert.equal(instance.outgoingIndex, 2);
  assert.equal(instance.paintedIndex, 3);
  callbacks[1]();
  assert.equal(instance.outgoingIndex, -1);
  assert.equal(instance.currentIndex, 3);
  assert.match(page, /paintedIndex === TAB_CONNECTIONS/);
});
