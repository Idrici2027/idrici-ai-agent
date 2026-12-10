#!/usr/bin/env python3
"""فحص ربط العالم الافتراضي بالتطبيق (ثابت، بلا تشغيل Flutter).
تشغيل: python3 tools/check_world_wiring.py
"""
import json, os, re, sys
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'android_app')
fails = 0
skips = 0
def ok(c, m):
    global fails
    print(('  ok  - ' if c else '  FAIL- ') + m)
    if not c: fails += 1
def rd(p): return open(os.path.join(ROOT, p), encoding='utf-8').read()
def optional_ok(path, predicate, message):
    """Check context outside the world bundle without hiding its absence."""
    global skips
    if not os.path.exists(os.path.join(ROOT, path)):
        print('  SKIP- ' + message + ' (context file not included in world bundle)')
        skips += 1
        return
    ok(predicate(rd(path)), message)

# 1) الأصول مسجّلة وموجودة
ok('- assets/world/' in rd('pubspec.yaml'), 'pubspec registers assets/world/')
for f in ['world.html', 'world_layout.js', 'world_engine.js', 'world_render.js', 'robots_seed.json']:
    ok(os.path.exists(os.path.join(ROOT, 'assets/world', f)), 'asset exists: ' + f)
html = rd('assets/world/world.html')
for src in re.findall(r'<script src="([^"]+)"', html):
    ok(os.path.exists(os.path.join(ROOT, 'assets/world', src)), 'world.html script resolves: ' + src)
ok('localStorage' not in html + rd('assets/world/world_render.js') + rd('assets/world/world_engine.js'), 'no browser storage used in the page')
ok(not re.search(r'https?://', html + rd('assets/world/world_render.js') + rd('assets/world/world_engine.js') + rd('assets/world/world_layout.js')), 'world assets make no network references')

# 2) المسار الفعلي: الصفحة <- WorldController <- home_screen
ctl = rd('lib/world/world_controller.dart')
ok("loadFlutterAsset('assets/world/world.html')" in ctl, 'WorldController loads world.html')
ok("addJavaScriptChannel('WorldBridge'" in ctl and 'WorldBridge' in html, 'JS channel name matches page (WorldBridge)')
for fn in ['load', 'setActive', 'nemoCall', 'nemoReply', 'nemoRelease', 'flush']:
    ok(('window.world.' + fn) in ctl and (fn + ':') in html, f'Dart calls window.world.{fn} and the page defines it')
hs = rd('lib/home_screen.dart')
ok("import 'world/world_controller.dart';" in hs, 'home_screen imports world controller')
for needle, label in [('_enterWorld', 'entry'), ('_exitWorld', 'exit (back to reality)'), ('_world?.nemoCall()', 'user message -> Nemo listens'),
                      ('_world?.nemoReply(reply)', 'chat reply -> bubble over Nemo'), ('_world?.nemoRelease()', 'failure -> Nemo released'),
                      ('WorldView(controller: _world!)', 'WorldView mounted in the stage'), ('_buildWorldExitButton', 'exit button built'),
                      ('_world?.dispose()', 'controller disposed')]:
    ok(needle in hs, 'home_screen wiring: ' + label)
ok('Offstage(' in hs and 'AvatarView(controller: _avatar)' in hs, 'real-mode avatar stays mounted (Offstage), not replaced')
optional_ok('lib/idrici_icons.dart', lambda s: 'static const String world' in s,
            'dock entry button has its icon')
ok(hs.count('_avatar.dispose()') == 1 and 'AvatarController()' in hs, 'avatar controller untouched')

# 3) عزل التخزين: العالم لا يمس قاعدة العقل ولا النسخ الاحتياطي ولا المزامنة
for f in ['lib/world/world_store.dart', 'lib/world/world_controller.dart']:
    s = rd(f)
    ok(not re.search(r"import '(\.\./)?(brain|local_backup|sync_|chat_api)", s), f + ' imports nothing from brain/backup/sync/chat')
ok("world/robots" in rd('lib/world/world_store.dart'), 'per-robot files live under world/robots/')
for f in os.listdir(os.path.join(ROOT, 'lib')):
    p = os.path.join(ROOT, 'lib', f)
    if f.endswith('.dart') and f not in ('home_screen.dart',):
        ok('world/world_' not in open(p, encoding='utf-8').read(), f'{f} does not reference world storage')

# 4) عشرة سجلات مستقلة ومحرك واحد
seed = json.load(open(os.path.join(ROOT, 'assets/world/robots_seed.json'), encoding='utf-8'))
ok(len(seed) == 10, '10 robot records')
ok(len({r['id'] for r in seed}) == 10 and len({r['identity']['keyId'] for r in seed}) == 10, '10 distinct ids and 10 distinct house keys')
ok(len({r['identity']['houseId'] for r in seed}) == 10, '10 distinct houses')
nemo = [r for r in seed if r['id'] == 'nemo']
ok(len(nemo) == 1 and nemo[0]['memory']['source'] == 'brain_db', 'Nemo record references the existing brain DB (no duplicate memory engine)')
for k in ['identity', 'personality', 'routine', 'memory', 'knowledge', 'experiences', 'skills', 'relations', 'goals', 'state', 'activityLog', 'growth']:
    ok(all(k in r for r in seed), f'every record has "{k}"')
ok(len({json.dumps(r['personality']['traits'], sort_keys=True) for r in seed}) == 10, 'personality traits differ per robot')
engines = [f for f in os.listdir(os.path.join(ROOT, 'assets/world')) if f.endswith('.js')]
shared_modules = ['world_adv_y2.js', 'world_adv_y3.js', 'world_adv_y4.js', 'world_agents_ui.js', 'world_curriculum.js', 'world_economy.js', 'world_engine.js', 'world_lab.js', 'world_layout.js', 'world_render.js', 'world_society.js']
ok(sorted(engines) == shared_modules, 'one shared engine/layout/renderer plus all shared curriculum/society modules (no per-robot code copies)')

# --- المجتمع الافتراضي (aat2)
html = rd('assets/world/world.html'); home = rd('lib/home_screen.dart')
for f in ['world_curriculum.js', 'world_society.js', 'world_economy.js', 'world_lab.js', 'world_agents_ui.js']:
    ok(f in html, 'world.html loads ' + f)
ok('bExp' in html and 'bCol' in html and 'id="score"' in html, 'world.html has expand/collapse buttons and scoreboard')
ok('_openAgents' in home and 'IdriciIcons.agents' in home, 'home_screen has the Agents button next to the brain button')
ia, ib = home.index("tooltip: 'الوكلاء'"), home.index("tooltip: 'مخ الوكيل'")
ok(0 < ib - ia < 300, 'Agents button sits directly beside the brain button')
ok('worldLifeWire' in home and 'WorldBrainSink' in home, 'Nemo world-life reaches chat and the local brain')
ok('_worldExpanded' in home, 'expand/collapse is a layout change (same WebView, no reload)')
ok(os.path.exists(os.path.join(ROOT, 'lib/world/world_brain_sink.dart')) and os.path.exists(os.path.join(ROOT, 'lib/world/world_life_context.dart')), 'Dart bridges exist')
ok("fetchUniversityLessons" in rd('lib/chat_api.dart') and '/university/lessons' in rd('../backend/main.py'), 'university sync: phone -> server endpoint')
sys.exit(1 if fails else 0)
