"""Builds the exact script yt-dlp feeds its JS runtime, for the current YouTube player."""
import json, re, sys, urllib.request
import yt_dlp_ejs.yt.solver as s
get = lambda u: urllib.request.urlopen(urllib.request.Request(u, headers={'User-Agent': 'Mozilla/5.0'}), timeout=30).read().decode()
pid = re.search(r'player\\?/([0-9a-f]{8})\\?/', get('https://www.youtube.com/iframe_api')).group(1)
player = get(f'https://www.youtube.com/s/player/{pid}/player_ias.vflset/en_US/base.js')
data = {'type': 'player', 'player': player, 'output_preprocessed': True, 'requests': [
    {'type': 'n', 'challenges': ['ZdZIqFPQK-Ty8wId', 'eabGFpsUKuWHXGh6FR4']},
    {'type': 'sig', 'challenges': [''.join(chr(33 + i % 90) for i in range(108))]}]}
open(sys.argv[1], 'w').write(s.lib() + '''
function require(name){const r=(lib?.lib??lib)[name];if(!r)throw `Missing library: ${name}`;return r}
if (typeof structuredClone !== "function") { function structuredClone(x) { return JSON.parse(JSON.stringify(x)); } }
''' + s.core() + f'\nconsole.log(JSON.stringify(jsc.default({json.dumps(data)})));\n')
print('player', pid, len(player))
