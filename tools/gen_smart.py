# Usage: python3 tools/gen_smart.py <path/to/SmartScriptMgr.h> AzerothCoreBuilder/Metadata/SmartGenerated.swift
import re, sys, json
src = open(sys.argv[1], encoding='utf-8').read()
def block(name, end):
    m = re.search(r'enum ' + name + r'\s*\{(.*?)' + end, src, re.S)
    return m.group(1)
def entries(body, prefix):
    out = []
    for line in body.splitlines():
        m = re.match(r'\s*' + prefix + r'(\w+)\s*=\s*(\d+)\s*,?\s*(?://\s*(.*))?$', line)
        if not m: continue
        const, num, com = m.group(1), int(m.group(2)), (m.group(3) or '').strip()
        if const in ('END', 'TC_END', 'AC_START', 'AC_END', 'AC_ACTION_START', 'AC_ACTION_END', 'AC_TARGETS_START', 'AC_TARGETS_END') or const.endswith('_END') and 'TC' in const:
            continue
        if const.startswith('AC_') and (const.endswith('START') or const.endswith('END')): continue
        out.append((num, const, com))
    return out
def swift_str(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
ev = entries(block('SMART_EVENT', r'SMART_EVENT_AC_END[^\n]*\n'), 'SMART_EVENT_')
ac = entries(block('SMART_ACTION', r'SMART_ACTION_AC_END[^\n]*\n|SMART_ACTION_END'), 'SMART_ACTION_')
tg = entries(block('SMARTAI_TARGETS', r'SMART_TARGET_AC_END[^\n]*\n|SMART_TARGET_END'), 'SMART_TARGET_')
o = ['// Generated from AzerothCore src/server/game/AI/SmartScripts/SmartScriptMgr.h (master). Do not edit by hand.', '',
     'enum SmartGenerated {']
for name, lst in (('events', ev), ('actions', ac), ('targets', tg)):
    o.append(f'    static let {name}: [(Int64, String, String)] = [')
    for num, const, com in lst:
        o.append(f'        ({num}, {swift_str(const)}, {swift_str(com)}),')
    o.append('    ]')
o.append('}')
open(sys.argv[2], 'w').write('\n'.join(o) + '\n')
print(len(ev), len(ac), len(tg), ev[-1], ac[-1], tg[-1])
