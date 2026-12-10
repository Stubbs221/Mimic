#!/usr/bin/env python3
# Created by Василий Маслов on 30.10.2026.
"""Check exported Figma integrity and coverage offline. --complete is a separate gate."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import sys


def native_declarations(root):
    """Follow local UI inheritance as well as direct AppKit/SwiftUI declarations."""
    result = Counter()
    kinds = {'View', 'NSViewRepresentable', 'NSViewControllerRepresentable', 'NSView', 'NSControl', 'NSButton', 'NSPanel', 'NSWindow', 'NSHostingView', 'NSViewController', 'NSWindowController'}
    declarations = []
    for path in (root / 'Sources/Mimic').rglob('*.swift'):
        source = re.sub(r'/\*.*?\*/|//[^\n]*', lambda m: '\n' * m[0].count('\n'), path.read_text(), flags=re.S)
        for match in re.finditer(r'\b(struct|class|enum|protocol)\s+(\w+)(?:<[^\n{}]+>)?\s*:\s*([^\n{]+)', source):
            bases = [m[1].split('.')[-1] for m in re.finditer(r'(?:^|,)\s*((?:\w+\.)*\w+)', match[3])]
            declarations.append((str(path.relative_to(root)), match[2], bases, match[1]))
    # Local subclasses of NativeRetroControl must not disappear under their shared base.
    while True:
        found = {name for _, name, bases, _ in declarations if any(base in kinds for base in bases)}
        if found <= kinds:
            break
        kinds |= found
    for file, name, bases, kind in declarations:
        ui_base = next((base for base in bases if base in kinds), None)
        if ui_base and kind != 'protocol':
            result[(file, name, ui_base)] += 1
    return result


def web_ui_files(root):
    """Discover own DOM construction; installed dependency sources are outside this kit."""
    result = set()
    pattern = re.compile(r'document\.(?:createElement|createTextNode)|(?<![\w.])(?:el|element|button|field|surface)\(')
    for folder, dirs, files in os.walk(root / 'Web'):
        dirs[:] = [name for name in dirs if name != 'node_modules']
        for name in files:
            if name.endswith('.ts'):
                path = Path(folder) / name
                if pattern.search(path.read_text()):
                    result.add(str(path.relative_to(root)))
    return result


def contrast(foreground, background):
    def luminance(value):
        rgb = [int(value[i:i + 2], 16) / 255 for i in (1, 3, 5)]
        linear = [x / 12.92 if x <= .04045 else ((x + .055) / 1.055) ** 2.4 for x in rgb]
        return sum(a * b for a, b in zip(linear, [.2126, .7152, .0722]))
    a, b = sorted([luminance(foreground), luminance(background)])
    return (b + .05) / (a + .05)


def validate_code_typography(proofs, fail):
    """Check observed code text, independently of pending token/runtime migration."""
    expected = Counter({(mode, 1): 3 for mode in ['3:0', '3:1', '3:2', '3:3']})
    actual = Counter((proof.get('mode'), proof.get('scale')) for proof in proofs)
    if actual != expected:
        fail('Figma code typography', 'missing code mode/scale proof; export three actual text samples in each of four modes at 100%')
    for proof in proofs:
        location = 'Figma ' + proof.get('id', 'code text')
        font = proof.get('font', {})
        axes = font.get('variationSettings', {})
        if (font.get('family') != 'SF Mono' or font.get('style') != 'Regular'
                or axes.get('wght') != 400 or abs(axes.get('YAXS', 0) - 324.3341064453125) > .001):
            fail(location, 'code font differs; use uploaded SF Mono Regular with wght400/YAXS324.3341, not the file default Light')
        scale = proof.get('scale', 0)
        line = proof.get('lineHeight', {})
        if (scale != 1 or proof.get('fontSize') != 11 * scale
                or line.get('unit') != 'PIXELS' or line.get('value') != 16 * scale):
            fail(location, 'code size/leading differs; apply code 11/16 at 100%')
        if not proof.get('style'):
            fail(location, 'code shared style lost; restore Shared/code text style and consuming scale mode')
        if proof.get('width', 0) <= 0 or proof.get('height', 0) < 16 * scale:
            fail(location, 'code text bounds invalid; preserve positive width and full line height')


def validate_code_typography_roles(contract, fail):
    """Follow exported aliases and shared-style bindings without requiring live Figma."""
    variables = {v['id']: v for v in contract['variables']}
    collections = {c['id']: c for c in contract['collections']}
    roles = contract.get('codeTypographyRoles', {})
    expected = {'codeFontFamily': ('SF Mono', 'FONT_FAMILY'),
                'codeFontStyle': ('Regular', 'FONT_STYLE'),
                'codeFontSize': (11, 'FONT_SIZE'), 'codeLineHeight': (16, 'LINE_HEIGHT')}
    for role, (standard, scope) in expected.items():
        variable = variables.get(roles.get(role), {})
        modes = collections.get(variable.get('collectionId'), {}).get('modes', [])
        if {m['name'] for m in modes} != {'100%'} or variable.get('scopes') != [scope]:
            fail('Figma code/' + role, 'code semantic role/modes lost; retain the scoped 100% variable')
            continue
        for mode in modes:
            alias = variable.get('values', {}).get(mode['modeId'], {})
            primitive = variables.get(alias.get('id'), {}) if isinstance(alias, dict) else {}
            values = list(primitive.get('values', {}).values())
            if not isinstance(alias, dict) or alias.get('type') != 'VARIABLE_ALIAS' or values != [standard]:
                fail(variable['id'], 'code semantic alias differs; restore exact Regular family and 11/16 primitives')
    mapping = {'fontFamily': 'codeFontFamily', 'fontStyle': 'codeFontStyle', 'fontSize': 'codeFontSize', 'lineHeight': 'codeLineHeight'}
    styles = [s for s in contract['styles'] if s['name'].startswith('Mimic / Shared / code')]
    if len(styles) != 1:
        fail('Figma code styles', 'code shared styles missing; retain the shared code style')
    for style in styles:
        for field, role in mapping.items():
            if style.get('boundVariables', {}).get(field) != {'type': 'VARIABLE_ALIAS', 'id': roles.get(role)}:
                fail(style['id'], 'code style binding lost for ' + field + '; restore the shared semantic role')


def validate_generator_kind(component, fail):
    """Retain system-picker semantics and the verified native compositing adapter."""
    skin = 'windows95' if 'windows95' in component['name'] else 'windowsXP' if 'windowsXP' in component['name'] else 'B'
    expected = {f'Selected={value}, State={state}, TextScale={scale}' for value in ['UI', 'Module', 'Feature'] for state in ['Default', 'Focus', 'Disabled'] for scale in [100]}
    if {v['name'] for v in component['variants']} != expected:
        fail(component['id'], 'generator kind matrix differs; retain three choices, interaction states at 100%')
    for variant in component['variants']:
        data = variant.get('generatorKind', {})
        scale = data.get('scale', 0)
        labels = data.get('labels', [])
        if len(labels) != 3 or data.get('layout') != 'HORIZONTAL':
            fail(variant['id'], 'generator choices lost/reflow differs; retain all three controls in reading order')
        family = 'SF Pro' if skin == 'B' else 'Mimic Win95' if skin == 'windows95' else 'Tahoma'
        for label in labels:
            if (label.get('family') != family or label.get('size') != (13 if skin == 'B' else 11) * scale
                    or label.get('line') != (16 if skin == 'B' else 14) * scale):
                fail(label['id'], 'generator choice font differs; retain native13/16 or R1 body11/14 at the actual scale')
            if skin == 'B' and label.get('blend') != 'NORMAL':
                fail(label['id'], 'generator adaptive label blend differs; use NORMAL so dark-mode ink remains visible')
        if skin == 'B' and scale == 1:
            if (data.get('nativeCoreFills') != 0 or abs(data.get('shadeOpacity', -1) - .02) > .0001
                    or abs(data.get('backdropOpacity', -1) - .05) > .0001):
                fail(variant['id'], 'generator native backdrop differs; keep transparent core and actual2%/5% node opacity')


def validate_generator_form(component, contract, fail):
    """Validate observed sections; callbacks and request identity stay outside the kit."""
    styles = {s['id'] for s in contract['styles'] if s['name'].startswith('Mimic / Shared / code')}
    states = {'name': {'Empty', 'Valid', 'Invalid', 'Locked'}, 'readiness': {'Ready', 'Loading', 'Missing'},
              'command': {'Closed', 'Open'}, 'file': {'New', 'Exists'},
              'plan': {'NoPlan', 'Checking', 'Ready', 'Conflict', 'Empty', 'Failed', 'Unavailable'},
              'task': {'None', 'Queued', 'Running', 'Succeeded', 'Failed', 'Cancelled', 'Interrupted'},
              'creation': {'Allowed', 'Blocked', 'NoPlan'}}
    for variant in component['variants']:
        data = variant.get('generatorForm', {})
        kind, state, scale = data.get('kind'), data.get('state'), data.get('scale', 0)
        if kind not in set(states) | {'fixtureList', 'root'} or scale != 1:
            fail(variant['id'], 'missing TA1 section observation; re-export the real section and actual scale')
            continue
        if kind in states and state not in states[kind]:
            fail(variant['id'], 'unknown TA1 section state; preserve the declared owner state model')
        # File rows are horizontal/HUG; other sections grow vertically, including intentional zero rows.
        if abs(variant['height'] - data.get('contentBottom', -1)) > .5:
            fail(variant['id'], 'TA1 section content escapes bounds; restore content sizing without shrinking type')
        code = data.get('code')
        if code:
            if (code.get('family') != 'SF Mono' or code.get('face') != 'Regular'
                    or code.get('size') != 11 * scale or code.get('line') != 16 * scale
                    or code.get('style') not in styles or code.get('truncation') != 'DISABLED' or code.get('lines') is not None):
                fail(code['id'], 'TA1 code role differs; restore shared Regular 11/16 and the complete wrapped value')
        if kind == 'name' and (not data.get('editorExposed') or data.get('validation') != (state == 'Invalid') or data.get('lock') != (state == 'Locked')):
            fail(variant['id'], 'TA1 name editor/validation differs; expose retained input and explicit Invalid/Locked feedback')
        if kind == 'readiness' and (data.get('missing') != (state == 'Missing') or bool(data.get('settings')) != (state == 'Missing') or data.get('loading') != (state == 'Loading') or state == 'Ready' and variant['height'] > .001):
            fail(variant['id'], 'TA1 readiness differs; Ready is empty, Missing retains settings, Loading has only truthful feedback')
        if kind == 'command' and (bool(code) != (state == 'Open') or len(data.get('target', [])) != 1):
            fail(variant['id'], 'TA1 disclosure link/value lost; connect Closed/Open without executing the command')
        if kind == 'file' and (not code or not code.get('property') or data.get('exists') != (state == 'Exists')):
            fail(variant['id'], 'TA1 file data/warning lost; retain the full editable path and explicit existing-file feedback')
        if kind == 'plan':
            preview = data.get('preview') or {}
            if (preview.get('state') == 'Disabled') != (state in {'Checking', 'Unavailable'}) or not preview:
                fail(variant['id'], 'TA1 preview availability differs; retain current check/recovery action guards')
            if (data.get('files') != (state in {'Ready', 'Conflict'}) or bool(data.get('count')) != (state in {'Ready', 'Conflict'}) or data.get('empty') != (state == 'Empty') or data.get('failure') != (state == 'Failed')):
                fail(variant['id'], 'TA1 plan information differs; preserve files/count, explicit zero and owner error')
        if kind == 'creation':
            action = data.get('action') or {}
            if not action or (action.get('state') == 'Disabled') != (state != 'Allowed') or data.get('safety') != (state != 'NoPlan'):
                fail(variant['id'], 'TA1 creation guard differs; only current nonempty all-new preview enables create/enqueue')
        if kind == 'task' and (data.get('cancel') != (state in {'Queued', 'Running'}) or data.get('open') != (state != 'None') or data.get('pinned') != (state != 'None') or data.get('elapsed') != (state not in {'None', 'Queued'})):
            fail(variant['id'], 'TA1 task reference differs; pin the admitted record, cancel only queued/running and omit queued elapsed')
        if kind == 'root':
            if (data.get('maxViewport') != 560 or data.get('viewport', 999) > 560 or data.get('overflow') != 'VERTICAL' or not data.get('headerOutside') or data.get('headerWrap') != 'WRAP'):
                fail(variant['id'], 'TA1 viewport/header differs; cap the owner body, retain outside wrapping header and vertical scrolling')
            if not data.get('close') or not data.get('escape'):
                fail(variant['id'], 'TA1 close/Escape link lost; dismiss the presentation without cancelling its task')
            if data.get('surface') == 'Codex' and not data.get('extraSlot'):
                fail(variant['id'], 'TA1 profile parameter slot lost; retain a real INSTANCE_SWAP binding for the existing renderer')


def validate_generator_instances(proofs, fixtures, fail):
    """Catch nested-instance override failures that canonical component checks miss."""
    if len(proofs) != 7:
        fail('TA1 actual instances', 'missing TA1 consumer proofs; export four modes plus narrow/state and0–N references')
    for proof in proofs:
        location = proof['id']
        if (proof.get('width') != proof.get('intendedWidth') or proof.get('rootSizing') != 'HUG'
                or proof.get('viewportSizing') != 'HUG' or proof.get('maxViewport') != 560
                or abs(proof.get('viewport', -1) - min(560, proof.get('document', 0))) > .5):
            fail(location, 'TA1 actual viewport/width override failed; check the retained consumer after all overrides')
        if not proof.get('headerOutside') or proof.get('titleWidth', 0) < proof.get('titleMin', 0) or proof.get('closeBottom', 0) > proof.get('headerHeight', 0) + .5:
            fail(location, 'TA1 actual header overflow; keep whole-word title room and reachable close action')
        if proof.get('planState') in {'Conflict', 'Empty', 'NoPlan', 'Unavailable'} and proof.get('creationVisible') and proof.get('creationState') == 'Allowed':
            fail(location, 'TA1 actual invalid plan permits creation; supply consistent owner section states')
        if proof.get('railVisible'):
            expected = max(17, 526 * 560 / proof['document']) if proof.get('document', 0) > 0 else -1
            if expected < 0 or proof.get('railWidth') != 17 or abs(proof.get('thumb', -1) - expected) > .1:
                fail(location, 'TA1 actual thumb extent differs; use viewport/document data through the retained thumb swap adapter')
    if {(f.get('count'), f.get('actualRows')) for f in fixtures} != {(1, 1)}:
        fail('TA1 file fixtures', 'TA1 variable-length list failed; retain the actual single-row body')


def validate_catalog_scroll(proofs, fail):
    """Keep a retro rail outside its scrolling list and derive its thumb from data."""
    if Counter((p.get('skin'), p.get('scope')) for p in proofs) != Counter(
            (skin, scope) for skin in ['windows95', 'windowsXP'] for scope in ['master', 'consumer']):
        fail('K1 scroll', 'missing K1 master/consumer scroll proofs; export both retro skins')
    for proof in proofs:
        location = proof.get('id', 'K1 scroll')
        wrapper = proof.get('wrapper')
        viewport, document = proof.get('viewport', 0), proof.get('document', 0)
        if not wrapper or proof.get('viewportParent') != wrapper or proof.get('wrapperOverflow') != 'NONE':
            fail(location, 'K1 list lost its non-scrolling wrapper')
        if 0 < document <= viewport:
            if proof.get('railVisible') or proof.get('viewportOverflow') != 'NONE':
                fail(location, 'K1 short list has an unnecessary scrollbar')
            continue
        if (proof.get('railParent') != wrapper or proof.get('railScrolls') is not False
                or proof.get('viewportOverflow') != 'VERTICAL'):
            fail(location, 'K1 rail scrolls with content; retain sibling rail and list viewport under a non-scrolling wrapper')
        expected = max(17, (viewport - 34) * viewport / document) if document > viewport > 34 else -1
        if expected < 0 or proof.get('railWidth') != 17 or abs(proof.get('thumb', -1) - expected) > .1:
            fail(location, 'K1 thumb extent differs; compute track × viewport / document through the data adapter')


def validate_retro_scroll(proofs, fail):
    """Detect scaled fixed artwork and short-viewport defaults inherited from long rails."""
    expected_modes = Counter((skin, height) for skin in ['windows95', 'windowsXP'] for height in [260, 280, 560])
    if Counter((p.get('skin'), p.get('viewport')) for p in proofs) != expected_modes:
        fail('R1 scrollbar', 'missing actual R1 viewport proofs; export260/280/560 consumers in both skins')
    for proof in proofs:
        viewport, document = proof.get('viewport', 0), proof.get('document', 0)
        expected = max(17, (viewport - 34) * viewport / document) if document > viewport > 34 else -1
        if expected < 0 or abs(proof.get('thumb', -1) - expected) > .1:
            fail(proof['id'], 'R1 short thumb overlaps arrows; use independent viewport/document data defaults')
        arrows = proof.get('arrows', [])
        if (proof.get('artHeight') != viewport or {a.get('anchor') for a in arrows} != {'MIN', 'MAX'}
                or any(a.get('height') not in {4, 14, 16, 17} or a.get('y', -1) < 0
                       or a['y'] + a['height'] > viewport + .01 for a in arrows)
                or not any(a.get('anchor') == 'MAX' and a.get('y', 0) >= viewport - 17 for a in arrows)):
            fail(proof['id'], 'R1 fixed arrows scaled or unanchored; stretch only the track and preserve17px arrow geometry')


def validate_branch_scroll(proofs, fail):
    """Check the retained chooser in a constrained consumer, including its complete scroll document."""
    skins = {'3:0': 'B', '3:1': 'B', '3:2': 'windows95', '3:3': 'windowsXP'}
    states = {'Ready', 'NoResults', 'Error', 'Switching'}
    expected = {(mode, scale, state) for mode in skins for scale in [100] for state in states}
    observed = {(p.get('mode'), p.get('scale'), p.get('state')) for p in proofs}
    if observed != expected or len(proofs) != len(expected) or len({p.get('id') for p in proofs}) != len(expected):
        fail('W2 branch list', 'missing W2 host400 consumers; export each state at 100% in all four modes')
    for proof in proofs:
        place = proof.get('id', 'W2 consumer')
        viewport, cap, document = (proof.get(field, 0) for field in ('viewport', 'maxViewport', 'document'))
        state = proof.get('state')
        skin = proof.get('skin')
        if (proof.get('host') != 400 or not 0 < proof.get('rootHeight', 0) <= 400.1
                or not 0 < viewport <= cap or abs(viewport - min(cap, document)) > .1
                or proof.get('overflow') != 'VERTICAL' or not proof.get('clip')
                or not proof.get('bodyBinding') or not proof.get('modeVerified') or skins.get(proof.get('mode')) != skin
                or (state == 'Ready' and (proof.get('rows') != 12 or document <= viewport))):
            fail(place, 'W2 branch list capped or unbounded; keep the owner data and the actual host400 viewport')
        owner = proof.get('viewportId')
        if (not owner or proof.get('scrollOwners') != 1 or not proof.get('headerOutside')
                or not proof.get('closeInHeader') or not proof.get('railSibling')
                or any(proof.get(field) != owner for field in ('searchOwner', 'currentOwner', 'rebaseOwner'))
                or not proof.get('currentText') or not proof.get('searchText')
                or proof.get('searchFont') != (13 if skin == 'B' else 11) * proof.get('scale', 0) / 100):
            fail(place, 'W2 scroll ownership differs; pin the header and keep search, current branch and Rebase in one document')
        state_text = proof.get('stateText', [])
        if ((state == 'NoResults' and (proof.get('rows') != 0 or not any('не найдены' in s for s in state_text)))
                or (state == 'Error' and 'Повторить' not in state_text)
                or (state == 'Switching' and 'Отменить переключение' not in state_text)):
            fail(place, 'W2 state content differs; preserve empty, retry and cancel content')
        should_show_rail = skin != 'B' and document > cap + .1
        if proof.get('railVisible') != should_show_rail:
            fail(place, 'W2 rail visibility differs from document overflow')
        if should_show_rail:
            extent = max(17, (viewport - 34) * viewport / document)
            thumb, art = proof.get('thumb'), proof.get('artHeight')
            if (proof.get('railWidth') != 17 or abs((proof.get('railHeight') or 0) - viewport) > .1
                    or thumb is None or art is None or abs(thumb - extent) > .1 or abs(art - extent) > .1):
                fail(place, 'W2 branch thumb differs; derive the rail and its artwork from actual document height')


def validate_ci_compact(proofs, masters, fail):
    """Tie compact CI geometry and run-level actions to real instances in each appearance."""
    modes = {'3:0', '3:1', '3:2', '3:3'}
    ready = {(mode, scale, size) for mode in modes for scale in [1] for size in ('Mini', 'Full')}
    conditions = {'Disconnected', 'Loading', 'Empty', 'Failed', 'Unknown', 'Waiting'}
    light_cases = {'Disconnected', 'Empty', 'Unknown'}
    state_cases = {(mode, state) for mode in modes
                   for state in (light_cases if mode in {'3:0', '3:2'} else conditions - light_cases)}
    if ({(p.get('mode'), p.get('scale'), p.get('size')) for p in proofs if p.get('state') == 'Ready'} != ready
            or {(p.get('mode'), p.get('state')) for p in proofs if p.get('state') != 'Ready'} != state_cases
            or len(proofs) != len(ready) + len(state_cases)
            or len({p.get('id') for p in proofs}) != len(proofs)):
        fail('CI compact', 'missing CI R5 compact mode, size or state instance')
    for p in proofs:
        place = p.get('id', 'CI consumer')
        size, scale, state = (p.get(key) for key in ('size', 'scale', 'state'))
        if (scale != 1 or p.get('height') != 160 * scale
                or p.get('width') != {'Mini': 258, 'Full': 528}.get(size)
                or not p.get('modeVerified') or p.get('componentId') not in masters):
            fail(place, 'CI R5 compact geometry or component connection differs')
        runs = p.get('runs', [])
        expected_runs = (2 if size == 'Full' else 1) if state == 'Ready' else int(state in {'Failed', 'Unknown', 'Waiting'})
        if (len(runs) != expected_runs or len({r.get('runID') for r in runs}) != expected_runs
                or p.get('connect') != int(state == 'Disconnected')):
            fail(place, 'CI R5 compact run actions or token setup missing')
        for r in runs:
            if (r['links'] != 1 or r['repairAction'] != (state == 'Failed')
                    or r['detailsEnd'] > r['footerStart'] + .1 or r['footerEnd'] > r['height'] + .1
                    or r['maxActionEnd'] > r['footerWidth'] + .1 or r['stateEnd'] > r['stateWidth'] + .1):
                fail(place, 'CI R5 compact actions overflow or are not separate from the run details')
            if state in {'Unknown', 'Waiting'} and (r['progress'] != 'Unknown' or r['count'] != '—'):
                fail(place, 'CI R5 progress must stay unknown until check counts are available')
        if state == 'Ready' and runs:
            first = runs[0]
            ratio = first['observedFraction']
            if (first['count'] != '4/6' or first['progress'] != '67'
                    or (p.get('mode') in {'3:0', '3:1'} and (ratio is None or abs(ratio - 4/6) > .005))):
                fail(place, 'CI R5 measured progress differs from observed checks')
            captions = [r.get('evidenceCaption') for r in runs]
            if captions != ['UI-тесты', 'Завершён в 18:12'][:expected_runs]:
                fail(place, 'CI R5 compact runs must keep independent evidence captions')


def validate_bs3(component, contract, fail):
    """Enforce meaningful compact actions, full typography, height and classic-surface contrast."""
    colors = contract['semantic']['colors']
    roles = {value['id']: name for name, value in colors.items()}
    skin = 'windows95' if 'windows95' in component['name'] else 'windowsXP' if 'windowsXP' in component['name'] else 'B'
    expected_actions = {'Idle': ['iOS', 'tvOS'], 'Ready': ['iOS', 'tvOS'], 'Unavailable': ['iOS', 'tvOS'], 'Error': ['iOS', 'tvOS', 'Разобрать'], 'Preparing': ['Отменить'], 'Running': ['Остановить']}
    states = set(expected_actions) | {'Blocked'}
    names = {f'Size={size}, TextScale={scale}, State={state}' for size in ['Mini', 'Full'] for scale in [100] for state in states}
    for missing in names - {v['name'] for v in component['variants']}:
        fail(component['id'], 'missing BS3 state/size/scale ' + missing)
    for variant in component['variants']:
        state_match = re.search(r'State=([^,]+)', variant['name'])
        if not state_match or state_match[1] not in states:
            fail(variant['id'], 'unknown BS3 state; use the declared compact state model')
            continue
        state = state_match[1]
        scale = 1
        data = variant.get('compactContract')
        if not data:
            fail(variant['id'], 'missing compact contract observation; re-export actual component')
            continue
        if variant['height'] != 160 * scale or abs(data['footerEnd'] - data['availableHeight']) > .5:
            fail(variant['id'], 'BS3 height/footer violation; keep160×scale and bottom actions within content')
        expected = ['Проверить снова', 'Отменить'] if state == 'Blocked' else expected_actions[state]
        if [a['label'] for a in data['actions']] != expected:
            fail(variant['id'], 'compact actions do not match state; restore direct useful actions')
        if state == 'Unavailable' and any(a['state'] != 'Disabled' for a in data['actions']):
            fail(variant['id'], 'unavailable platform action must be disabled')
        font = 'SF Pro' if skin == 'B' else 'Mimic Win95' if skin == 'windows95' else 'Tahoma'
        if data['phaseFont'] != font or data['phaseSize'] != 11 * scale:
            fail(variant['id'], 'phase font/scale violation; use exact caption face at11×scale')
        progress = data.get('progress')
        if state in {'Preparing', 'Running'}:
            if not progress or progress['value'] != 'Unknown' or progress.get('measuredSteps'):
                fail(variant['id'], 'unmeasured progress must remain Unknown; measured fill requires counter evidence')
            if re.search(r'\d+\s*%', data['phase']):
                fail(variant['id'], 'unmeasured phase must not claim a percentage')
        role = roles.get(data['phaseRole'])
        for mode in ['bLight', 'bDark'] if skin == 'B' else [skin]:
            if not role or contrast(colors[role]['values'][mode], colors['surface']['values'][mode]) < 4.5:
                fail(variant['id'], f'enabled phase contrast below4.5:1 in {mode}; use a readable semantic role')


def validate_be1(component, fail):
    """Observe root/content bounds and state semantics, not only child fonts/order."""
    expected = {'Idle': ['iOS', 'tvOS'], 'Preparing': ['Отменить'],
                'Blocked': ['Проверить снова', 'Открыть Xcode', 'Отменить'],
                'Running': ['Остановить'], 'Success': ['Повторить iOS'],
                'Error': ['Повторить iOS', 'Передать ошибку агенту'],
                'Interrupted': ['Повторить iOS', 'Передать ошибку агенту'],
                'Cancelled': ['Повторить iOS'], 'Unavailable': ['iOS', 'tvOS']}
    flow = 'Stack' if component['name'].endswith('/ Stack') else 'Wide'
    names = {f'Flow={flow}, TextScale={scale}, State={state}' for scale in [100] for state in expected}
    if {v['name'] for v in component['variants']} != names:
        fail(component['id'], 'BE1 state/scale/flow matrix differs; retain nine states at 100%')
    for variant in component['variants']:
        data = variant.get('expandedContract')
        state = re.search(r'State=([^,]+)', variant['name'])
        if not data or not state or state[1] not in expected:
            fail(variant['id'], 'missing BE1 observation; re-export the selected component')
            continue
        state = state[1]
        if data['verticalSizing'] != 'AUTO' or abs(variant['height'] - data['contentBottom']) > .5:
            fail(variant['id'], 'BE1 root/content bounds differ; restore content-sized root after resize')
        if data['actionsStart'] < data['viewportEnd'] - .5:
            fail(variant['id'], 'BE1 actions overlap output; keep selected actions below viewport')
        if [a['label'] for a in data['actions']] != expected[state]:
            fail(variant['id'], 'BE1 actions do not match state; use existing owner callbacks')
        if state == 'Unavailable' and any(a['state'] != 'Disabled' for a in data['actions']):
            fail(variant['id'], 'BE1 unavailable actions must be disabled')
        if state in {'Preparing', 'Blocked'} and 'ожидает запуска' not in (data['queueMeta'] or ''):
            fail(variant['id'], 'BE1 queued metadata claims elapsed execution; preserve queued state')
        if data['technical'] != (state not in {'Idle', 'Unavailable'}):
            fail(variant['id'], 'BE1 technical data requires a task record; omit it without a record')
        if data['progress'] != ('Unknown' if state in {'Preparing', 'Running'} else None):
            fail(variant['id'], 'BE1 progress differs from no-event fixture; never manufacture measured progress')


def validate_terminal_focus(evidence, fail):
    """Keep the BE1 slot stable when a click changes terminal focus."""
    slots = evidence.get('slots', [])
    expected_slots = {(skin, flow, scale) for skin in ('B', 'windows95', 'windowsXP')
                      for flow in ('wide', 'stack') for scale in [1]}
    if {(s.get('skin'), s.get('flow'), s.get('scale')) for s in slots} != expected_slots or len(slots) != len(expected_slots):
        fail('Terminal A', 'missing BE1 Running terminal slots')
    for s in slots:
        if ((s['width'], s['height'], s['cardHeight']) !=
                (s['previousWidth'], s['previousHeight'], s['previousCardHeight'])
                or s['viewportEnd'] > s['actionsStart'] or not s['key']):
            fail(s['slot'], 'Terminal A changed the default BE1 slot or overlaps its actions')

    modes = {'3:0', '3:1', '3:2', '3:3'}
    states = {'Waiting', 'Reading', 'Focused'}
    expected = {(mode, scale, state) for mode in modes for scale in [1] for state in states}
    proofs = evidence.get('instances', [])
    by_case = {(p.get('mode'), p.get('scale'), p.get('state')): p for p in proofs}
    if set(by_case) != expected or len(proofs) != len(expected) or len({p.get('id') for p in proofs}) != len(expected):
        fail('Terminal A', 'missing actual BE1 terminal mode, scale or focus instances')
    def cells(proof):
        return [(r['x'], r['y'], r['w'], r['h'], r['size'], r['value'].removesuffix(' ▏')) for r in proof['rows']]

    for (mode, scale, state), p in by_case.items():
        active = state == 'Focused'
        if (p['viewMode'] != mode or p['componentState'] != state
                or p['viewportEnd'] > p['actionsStart']
                or any(r['y'] + r['h'] > p['height'] for r in p['rows'])
                or p['stroke'] != ('VariableID:3:15' if active else None)
                or p['strokeWeight'] != (2 if active else 0)):
            fail(p['id'], 'Terminal A focus border, mode or BE1 action placement differs')
        if state == 'Waiting' and ([r['value'] for r in p['rows']] != ['Терминал', 'Ожидаем вывод текущей задачи…'] or p['click']):
            fail(p['id'], 'Terminal A must preserve the original waiting placeholder')
        if state != 'Reading':
            continue
        focused = by_case.get((mode, scale, 'Focused'))
        if not focused:
            continue
        if p['click'] != focused['master']:
            fail(p['id'], 'Terminal A click does not target its matching focus variant')
        if ((p['width'], p['height']) != (focused['width'], focused['height'])
                or cells(p) != cells(focused) or not p['rows']
                or any(r['size'] != 12 * scale for r in p['rows'])):
            fail(p['id'], 'Terminal A focus changes output geometry or text')


def validate_ai_information(component, contract, fail):
    """Retain non-text information and its conditional meaning in the weekly-risk fixture."""
    fixture = contract.get('aiUsageFixture', {})
    if not fixture or fixture.get('period') != 'weekly' or not fixture.get('points'):
        fail(component['id'], 'AI source fixture absent; restore the measured information contract')
        return
    remaining = 1 - fixture['usedPercent'] / 100
    tick = 1 - fixture['elapsedFraction']
    for variant in component['variants']:
        data = variant.get('usageInformation', {})
        mini = 'Size=Mini' in variant['name']
        if data.get('providers') != (['Codex'] if mini else ['Codex', 'Claude Code']):
            fail(variant['id'], 'AI provider contract changed; Mini shows active provider, Full preserves both')
        if data.get('chartPoints') != len(fixture['points']) or data.get('chartTokens') != fixture['points'] or not data.get('todayReadout'):
            fail(variant['id'], 'AI daily chart/today readout lost; retain existing local-history information')
        if not data.get('chartVisible', False):
            fail(variant['id'], 'AI daily chart hidden; a retained invisible graph does not preserve information')
        if not data.get('resetLabel') or not data.get('remainingLabel'):
            fail(variant['id'], 'AI remaining/reset label lost; preserve measured window and reset meaning')
        if not data.get('flame'):
            fail(variant['id'], 'AI burn warning lost; preserve the existing risk symbol')
        if not data.get('popoverTargets') or any(target not in {n['id'] for n in contract['coverageNodes']} for target in data.get('popoverTargets', [])):
            fail(variant['id'], 'AI chart detail link lost; resolve the existing trend popover')
        if not mini and data.get('emptyProviderText') != 'Нет данных':
            fail(variant['id'], 'AI unavailable provider must not become a fabricated zero')
        meter = data.get('meter')
        if not meter:
            fail(variant['id'], 'AI measured meter lost; percentages alone are not the existing UI')
            continue
        if abs(meter['fill'] - meter['width'] * remaining) > .5 or meter['height'] != 6:
            fail(variant['id'], 'AI measured remaining geometry differs; derive fill from observed usage')
        expected = max(0, min(meter['width'] - 2, meter['width'] * tick - 1))
        if meter.get('tickX') is None or meter.get('tickWidth') != 2 or abs(meter['tickX'] - expected) > .5:
            fail(variant['id'], 'AI burn-rate marker missing or misplaced; preserve even-remaining tick')
        if abs(meter.get('trackOpacity', 1) - .06) > .001:
            fail(variant['id'], 'AI remaining track opacity differs; keep foreground and track separate')


def validate_mint(component, contract, fail):
    """Keep explicit installation/retry, readable status and content-sized recovery."""
    expected_names = {f'Density={density}, TextScale={scale}, State={state}'
                      for density in ['Compact', 'Expanded'] for scale in [100]
                      for state in ['Missing', 'Installing', 'Failed', 'Unavailable']}
    if {v['name'] for v in component['variants']} != expected_names:
        fail(component['id'], 'Mint state/density/scale matrix differs; preserve selected inline recovery')
    skin = 'windows95' if 'windows95' in component['name'] else 'windowsXP' if 'windowsXP' in component['name'] else 'B'
    colors = contract['semantic']['colors']
    roles = {value['id']: name for name, value in colors.items()}
    for variant in component['variants']:
        data = variant.get('mintContract', {})
        state = re.search(r'State=([^,]+)', variant['name'])
        if not data or not state:
            fail(variant['id'], 'missing Mint observation; re-export actual recovery component')
            continue
        state = state[1]
        expanded = 'Density=Expanded' in variant['name']
        scale = 1
        if data.get('verticalSizing') != 'AUTO' or abs(data.get('contentBottom', 0) - variant['height']) > .5:
            fail(variant['id'], 'Mint root/content bounds differ; keep recovery content-sized')
        expected = [] if state == 'Installing' else ['Повторить установку' if state == 'Failed' else 'Установить Mint и продолжить' if expanded else 'Установить и продолжить']
        actions = data.get('actions', [])
        if [a['label'] for a in actions] != expected:
            fail(variant['id'], 'Mint recovery actions differ; retain direct install/retry and no cancel or duplicate installation')
        if any((a['state'] == 'Disabled') != (state == 'Unavailable') for a in actions):
            fail(variant['id'], 'Mint action availability differs; preserve coordinator admission state')
        if any(a.get('labelHeight', 0) <= 0 or a.get('labelBottom', 0) > a['height'] + .5 for a in actions):
            fail(variant['id'], 'Mint action label clipped; wrap and grow the shared control')
        if bool(data.get('explanation')) != expanded:
            fail(variant['id'], 'Mint explanation lost or misplaced; Expanded retains full recovery context')
        if data.get('unmeasuredPercent'):
            fail(variant['id'], 'Mint installation has no measured total; remove fabricated percentage')
        font = 'SF Pro' if skin == 'B' else 'Mimic Win95' if skin == 'windows95' else 'Tahoma'
        if data.get('phaseFont') != font or data.get('phaseSize') != 11 * scale:
            fail(variant['id'], 'Mint phase font/scale violation; use exact caption face without shrinking')
        role = roles.get(data.get('phaseRole'))
        for mode in ['bLight', 'bDark'] if skin == 'B' else [skin]:
            if not role or contrast(colors[role]['values'][mode], colors['surface']['values'][mode]) < 4.5:
                fail(variant['id'], f'Mint enabled status contrast below4.5:1 in {mode}; use readable role and status symbol')


def validate_shared_feedback(component, contract, fail):
    """Observe rendered opacity and clone property links, not just variable existence."""
    feedback = contract.get('feedbackTokens', {})
    interactions = ['Default', 'Hover', 'Pressed', 'Focus']
    if component['id'] == '4:258':
        names = {f'State={value}, Interaction={interaction}, TextScale={scale}'
                 for value in ['Off', 'On'] for interaction in interactions + ['Disabled'] for scale in [100]}
    else:
        names = {f'State={value}, Interaction={interaction}, TextScale={scale}'
                 for value in ['Default', 'Selected'] for interaction in interactions for scale in [100]}
        names |= {f'State=Disabled, Interaction=Default, TextScale={scale}' for scale in [100]}
    if {v['name'] for v in component['variants']} != names:
        fail(component['id'], 'shared value/interaction matrix differs; retain selection under focus and feedback')
    for variant in component['variants']:
        data = variant.get('controlStateContract', {})
        state = re.search(r'Interaction=([^,]+)', variant['name'])
        state = state[1] if state else ''
        if 'State=Disabled,' in variant['name']:
            state = 'Disabled'
        role = 'disabledOpacity' if state == 'Disabled' else 'pressedOpacity' if state == 'Pressed' else None
        expected = feedback.get(role, {}).get('codeValue', 1) if role else 1
        if abs(data.get('opacity', -1) - expected) > .001:
            fail(variant['id'], 'shared feedback opacity differs; convert Figma percent to code fraction')
        if state == 'Focus' and not data.get('focus'):
            fail(variant['id'], 'shared control focus lost; bind visible accent focus stroke')
        if component['id'] == '4:288' and 'State=Selected,' in variant['name']:
            if data.get('selectionRole') != contract['semantic']['colors']['softSurface']['id']:
                fail(variant['id'], 'selected row lost its surface during interaction; preserve selection and focus independently')
        if not data.get('text') or any(not t.get('style') or not t.get('reference') for t in data['text']):
            fail(variant['id'], 'shared control text binding lost; restore text style and component property after cloning')


def validate_icon_action(component, contract, fail):
    """Check rendered glyphs and accessible-name data, including SVG paint visibility."""
    retro = '/ R1 /' in component['name']
    states = ['Default', 'Hover', 'Pressed', 'Focus', 'Disabled']
    expected = {(f'Skin={skin}, ' if retro else '') + f'State={state}, TextScale={scale}'
                for skin in (['windows95', 'windowsXP'] if retro else ['B'])
                for state in states for scale in [100]}
    if {v['name'] for v in component['variants']} != expected:
        fail(component['id'], 'icon action matrix differs; preserve skin, state and text scale')
    for variant in component['variants']:
        data = variant.get('iconContract', {})
        scale = 1
        if (variant['width'] != 28 * scale or variant['height'] != 28 * scale
                or data.get('iconWidth') != 16 * scale or data.get('innerWidth') != 16 * scale
                or not data.get('iconVisible')):
            fail(variant['id'], 'icon glyph/hit-area scale differs; scale inner artwork as well as instance bounds')
        if data.get('svgBackgroundVisible', True):
            fail(variant['id'], 'icon SVG background became visible; preserve original paint visibility when rebinding color')
        if not data.get('accessibleLabel') or not data.get('labelProperty') or not data.get('iconProperty'):
            fail(variant['id'], 'icon action lost name/swap binding; require AccessibleLabel and decorative Icon properties')
        state = re.search(r'State=([^,]+)', variant['name'])
        state = state[1] if state else ''
        expected_opacity = 1 if retro else .45 if state == 'Disabled' else .75 if state == 'Pressed' else 1
        if abs(data.get('opacity', -1) - expected_opacity) > .001:
            fail(variant['id'], 'icon feedback differs; B uses shared fractions, R1 keeps its existing artwork feedback')


def validate_generator_compact(component, contract, fail):
    """Keep TA1 useful and safe across responsive widths without duplicating task owners."""
    labels = {'NoContext': 'Выбрать проект', 'Empty': 'Проверить', 'NeedsPreview': 'Проверить',
              'Checking': 'Проверяем…', 'Previewing': 'Остановить', 'Ready': 'Создать',
              'Conflict': 'Создать', 'Running': 'Остановить', 'Failed': 'Проверить',
              'Unavailable': 'Проверить', 'Queued': 'Отменить', 'EmptyPlan': 'Создать',
              'Success': 'Проверить', 'Cancelled': 'Проверить', 'Interrupted': 'Проверить'}
    expected = {f'TextScale={scale}, State={state}' for scale in [100] for state in labels}
    if {v['name'] for v in component['variants']} != expected:
        fail(component['id'], 'TA1 state/scale matrix differs; preserve queue, empty plan and creation outcomes')
    skin = 'windows95' if 'windows95' in component['name'] else 'windowsXP' if 'windowsXP' in component['name'] else 'B'
    colors = contract['semantic']['colors']
    roles = {value['id']: name for name, value in colors.items()}
    disabled = {'Checking', 'Conflict', 'EmptyPlan', 'Unavailable'}
    canonical = {'NoContext': 'Проект не выбран', 'Empty': 'Сначала проверьте план',
                 'NeedsPreview': 'Нужна новая проверка', 'Checking': 'Проверяем пути и шаблоны…',
                 'Previewing': 'Проверка выполняется', 'Conflict': '! Файлы уже есть',
                 'Running': 'Создание файлов…', 'Failed': '! Ошибка создания файлов',
                 'Unavailable': 'Запуск недоступен', 'EmptyPlan': 'Нет будущих файлов',
                 'Success': '✓ Успешно · нужен план', 'Cancelled': '− Отменено · нужен план',
                 'Interrupted': '! Прервано · нужен план'}
    for variant in component['variants']:
        data = variant.get('generatorCompact', {})
        state = re.search(r'State=([^,]+)', variant['name'])
        if not data or not state or state[1] not in labels:
            fail(variant['id'], 'missing TA1 observation; re-export selected card and actual controls')
            continue
        state = state[1]
        scale = 1
        if (variant['height'] != 160 * scale or abs(data.get('contentBottom', 0) - variant['height']) > .5
                or abs(data.get('footerEnd', 0) - data.get('available', -1)) > .5):
            fail(variant['id'], 'TA1 card/footer bounds differ; retain160×scale and useful actions inside the card')
        action = data.get('primary') or {}
        allowed = {'Создать', 'В очередь'} if state == 'Ready' else {labels[state]}
        if action.get('label') not in allowed or ((action.get('state') == 'Disabled') != (state in disabled)):
            fail(variant['id'], 'TA1 primary action/availability differs; preserve current-plan guards and admitted-task cancellation')
        if action.get('labelHeight', 0) <= 0 or action.get('labelBottom', 0) > action.get('height', 0) + .5:
            fail(variant['id'], 'TA1 primary label clipped; grow/wrap the control without shrinking type')
        if data.get('parameterAction') != (state != 'NoContext'):
            fail(variant['id'], 'TA1 retained parameter action lost; compact tools must not require Extended')
        if state != 'NoContext' and not data.get('parameterLabel'):
            fail(variant['id'], 'TA1 parameter action has no visible/accessible name')
        font = 'SF Pro' if skin == 'B' else 'Mimic Win95' if skin == 'windows95' else 'Tahoma'
        if data.get('phaseFont') != font or data.get('phaseSize') != 11 * scale:
            fail(variant['id'], 'TA1 phase font/scale differs; keep exact caption metrics')
        if data.get('phaseTruncation') != 'DISABLED' or re.search(r'\d+\s*%', data.get('phase', '')):
            fail(variant['id'], 'TA1 canonical status truncated or claims fake progress; wrap the full state')
        if state in canonical and data.get('phase') != canonical[state]:
            fail(variant['id'], 'TA1 canonical status does not match state; preserve queue, failure and outcome meaning')
        if state == 'Queued' and ('очеред' not in data.get('phase', '').lower() or re.search(r'\d+:\d+', data['phase'])):
            fail(variant['id'], 'TA1 queue metadata claims execution; keep queued operation distinct from elapsed time')
        if data.get('nameBinding') != (state not in {'NoContext', 'Empty'}):
            fail(variant['id'], 'TA1 displayed-name binding differs; restore the state-appropriate data property')
        if not (data.get('titleBinding') if skin == 'B' else data.get('captionExposed')):
            fail(variant['id'], 'TA1 tool title has no working adapter; expose the existing R1 caption instead of an unused proxy')
        role = roles.get(data.get('phaseRole'))
        for mode in ['bLight', 'bDark'] if skin == 'B' else [skin]:
            if not role or contrast(colors[role]['values'][mode], colors['surface']['values'][mode]) < 4.5:
                fail(variant['id'], f'TA1 enabled status contrast below4.5:1 in {mode}; use readable role and explicit state')


def validate_work_compact(component, fail, actual_instance=False):
    """Keep approved Work actions, R1 typography and real content above opaque artwork."""
    states = {'Ready', 'Refreshing', 'Stale', 'Empty', 'Loading', 'Unavailable'}
    expected = {f'Size={size}, State={state}, TextScale={scale}'
                for size in ['Mini', 'Full'] for state in states for scale in [100]}
    if not actual_instance and {v['name'] for v in component['variants']} != expected:
        fail(component['id'], 'Work state/size/scale matrix differs; restore six states in Mini/Full at 100%')
    skin = 'windows95' if 'windows95' in component['name'] else 'windowsXP' if 'windowsXP' in component['name'] else 'B'
    for variant in component['variants']:
        data = variant.get('workCompact', {})
        state = re.search(r'State=([^,]+)', variant['name'])
        if not data or not state or state[1] not in states:
            fail(variant['id'], 'missing Work observation; export the actual compact tree')
            continue
        state = state[1]
        scale = 1
        mini = 'Size=Mini' in variant['name']
        has_issue = state in {'Ready', 'Refreshing', 'Stale'}
        if (variant['height'] != 160 * scale or data['contentBottom'] > variant['height'] + .5
                or data['footerEnd'] > data['available'] + .5):
            fail(variant['id'], 'Work compact content overflow; preserve160×scale and fit useful actions inside insets')
        if not data.get('contentAboveArtwork'):
            fail(variant['id'], 'Work content hidden by artwork; keep the opaque R1 frame below content')
        actions = ['copy context', 'documents'] if has_issue else ['choose issue'] if state == 'Empty' else ['connect service'] if state == 'Unavailable' else []
        if data.get('hasIssue') != has_issue or data.get('actions') != actions:
            fail(variant['id'], 'Work useful actions differ; retain cached issue copy/documents or the direct recovery action')
        if not data.get('selectorExposed') or data['selectorTextHeight'] + .5 < data['selectorLineHeight']:
            fail(variant['id'], 'Work selector data/line box lost; expose its retained label and fit the full text line')
        if has_issue:
            title = data.get('title') or {}
            family = 'SF Pro' if skin == 'B' else 'Mimic Win95' if skin == 'windows95' else 'Tahoma'
            size = (13 if mini else 18) * scale if skin == 'B' else 11 * scale
            if (title.get('family') != family or title.get('size') != size
                    or title.get('fontStyle') != ('Semibold' if skin == 'B' else 'Bold')):
                fail(variant['id'], 'Work title typography differs; use B body/workTitle or R1 bold body11×scale')
            if (title.get('lines') != 2 or title.get('truncation') != 'ENDING'
                    or title.get('height', 0) > title.get('lineHeight', 0) * 2 + .5):
                fail(variant['id'], 'Work title escaped two-line limit; restore truncation after applying text style')
            if not actual_instance and not title.get('property'):
                fail(variant['id'], 'Work title property lost; reconnect editable issue data')
            document = data.get('document') or {}
            if document.get('height', 0) > document.get('lineHeight', 0) + .5:
                fail(variant['id'], 'Work document label split; fit the whole word without shrinking text')
        if state == 'Stale' and data.get('status') != 'Данные устарели':
            fail(variant['id'], 'Work stale meaning lost; retain the explicit cached-data warning')
        if data.get('unmeasuredPercent'):
            fail(variant['id'], 'Work loading has no measured total; omit fabricated percentages')


def validate(contract, coverage, root=None, complete=False):
    """Return concrete violations; integrity PASS never means the whole system is complete."""
    errors = []
    def fail(place, message):
        errors.append(f'{place}: {message}')
    def identities(items, label):
        ids = [item['id'] for item in items]
        for key, count in Counter(ids).items():
            if count > 1:
                fail(label, f'duplicate {key}; keep one canonical identity')
        return set(ids)

    variables = identities(contract['variables'] + contract['externalVariables'], 'Figma variables')
    styles = identities(contract['styles'] + contract['externalStyles'], 'Figma styles')
    components = identities(contract['components'], 'Figma component sets')
    dependencies = identities(contract['dependencies'], 'Figma component dependencies')
    nodes = identities(contract['coverageNodes'], 'Figma coverage nodes') | components
    variants = set()
    for component_id in set(contract['requiredVariants']) - components:
        fail(component_id, 'required component set absent; restore canonical asset')
    for component in contract['components']:
        rows = component['variants']
        variants |= identities(rows, component['id'])
        expected = set(contract['requiredVariants'].get(component['id'], []))
        for name in expected - {v['name'] for v in rows}:
            fail(component['id'], f'missing required variant {name}; restore state/scale master')
        if not rows or len(rows) > 30:
            fail(component['id'], 'expected 1–30 variants; split independent state axes')
        for name, count in Counter(v['name'] for v in rows).items():
            if count > 1:
                fail(component['id'], f'duplicate variant {name}; give each property combination one master')
            scale = re.search(r'\bTextScale\s*=\s*(\d+)', name)
            if scale and scale[1] != '100':
                fail(component['id'], f'unsupported text scale in {name}; Mimic uses 100%')
        if component['id'] == '4:151':
            labels = {'Queued': '◷ В очереди', 'Running': '◌ Выполняется', 'Success': '✓ Успешно', 'Error': '! Ошибка', 'Cancelled': '− Отменено', 'Unknown': '? Нет данных'}
            for variant in rows:
                state = re.search(r'State=([^,]+)', variant['name'])
                if not state or variant.get('canonicalText') != labels.get(state[1]):
                    fail(variant['id'], 'state text does not match canonical status; restore symbol and localized state label')
        if component.get('pattern') == 'bootstrapCompactBS3':
            validate_bs3(component, contract, fail)
        if component.get('pattern') == 'bootstrapExpandedBE1':
            validate_be1(component, fail)
        if component.get('pattern') == 'aiUsageCurrentCompact':
            validate_ai_information(component, contract, fail)
        if component.get('pattern') == 'bootstrapMintRecovery':
            validate_mint(component, contract, fail)
        if component.get('pattern') == 'iconAction':
            validate_icon_action(component, contract, fail)
        if component.get('pattern') == 'generatorCompactTA1':
            validate_generator_compact(component, contract, fail)
        if component.get('pattern') == 'workCompactB23':
            validate_work_compact(component, fail)
        if component.get('pattern') == 'generatorKindSelection':
            validate_generator_kind(component, fail)
        if component.get('pattern') == 'generatorFormTA1':
            validate_generator_form(component, contract, fail)
        if component['id'] in {'4:258', '4:288'}:
            validate_shared_feedback(component, contract, fail)
        if component.get('pattern') == 'settingsS1Shell':
            expected = {f'Skin={skin}, Flow={flow}, TextScale={scale}' for skin in ['B', 'windows95', 'windowsXP'] for flow, scale in [('Wide', 100), ('Compact', 100)]}
            if {v['name'] for v in rows} != expected:
                fail(component['id'], 'S1 adaptive matrix differs; keep Wide and Compact at 100%')
            for variant in rows:
                data = variant.get('adaptationContract', {})
                if data.get('verticalSizing') != 'AUTO' or abs(variant['height'] - data.get('contentBottom', 0)) > .5:
                    fail(variant['id'], 'S1 root/content bounds differ; keep auxiliary form content-sized')
                wide = 'Flow=Wide' in variant['name']
                if data.get('categories') != (6 if wide else 0) or data.get('picker') != (not wide):
                    fail(variant['id'], 'S1 category navigation differs; preserve six groups or the compact picker')
        for kind, target, consumer in component['refs']:
            known = {'variable': variables, 'style': styles, 'component': dependencies}.get(kind, set())
            if target not in known:
                fail(f'Figma {consumer} ({component["id"]})', f'unknown {kind} {target}; repair binding or refresh resolved export')
    work_components = {c['id'] for c in contract['components'] if c.get('pattern') == 'workCompactB23'}
    if work_components:
        proofs = contract.get('workInstanceProofs', [])
        cases = {(p.get('mode'), p.get('name')) for p in proofs}
        expected_cases = {(mode, f'Size={size}, State={state}, TextScale={scale}')
                          for mode in ['Mode / 3:0', 'Mode / 3:1', 'Mode / 3:2', 'Mode / 3:3']
                          for size, state, scale in [('Mini', 'Ready', 100), ('Full', 'Stale', 100)]}
        if cases != expected_cases or len(proofs) != len(expected_cases):
            fail('Work instances', 'missing real Work mode/scale proof; export the eight 100% reference instances')
        for proof in proofs:
            if proof.get('componentId') not in work_components:
                fail(proof['id'], 'Work instance references an unknown master; restore its component connection')
            validate_work_compact({'id': proof['id'], 'name': proof.get('componentName', ''), 'variants': [proof]}, fail, actual_instance=True)
    validate_code_typography(contract.get('codeTypographyProofs', []), fail)
    validate_code_typography_roles(contract, fail)
    validate_generator_instances(contract.get('generatorFormInstances', []), contract.get('generatorListFixtures', []), fail)
    validate_catalog_scroll(contract.get('catalogScrollProofs', []), fail)
    validate_retro_scroll(contract.get('retroScrollProofs', []), fail)
    validate_branch_scroll(contract.get('branchScrollProofs', []), fail)
    validate_terminal_focus(contract.get('terminalFocusProofs', {}), fail)
    ci_compact_masters = {v['id'] for c in contract['components'] if c['name'].endswith('/ Compact R5')
                          for v in c['variants']}
    validate_ci_compact(contract.get('ciCompactProofs', []), ci_compact_masters, fail)
    nodes |= variants
    feedback = contract.get('feedbackTokens', {})
    expected_feedback = {'disabledOpacity': .45, 'pressedOpacity': .75, 'hoverOpacity': .06,
                         'highContrastHoverOpacity': .12, 'pressedScale': .99}
    for role, expected in expected_feedback.items():
        value = feedback.get(role, {})
        factor = .01 if role.endswith('Opacity') else 1
        if (value.get('id') not in variables or value.get('codeFactor') != factor
                or abs(value.get('figmaValue', -1) * factor - expected) > .0001
                or value.get('codeValue') != expected):
            fail('Figma states/' + role, 'feedback token/unit mapping differs; OPACITY percent must export as source fraction')
    if root:
        source_states = json.loads((root / 'Sources/MimicCore/Resources/panel-design-tokens.json').read_text())['states']
        for role, value in source_states.items():
            if role not in feedback or feedback[role].get('codeValue') != value:
                fail('Figma states/' + role, 'source feedback token differs; synchronize exported role and actual component bindings')
    for role in ['cardInsetTop', 'cardInsetLeading', 'cardInsetBottom', 'cardInsetTrailing']:
        value = contract.get('scaledCardInsets', {}).get(role, {})
        source = contract['semantic']['metrics'].get(role, {})
        modes = value.get('values', {})
        expected_alias = {'type': 'VARIABLE_ALIAS', 'id': source.get('id')}
        if (value.get('id') not in variables or modes.get('69:0') != expected_alias
                or not isinstance(source.get('value'), (int, float))
                or set(modes) != {'69:0'}):
            fail('Figma geometry/' + role, 'card inset scale/alias differs; bind 100% to the canonical role')
    for kind in ['colors', 'metrics']:
        for role in set(contract['requiredTokenRoles'][kind]) - set(contract['semantic'][kind]):
            fail('Figma semantic/' + kind, f'missing required role {role}; restore semantic token')
    for role, value in contract['semantic']['metrics'].items():
        if value['id'] not in variables:
            fail(f'metric/{role}', f'unknown variable {value["id"]}; export canonical role')
    for role, value in contract['semantic']['colors'].items():
        if value['id'] not in variables or set(value['values']) != {'bLight', 'bDark', 'windows95', 'windowsXP'}:
            fail(f'color/{role}', 'missing canonical variable or one of four modes; complete role bindings')
    geometry = contract.get('themeScaleGeometry', {}).get('progressHeight')
    if geometry:
        variable = next((v for v in contract['variables'] if v['id'] == geometry['id']), None)
        collection = next((c for c in contract.get('collections', []) if variable and c['id'] == variable['collectionId']), None)
        named = {mode['name']: geometry['values'].get(mode['modeId']) for mode in collection['modes']} if collection else {}
        if named != {'B100': 6, 'R1100': 13}:
            fail('progressHeight', 'standard progress height must be 6/13; restore the geometry for B and R1')

    rows = coverage['rows']
    family_ids = identities(rows, 'coverage families')
    for missing in set(contract['requiredFamilies']) - family_ids:
        fail('coverage.json', f'missing required surface family {missing}; restore row and evidence')
    registered = Counter()
    for row in rows:
        if row.get('textScale') != [1]:
            fail(f'coverage.json/{row["id"]}', 'Mimic uses a single 100% acceptance scale')
        if any(re.search(r'(?:200-percent|200%)', size) for size in row['sizes']):
            fail(f'coverage.json/{row["id"]}', 'replace obsolete scale labels with the actual width at 100%')
        web_hosts = row['web'].get('hosts')
        if (not isinstance(web_hosts, list) or len(set(web_hosts)) != len(web_hosts)
                or not set(web_hosts).issubset({'codex', 'openCode'})
                or bool(web_hosts) != row['web']['applicable']):
            fail(f'coverage.json/{row["id"]}/web', 'declare the applicable Codex and OpenCode hosts')
            web_hosts = []
        for node in row['figmaNodes']:
            if node not in nodes:
                fail(f'coverage.json/{row["id"]}', f'unknown Figma node {node}; fix reference and resolve live node')
        for view in row['native']['views']:
            registered[(view['file'], view['type'], view['kind'])] += 1
        for platform in ['native', 'web']:
            surface = row[platform]
            sizes = surface.get('sizes', row['sizes'])
            if not sizes or not set(sizes).issubset(row['sizes']):
                fail(f'coverage.json/{row["id"]}/{platform}', 'use applicable sizes from the family')
            if not surface['applicable'] and not surface.get('reason') and not surface.get('views'):
                fail(f'coverage.json/{row["id"]}/{platform}', 'non-applicability needs an explicit reason')
            if root:
                for file in surface['files']:
                    if not (root / file).is_file():
                        fail(f'coverage.json/{row["id"]}', f'missing {file}; update implementation mapping')
        if complete:
            for field in ['figmaStatus', 'nativeStatus', 'webStatus', 'acceptanceStatus']:
                allowed = {'complete', 'passed', 'not-applicable'}
                value = row.get(field, 'unqualified')
                if value not in allowed:
                    fail(f'coverage.json/{row["id"]}/{field}', f'{value}; qualification not complete')
            if not row['figmaNodes']:
                fail(f'coverage.json/{row["id"]}', 'missing required Figma asset; a complete flag is not design coverage')
            for platform in ['native', 'web']:
                if not row[platform]['applicable']:
                    continue
                proof = row.get('runtimeEvidence', {}).get(platform, {})
                if not proof.get('sourceSnapshot') or not proof.get('cases'):
                    fail(f'coverage.json/{row["id"]}/{platform}', 'missing runtime evidence tied to source snapshot')
                    continue
                evidence_path = f'coverage.json/{row["id"]}/{platform}'
                snapshot = proof['sourceSnapshot']
                source_files = snapshot.get('files', {}) if isinstance(snapshot, dict) else {}
                if not source_files or not set(row[platform]['files']).issubset(source_files):
                    fail(evidence_path, 'source snapshot must include SHA-256 hashes for the surface files')
                elif root:
                    for file, digest in source_files.items():
                        if not evidence_file(root, file, digest):
                            fail(evidence_path, f'source snapshot missing or changed: {file}')
                hosts = ['macOS'] if platform == 'native' else web_hosts
                sizes = row[platform].get('sizes', row['sizes'])
                cells = {}
                for cell in proof['cases']:
                    key = tuple(cell.get(field) for field in ('host', 'theme', 'size', 'textScale', 'state'))
                    if key in cells or any(value not in options for value, options in zip(
                        key, (hosts, row['themes'], sizes, row['textScale'], row['states'])
                    )):
                        fail(evidence_path, f'duplicate or inapplicable runtime case: {key}')
                    cells[key] = cell
                for host in hosts:
                    for theme in row['themes']:
                        for size in sizes:
                            for scale in row['textScale']:
                                for state in row['states']:
                                    cell = cells.get((host, theme, size, scale, state), {})
                                    artifact = cell.get('artifact', proof.get('artifact'))
                                    digest = cell.get('artifactSHA256', proof.get('artifactSHA256'))
                                    path = f'{evidence_path}/{host}/{theme}/{size}/{scale}/{state}'
                                    if cell.get('result') not in {'PASS', 'N/A'} or not artifact or cell.get('result') == 'N/A' and not cell.get('reason'):
                                        fail(path, 'missing passing matrix cell or justified non-applicability evidence')
                                    elif root and not evidence_file(root, artifact, digest):
                                        fail(path, 'missing or changed runtime artifact')
    inventory = Counter((v['file'], v['type'], v['kind']) for v in contract['nativeInventory'])
    for view in (inventory - registered).elements():
        fail(f'{view[0]}::{view[1]}', 'UI declaration absent from coverage; assign owning family')
    for view in (registered - inventory).elements():
        fail(f'{view[0]}::{view[1]}', 'duplicate or stale UI registration; reconcile inventory')
    if set(coverage['requiredSettingsGroups']) != set(contract['requiredSettingsGroups']):
        fail('coverage.json/requiredSettingsGroups', 'settings group omitted or changed; reconcile all groups')
    for block in coverage['builtInBlocks']:
        if block['family'] not in family_ids:
            fail('coverage.json/builtInBlocks/' + block['id'], f'unknown family {block["family"]}')
        else:
            family = next(row for row in rows if row['id'] == block['family'])
            for host in ('codex', 'openCode'):
                if block.get(host) is not (host in family['web'].get('hosts', [])):
                    fail('coverage.json/builtInBlocks/' + block['id'], f'{host} applicability differs from owning family')
    for fixture in contract.get('measuredProgressFixtures', []):
        completed, total = fixture['steps']
        if total <= 0 or not 0 <= completed <= total or abs(fixture['extent'] - fixture['track'] * completed / total) > .5:
            fail(fixture['bar'], 'measured progress geometry differs from observed counter; recompute fill from available width')
    if root:
        current = native_declarations(root)
        for view in (current - registered).elements():
            fail(f'{view[0]}::{view[1]}', 'new UI declaration missing from registry; add owning surface')
        for view in (registered - current).elements():
            fail(f'{view[0]}::{view[1]}', 'registered UI declaration no longer exists; refresh registry')
        web_registered = {file for row in rows for file in row['web']['files']}
        for file in web_ui_files(root) - web_registered:
            fail(file, 'web UI construction missing from registry; assign owning surface')
        design = root / 'Sources/Mimic/Design.swift'
        group_enum = re.search(r'enum SettingsGroup[^\{]*\{(.*?)\n\s*var id', design.read_text(), re.S)
        actual_groups = {name.strip() for line in re.findall(r'\bcase\s+([^\n]+)', group_enum[1] if group_enum else '') for name in line.split(',')}
        if not group_enum or actual_groups != set(coverage['requiredSettingsGroups']):
            fail(str(design), 'settings group missing from coverage; reconcile SettingsGroup cases')
        layout = root / 'Sources/MimicCore/PanelLayout.swift'
        match = re.search(r'private static let builtinNames = (\[[^\n]+\])', layout.read_text())
        if not match:
            fail(str(layout), 'cannot resolve built-in block list; update checker parser explicitly')
        elif set(json.loads(match[1])) != {b['id'] for b in coverage['builtInBlocks']}:
            fail(str(layout), 'built-in block missing from coverage; reconcile builtInBlocks')
        tokens_path = root / 'Sources/MimicCore/Resources/panel-design-tokens.json'
        tokens = json.loads(tokens_path.read_text())
        for key, value in tokens['metrics'].items():
            actual = contract['semantic']['metrics'].get(key)
            if not actual or actual['value'] != value:
                fail(str(tokens_path) + '/metrics/' + key, 'Figma role missing or differs; reconcile canonical metric')
        palettes = {'bLight': tokens['palettes']['light'], 'bDark': tokens['palettes']['dark'], **tokens['retroPalettes']}
        for mode, palette in palettes.items():
            for role, color in palette.items():
                actual = contract['semantic']['colors'].get(role, {}).get('values', {}).get(mode)
                if actual != color.lower():
                    fail(str(tokens_path) + '/' + mode + '/' + role, 'Figma semantic color differs or is missing')
        appearance_path = root / 'Sources/MimicCore/PanelAppearance.swift'
        enum = re.search(r'enum PanelAppearance[^\{]*\{(.*?)(?:\n\s*(?:public |private )?(?:var|func|static)|\n\})', appearance_path.read_text(), re.S)
        if not enum:
            fail(str(appearance_path), 'cannot inspect appearance enum; update parser')
        elif re.search(r'\bcase\b[^\n]*\blegacy\b', enum[1]):
            fail(str(appearance_path), 'legacy renderer returned; allow legacy only at migration input')
    if complete and (not contract['snapshotComplete'] or not coverage['complete']):
        fail('completion gate', 'full Figma/native/web evidence is incomplete; integrity is not release acceptance')
    if complete and contract.get('pending'):
        fail('completion gate', 'unresolved contract obligations remain; attach evidence before clearing them')
    return errors


def evidence_file(root, relative, digest):
    """Evidence refers to an immutable file inside the checked snapshot."""
    if not isinstance(relative, str) or not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
        return False
    if Path(relative).is_absolute():
        return False
    path = (root / relative).resolve()
    return path.is_relative_to(root.resolve()) and path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    home = Path(__file__).resolve().parents[1]
    public = (home / 'DesignSystem/contract.json').is_file()
    refs = home / ('DesignSystem' if public else 'references')
    parser.add_argument('--contract', type=Path, default=refs / ('contract.json' if public else 'figma-contract.json'))
    parser.add_argument('--coverage', type=Path, default=refs / ('surfaces.json' if public else 'coverage.json'))
    parser.add_argument('--root', type=Path, help='Current Mimic checkout; additionally checks source inventory and token parity')
    parser.add_argument('--complete', action='store_true', help='Require full Figma/native/web acceptance; currently expected to fail')
    args = parser.parse_args()
    try:
        contract = json.loads(args.contract.read_text())
        coverage = json.loads(args.coverage.read_text())
    except FileNotFoundError as error:
        print(f'FAIL {error.filename}: missing exported contract/surface registry; restore the offline snapshot')
        return 1
    except json.JSONDecodeError as error:
        print(f'FAIL contract JSON:{error.lineno}: {error.msg}; repair the exported JSON')
        return 1
    root = args.root or (home if args.complete and public else None)
    errors = validate(contract, coverage, root, args.complete)
    if errors:
        print('\n'.join('FAIL ' + error for error in errors))
        return 1
    print(f'PASS exported integrity: {len(contract["components"])} sets, {sum(len(c["variants"]) for c in contract["components"])} variants, {len(contract["nativeInventory"])} native declarations; full acceptance requires --complete')
    return 0


if __name__ == '__main__':
    sys.exit(main())
