"""Exercise the offline preview's actual event handlers with a minimal DOM and Node."""
import re
import shutil
import subprocess
import unittest
from pathlib import Path

NODE = shutil.which("node")
PAGE = Path(__file__).resolve().parents[1] / "docs" / "Vilya-Mornings.html"

# As in test_dashboard_page, keep what the script renders, without a browser dependency.
DOM = r"""
const assert = require('node:assert/strict');
const listeners = {}, nodes = {};
const document = {
  documentElement: {classList: {toggle(){}}},
  addEventListener(type, fn) { listeners[type] = fn },
  querySelectorAll() { return [] },
  querySelector(key) {
    return nodes[key] ??= {hidden:true, focus(){}, addEventListener(){},
                           querySelector(){ return {focus(){}} }};
  }
};
const matchMedia = () => ({matches:false});
const click = action => listeners.click({target: {closest: () => ({dataset:{do:action}})}});
const screenText = () => nodes['#screen'].innerHTML.replace(/<[^>]+>/g, ' ');
function panelText(action) {
  click(action);
  const text = nodes['.sheet'].innerHTML.replace(/<[^>]+>/g, ' ');
  click('close');
  return text;
}
"""


@unittest.skipUnless(NODE, "Node is optional")
class MorningPreview(unittest.TestCase):
    def run_preview(self, actions):
        script, = re.findall(r"<script>(.*?)</script>", PAGE.read_text(encoding="utf-8"), re.S)
        result = subprocess.run([NODE, "-"], input="\n".join([DOM, script, actions]),
                                text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_sync_before_checkin(self):
        self.run_preview(r"""
        for (const via of ['Today', 'Sleep', 'Ring']) {
          click('case-missing');
          if (via === 'Sleep') click('sleep');
          if (via === 'Ring') click('tab-Ring');
          click('sync');
          assert.match(screenText(), /Overnight data received/);
          assert.match(screenText(), /How do you feel/);
          assert.doesNotMatch(screenText(), /out of 100/);
          click('answer-2');
          assert.doesNotMatch(screenText(), /Overnight data received/);
          assert.match(screenText(), /84\s+out of 100/);
        }
        """)

    def test_sync_time_is_local_to_today(self):
        self.run_preview(r"""
        click('case-missing');
        click('skip');
        assert.match(screenText(), /As of 7:42 AM/);
        click('sync');
        assert.match(screenText(), /Sample sync complete · 7:48 AM/);
        assert.match(screenText(), /As of 7:48 AM/);
        assert.match(panelText('activity'), /Recorded by 7:48 AM/);
        assert.match(panelText('timeline'), /7:48 AM\s+642 steps/);
        assert.doesNotMatch(screenText(), /Overnight data received/);
        click('prev');
        assert.match(panelText('timeline'), /7:42 AM\s+642 steps/);
        click('next');
        assert.match(screenText(), /As of 7:48 AM/);
        click('reset');
        assert.match(screenText(), /As of 7:42 AM/);
        """)

    def test_scores_do_not_depend_on_the_answer(self):
        self.run_preview(r"""
        for (const sample of ['normal','new','missing']) {
          for (const answer of ['skip','answer-0','answer-1','answer-2','answer-3']) {
            click('case-' + sample);
            assert.doesNotMatch(screenText(), /out of 100/);
            click(answer);
            if (sample === 'missing') {
              assert.doesNotMatch(screenText(), /out of 100/);
              click('sync');
            }
            const expected = sample === 'new' ? 82 : 84;
            assert.equal(Number(screenText().match(/(\d+)\s+out of 100/)[1]), expected);
            click('tab-Trends');
            assert.match(screenText(), /My patterns/);
          }
        }
        """)
