"""Run with python3 Tools/test_ui.py on a GTK display (e.g. xvfb-run).
Uses the actual HTML and an isolated message handler, without a desktop backend.
"""
import json
from pathlib import Path
import unittest

import gi

gi.require_version('Gtk', '3.0')
gi.require_version('WebKit2', '4.1')
from gi.repository import GLib, Gtk, WebKit2


class WebUITest(unittest.TestCase):
    def test_pushes_and_commands(self):
        messages, results = [], []
        manager = WebKit2.UserContentManager()
        manager.register_script_message_handler('pc')
        manager.connect('script-message-received::pc', lambda _, result:
                        messages.append(json.loads(result.get_js_value().to_json(0))))
        view = WebKit2.WebView.new_with_user_content_manager(manager)
        window = Gtk.Window()
        self.addCleanup(window.destroy)
        window.set_default_size(980, 700)
        window.add(view)
        window.show_all()
        loop = GLib.MainLoop()

        def finished(webview, result):
            try:
                results.append(webview.evaluate_javascript_finish(result).to_string())
            except GLib.Error as error:
                results.append(str(error))
            loop.quit()

        def loaded(webview, event):
            if event == WebKit2.LoadEvent.FINISHED:
                webview.evaluate_javascript(CHECKS, -1, None, None, None, finished)

        view.connect('load-changed', loaded)
        view.load_uri((Path(__file__).resolve().parents[1] / 'Resources/ui.html').as_uri())
        timeout = GLib.timeout_add_seconds(15, loop.quit)
        loop.run()
        self.assertEqual(results, ['ok'])
        GLib.source_remove(timeout)
        self.assertEqual(messages, [{'cmd': 'dailyFetchNow'}, {'cmd': 'addFiles'},
                                    {'cmd': 'dailyMode', 'arg': True}])


CHECKS = r'''
(() => {
  const q = selector => document.querySelector(selector);
  const check = (condition, message) => { if (!condition) throw Error(message); };
  const state = {
    mode:'window', platform:'linux', current:'', currentName:'', currentDir:'',
    total:0, history:[], dailyHistory:[], images:[], folders:[], blacklist:[],
    dailyMode:false, dailyFetching:false, daily:{}, dailyError:'', error:'',
    changesToday:0, running:false, armed:false, remaining:0, progress:0,
    intervalLabel:'每 5 分钟', statusText:'已暂停', canPrev:false, scanning:false,
    markets:['zh-CN','en-US'], settings:{dailyMarket:'en-US', dailyResolution:'1080',
      intervalValue:5, intervalUnit:'minutes', minResolution:'none', order:'shuffle'}
  };
  const push = patch => window.__pcState({...Object.assign(state,patch)});
  push({});
  check(!q('[data-set=fillMode],[data-swatch],[data-toggle=allScreens],[data-cmd=openWindow]'), 'Linux controls');
  q('[data-cmd=dailyFetchNow]').click();
  q('[data-cmd=addFiles]').click();
  const path = '/BingDaily/风景 & #1.jpg';
  const daily = {path, date:'2026-01-01', title:'风景'};
  const folder = {id:'a', name:'Bing', path:'/BingDaily', enabled:true, builtin:true, count:1};
  push({daily, dailyHistory:[daily], dailyError:'应用失败', folders:[folder], total:1, images:[{p:path,n:'风景'}]});
  check(q('#dailyHistory .thumb').dataset.arg===path && q('#gallery .thumb').dataset.arg===path, 'first fetch');
  check(q('#folders input').checked && !q('.cur') && q('#dailyError').textContent==='应用失败', 'apply failure');
  const source=q('#folders input');
  source.focus();
  push({current:path, history:[path], dailyError:'',folders:[{...folder,count:2}]});
  check(document.activeElement===source && q('#folders .value').textContent==='2', 'source update');
  check(document.querySelectorAll('.thumb.cur').length===3, 'first application');
  push({images:[{p:'/other.jpg',n:'other'}]});
  check(q('#gallery .thumb').dataset.arg==='/other.jpg' && !q('#gallery .cur'), 'same total');
  push({images:[],total:0,folders:[{...folder,enabled:false}],blacklist:[path]});
  check(!q('#folders input').checked && !q('#gallery .thumb') && q('#dailyHistory .cur') &&
        q('[data-cmd=unblacklist]').dataset.arg===path, 'filtered pool');
  const images=Array.from({length:501},(_,i)=>({p:`/${i}.jpg`,n:`${i}.jpg`}));
  push({images:[...images,{p:path,n:daily.title}],total:images.length+1,blacklist:[],folders:[folder]});
  check(q('#gallery .cur').dataset.arg===path, 'download beyond first batch');
  push({images,total:images.length});
  check(q('#gallery').children.length<images.length, 'progressive rendering');
  for(let i=0; i<20 && !q('#more').hidden; i++) q('#more').click();
  check(q('#gallery').lastChild.dataset.arg==='/500.jpg' && q('#more').hidden, 'full gallery');
  const amount=q('#amount');
  amount.focus(); amount.value='123';
  const scroll=q('main').scrollTop;
  push({dailyFetching:true,settings:{...state.settings,dailyMarket:'zh-CN',dailyResolution:'screen'}});
  check(q('[data-set=dailyMarket]').value==='zh-CN' && q('[data-set=dailyResolution]').value==='screen', 'daily settings');
  check(document.activeElement===amount && amount.value==='123' && q('main').scrollTop===scroll, 'input and scroll');
  push({mode:'popover',platform:undefined});
  window.__pcSetTab('settings');
  for(const type of ['pointerdown','pointerup'])
    q('[data-switch=dailyMode] i').dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:1}));
  check(!window.__err, window.__err);
  return 'ok';
})()
'''

if __name__ == '__main__':
    unittest.main()
