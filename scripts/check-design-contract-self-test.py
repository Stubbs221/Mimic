#!/usr/bin/env python3
# Created by Василий Маслов on 30.10.2026.
"""Exercise checker failures on temporary corrupted exports and source fixtures."""
import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
here = Path(__file__).resolve().parent
checker = here / ('check_contract.py' if (here / 'check_contract.py').exists() else 'check-design-contract.py')
spec = importlib.util.spec_from_file_location('mimic_design_contract', checker)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
validate = module.validate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--node', type=Path, help='Existing Node executable for normal-entry fixtures')
    args = parser.parse_args()
    node = args.node or shutil.which('node')
    if not node:
        parser.error('Node is required for normal-entry fixtures; provide --node from the existing runtime')
    home = here.parent
    public = (home / 'DesignSystem/contract.json').is_file()
    refs = home / ('DesignSystem' if public else 'references')
    contract = json.loads((refs / ('contract.json' if public else 'figma-contract.json')).read_text())
    coverage = json.loads((refs / ('surfaces.json' if public else 'coverage.json')).read_text())
    baseline = validate(contract, coverage, args.root)
    assert not baseline, baseline
    count = 0
    def bs3(c, skin='B'):
        return next(x for x in c['components'] if x.get('pattern') == 'bootstrapCompactBS3' and (skin in x['name'] if skin != 'B' else '/ R1 /' not in x['name']))['variants'][0]['compactContract']
    cases = []
    cases.extend([
        ('w2-list-limited-to-three', lambda c, r: c['branchScrollProofs'][0].update(rows=3), 'W2 branch list capped or unbounded'),
        ('w2-search-outside-document', lambda c, r: c['branchScrollProofs'][1].update(searchOwner=None), 'W2 scroll ownership differs'),
        ('w2-host-too-tall', lambda c, r: c['branchScrollProofs'][0].update(rootHeight=500), 'W2 branch list capped or unbounded'),
        ('w2-thumb-art-default', lambda c, r: next(p for p in c['branchScrollProofs'] if p['railVisible']).update(artHeight=999), 'W2 branch thumb differs'),
        ('ci-shared-run-identity', lambda c, r: c['ciCompactProofs'][1]['runs'][1].update(runID=c['ciCompactProofs'][1]['runs'][0]['runID']), 'CI R5 compact run actions or token setup missing'),
        ('ci-fictional-check-progress', lambda c, r: next(p for p in c['ciCompactProofs'] if p['state'] == 'Unknown')['runs'][0].update(count='4/6'), 'CI R5 progress must stay unknown'),
    ])
    cases.extend([
        ('r1-short-thumb-inherits-long-default', lambda c, r: c['retroScrollProofs'][1].update(thumb=263), 'R1 short thumb overlaps arrows'),
        ('r1-arrow-scales-with-viewport', lambda c, r: c['retroScrollProofs'][0]['arrows'][0].update(anchor='SCALE'), 'R1 fixed arrows scaled or unanchored'),
    ])
    cases.extend([
        ('catalog-scroll-proof-missing', lambda c, r: c['catalogScrollProofs'].pop(), 'missing K1 master/consumer scroll proofs'),
        ('catalog-scrollbar-on-short-list', lambda c, r: c['catalogScrollProofs'][0].update(railVisible=True), 'K1 short list has an unnecessary scrollbar'),
        ('catalog-lost-list-owner', lambda c, r: c['catalogScrollProofs'][2].update(viewportParent='another-frame'), 'K1 list lost its non-scrolling wrapper'),
    ])
    for kind in ['variable', 'style', 'component']:
        def corrupt(c, r, kind=kind):
            c['components'][0]['refs'].append([kind, 'intentionally-unknown', 'fixture:consumer'])
        cases.append(('unknown-' + kind, corrupt, 'unknown ' + kind))
    cases.extend([
        ('missing-token', lambda c, r: c['semantic']['colors'].pop('ink'), 'missing required role ink'),
        ('missing-variant', lambda c, r: c['components'][0]['variants'].pop(), 'missing required variant'),
        ('wrong-status-label', lambda c, r: next(x for x in c['components'] if x['id'] == '4:151')['variants'][2].update(canonicalText='◷ В очереди'), 'state text does not match'),
        ('missing-family', lambda c, r: r['rows'].pop(), 'missing required surface family'),
        ('unknown-figma-node', lambda c, r: r['rows'][0]['figmaNodes'].append('fixture:missing'), 'unknown Figma node'),
        ('missing-native-owner', lambda c, r: next(x for x in r['rows'] if x['native']['views'])['native']['views'].pop(), 'UI declaration absent from coverage'),
        ('missing-built-in', lambda c, r: r['builtInBlocks'].pop(), 'built-in block missing from coverage'),
    ])
    cases += [
        ('empty-compact-actions', lambda c, r: bs3(c).update(actions=[]), 'compact actions do not match state'),
        ('shrunk-phase-font', lambda c, r: bs3(c).update(phaseSize=9), 'phase font/scale violation'),
        ('footer-overflow', lambda c, r: bs3(c).update(footerEnd=999), 'BS3 height/footer violation'),
        ('low-r1-contrast', lambda c, r: bs3(c, 'windows95').update(phaseRole=c['semantic']['colors']['muted']['id']), 'enabled phase contrast below4.5'),
        ('measured-fill-width', lambda c, r: c['measuredProgressFixtures'][0].update(extent=1), 'measured progress geometry differs'),
    ]
    def wrong_progress(c, r):
        v = next(x for x in c['components'] if x.get('pattern') == 'bootstrapCompactBS3')['variants']
        next(x for x in v if x['name'].endswith('State=Running'))['compactContract']['progress']['value'] = '40'
    def fake_percent(c, r):
        v = next(x for x in c['components'] if x.get('pattern') == 'bootstrapCompactBS3')['variants']
        next(x for x in v if x['name'].endswith('State=Running'))['compactContract']['phase'] = 'Готово73%'
    def wrong_height(c, r):
        next(x for x in c['components'] if x.get('pattern') == 'bootstrapCompactBS3')['variants'][0]['height'] = 172
    def wrong_scale(c, r):
        geometry = c['themeScaleGeometry']['progressHeight']
        variable = next(x for x in c['variables'] if x['id'] == geometry['id'])
        collection = next(x for x in c['collections'] if x['id'] == variable['collectionId'])
        mode = next(x['modeId'] for x in collection['modes'] if x['name'] == 'R1100')
        geometry['values'][mode] = 26
    cases += [('unmeasured-fill', wrong_progress, 'unmeasured progress must remain Unknown'), ('fake-percentage', fake_percent, 'must not claim a percentage'), ('card-height', wrong_height, 'BS3 height/footer violation'), ('unscaled-progress', wrong_scale, 'standard progress height must be 6/13')]
    def be1(c, state='Idle'):
        component = next(x for x in c['components'] if x.get('pattern') == 'bootstrapExpandedBE1')
        return next(x for x in component['variants'] if x['name'].endswith('State=' + state))['expandedContract']
    cases += [
        ('be1-root-overflow', lambda c, r: be1(c).update(verticalSizing='FIXED'), 'BE1 root/content bounds differ'),
        ('be1-output-overlap', lambda c, r: be1(c).update(actionsStart=0), 'BE1 actions overlap output'),
        ('terminal-focus-reflows-output', lambda c, r: next(p for p in c['terminalFocusProofs']['instances'] if p['state'] == 'Focused')['rows'][0].update(w=12), 'Terminal A focus changes output geometry'),
        ('terminal-focus-wrong-target', lambda c, r: next(p for p in c['terminalFocusProofs']['instances'] if p['state'] == 'Reading').update(click=None), 'Terminal A click does not target its matching focus variant'),
        ('be1-queued-fake-elapsed', lambda c, r: be1(c, 'Preparing').update(queueMeta='iOS ·01:09'), 'BE1 queued metadata claims elapsed'),
    ]
    def break_s1(c, r):
        component = next(x for x in c['components'] if x.get('pattern') == 'settingsS1Shell')
        component['variants'][0]['adaptationContract']['verticalSizing'] = 'FIXED'
    cases += [('s1-root-overflow', break_s1, 'S1 root/content bounds differ')]
    def ai(c):
        component = next(x for x in c['components'] if x.get('pattern') == 'aiUsageCurrentCompact')
        return next(v for v in component['variants'] if 'Size=Full' in v['name'])['usageInformation']
    cases += [
        ('ai-chart-removed', lambda c, r: ai(c).update(chartPoints=0), 'AI daily chart/today readout lost'),
        ('ai-chart-hidden', lambda c, r: ai(c).update(chartVisible=False), 'AI daily chart hidden'),
        ('ai-meter-removed', lambda c, r: ai(c).update(meter=None), 'AI measured meter lost'),
        ('ai-burn-marker-removed', lambda c, r: ai(c)['meter'].update(tickX=None), 'AI burn-rate marker missing'),
        ('ai-burn-symbol-removed', lambda c, r: ai(c).update(flame=False), 'AI burn warning lost'),
        ('ai-reset-removed', lambda c, r: ai(c).update(resetLabel=False), 'AI remaining/reset label lost'),
        ('ai-provider-dropped', lambda c, r: ai(c).update(providers=['Codex']), 'AI provider contract changed'),
    ]
    def mint(c, state='Missing', density='Compact'):
        component = next(x for x in c['components'] if x.get('pattern') == 'bootstrapMintRecovery')
        return next(v for v in component['variants'] if f'Density={density}' in v['name'] and v['name'].endswith('State=' + state))['mintContract']
    def shared(c, state='Disabled'):
        component = next(x for x in c['components'] if x['id'] == '4:258')
        return next(v for v in component['variants'] if f'Interaction={state}' in v['name'])['controlStateContract']
    cases += [
        ('feedback-fraction-as-percent', lambda c, r: c['feedbackTokens']['disabledOpacity'].update(figmaValue=.45), 'feedback token/unit mapping differs'),
        ('invisible-disabled-control', lambda c, r: shared(c).update(opacity=.0045), 'shared feedback opacity differs'),
        ('clone-label-property-lost', lambda c, r: shared(c)['text'][0].update(reference=None), 'shared control text binding lost'),
        ('mint-install-action-lost', lambda c, r: mint(c).update(actions=[]), 'Mint recovery actions differ'),
        ('mint-duplicate-install', lambda c, r: mint(c, 'Installing').update(actions=[{'label': 'Установить Mint', 'state': 'Default', 'height': 32, 'labelHeight': 16, 'labelBottom': 24}]), 'Mint recovery actions differ'),
        ('mint-root-fixed', lambda c, r: mint(c).update(verticalSizing='FIXED'), 'Mint root/content bounds differ'),
        ('mint-full-explanation-lost', lambda c, r: mint(c, density='Expanded').update(explanation=None), 'Mint explanation lost'),
        ('mint-fake-progress', lambda c, r: mint(c, 'Installing').update(unmeasuredPercent=True), 'Mint installation has no measured total'),
    ]
    def lose_selected_focus(c, r):
        component = next(x for x in c['components'] if x['id'] == '4:288')
        variant = next(v for v in component['variants'] if 'State=Selected, Interaction=Focus,' in v['name'])
        variant['controlStateContract']['selectionRole'] = None
    cases += [('row-selection-lost-under-focus', lose_selected_focus, 'selected row lost its surface')]
    def icon(c, retro=False, state='Default', scale=100):
        component = next(x for x in c['components'] if x.get('pattern') == 'iconAction' and ('/ R1 /' in x['name']) == retro)
        return next(v for v in component['variants'] if f'State={state},' in v['name'] and v['name'].endswith(f'TextScale={scale}'))['iconContract']
    def ta1(c, state='Ready', retro=False):
        component = next(x for x in c['components'] if x.get('pattern') == 'generatorCompactTA1' and ('/ R1 /' in x['name']) == retro)
        return next(v for v in component['variants'] if v['name'].endswith('State=' + state))['generatorCompact']
    cases += [
        ('icon-accessible-name-lost', lambda c, r: icon(c).update(accessibleLabel=''), 'icon action lost name/swap binding'),
        ('icon-inner-artwork-not-scaled', lambda c, r: icon(c).update(innerWidth=8), 'icon glyph/hit-area scale differs'),
        ('icon-hidden-svg-paint-exposed', lambda c, r: icon(c).update(svgBackgroundVisible=True), 'icon SVG background became visible'),
        ('icon-retro-press-faded', lambda c, r: icon(c, retro=True, state='Pressed').update(opacity=.75), 'icon feedback differs'),
        ('ta1-parameters-lost', lambda c, r: ta1(c).update(parameterAction=False), 'TA1 retained parameter action lost'),
        ('ta1-conflict-allows-create', lambda c, r: ta1(c, 'Conflict')['primary'].update(state='Default'), 'TA1 primary action/availability differs'),
        ('ta1-empty-plan-allows-create', lambda c, r: ta1(c, 'EmptyPlan')['primary'].update(state='Default'), 'TA1 primary action/availability differs'),
        ('ta1-finished-reuses-plan', lambda c, r: ta1(c, 'Success')['primary'].update(label='Создать'), 'TA1 primary action/availability differs'),
        ('ta1-queue-fake-elapsed', lambda c, r: ta1(c, 'Queued').update(phase='В очереди ·00:08'), 'TA1 queue metadata claims execution'),
        ('ta1-status-ellipsis', lambda c, r: ta1(c).update(phaseTruncation='ENDING'), 'TA1 canonical status truncated'),
        ('ta1-r1-caption-proxy-unused', lambda c, r: ta1(c, retro=True).update(captionExposed=False), 'TA1 tool title has no working adapter'),
        ('ta1-outcome-label-swapped', lambda c, r: ta1(c, 'Success').update(phase='− Отменено · нужен план'), 'TA1 canonical status does not match state'),
        ('card-inset-scale-lost', lambda c, r: c['scaledCardInsets']['cardInsetTop']['values'].update({'69:1': 10}), 'card inset scale/alias differs'),
    ]
    def work(c, state='Ready', scale=100, skin='B'):
        component = next(x for x in c['components'] if x.get('pattern') == 'workCompactB23'
                         and (skin in x['name'] if skin != 'B' else '/ R1 /' not in x['name']))
        return next(v for v in component['variants'] if v['name'] == f'Size=Mini, State={state}, TextScale={scale}')['workCompact']
    cases += [
        ('work-cached-actions-lost', lambda c, r: work(c, 'Stale').update(actions=[]), 'Work useful actions differ'),
        ('work-content-behind-artwork', lambda c, r: work(c, skin='windowsXP').update(contentAboveArtwork=False), 'Work content hidden by artwork'),
        ('work-wrong-xp-title-face', lambda c, r: work(c, skin='windowsXP')['title'].update(family='Trebuchet MS', size=13), 'Work title typography differs'),
        ('work-split-document-label', lambda c, r: work(c)['document'].update(height=76), 'Work document label split'),
        ('work-real-instance-overflow', lambda c, r: c['workInstanceProofs'][2]['workCompact'].update(contentBottom=999), 'Work compact content overflow'),
        ('work-real-instance-title-unbounded', lambda c, r: c['workInstanceProofs'][2]['workCompact']['title'].update(lines=None, height=240), 'Work title escaped two-line limit'),
        ('work-real-instance-proof-lost', lambda c, r: c['workInstanceProofs'].pop(), 'missing real Work mode/scale proof'),
    ]
    cases += [
        ('code-default-light-face', lambda c, r: c['codeTypographyProofs'][0]['font'].update(style='Light'), 'code font differs'),
        ('code-wrong-variation-axis', lambda c, r: c['codeTypographyProofs'][0]['font']['variationSettings'].pop('YAXS'), 'code font differs'),
        ('code-font-shrunk', lambda c, r: c['codeTypographyProofs'][0].update(fontSize=8), 'code size/leading differs'),
        ('code-clipped-line', lambda c, r: c['codeTypographyProofs'][0].update(height=8), 'code text bounds invalid'),
        ('code-shared-style-lost', lambda c, r: c['codeTypographyProofs'][0].update(style=''), 'code shared style lost'),
        ('code-mode-proof-missing', lambda c, r: c['codeTypographyProofs'].pop(), 'missing code mode/scale proof'),
    ]
    def section(c, kind, state=None, surface=None):
        return next(v['generatorForm'] for component in c['components'] if component.get('pattern') == 'generatorFormTA1'
                    for v in component['variants'] if v['generatorForm'].get('kind') == kind
                    and (state is None or v['generatorForm']['state'] == state)
                    and (surface is None or v['generatorForm'].get('surface') == surface))
    def kind_picker(c, scale=1):
        return next(v['generatorKind'] for component in c['components'] if component.get('pattern') == 'generatorKindSelection' and '/ R1 /' not in component['name']
                    for v in component['variants'] if v['generatorKind']['scale'] == scale)
    def remove_code_binding(c, r):
        next(s for s in c['styles'] if s['name'] == 'Mimic / Shared / code')['boundVariables'].pop('fontFamily')
    def literal_code_size(c, r):
        variable = next(v for v in c['variables'] if v['id'] == c['codeTypographyRoles']['codeFontSize'])
        variable['values'][next(iter(variable['values']))] = 11
    cases += [
        ('code-semantic-size-lost', lambda c, r: c['codeTypographyRoles'].pop('codeFontSize'), 'code semantic role/modes lost'),
        ('code-style-family-binding-lost', remove_code_binding, 'code style binding lost'),
        ('code-alias-replaced-by-literal', literal_code_size, 'code semantic alias differs'),
        ('kind-dark-label-linear-burn', lambda c, r: kind_picker(c)['labels'][0].update(blend='LINEAR_BURN'), 'generator adaptive label blend differs'),
        ('kind-opaque-native-backdrop', lambda c, r: kind_picker(c).update(shadeOpacity=1), 'generator native backdrop differs'),
        ('kind-label-shrunk', lambda c, r: kind_picker(c)['labels'][0].update(size=10), 'generator choice font differs'),
        ('form-invalid-name-feedback-lost', lambda c, r: section(c, 'name', 'Invalid').update(validation=False), 'TA1 name editor/validation differs'),
        ('form-readiness-recovery-lost', lambda c, r: section(c, 'readiness', 'Missing').update(settings=None), 'TA1 readiness differs'),
        ('form-command-disclosure-dead', lambda c, r: section(c, 'command', 'Closed').update(target=[]), 'TA1 disclosure link/value lost'),
        ('form-file-path-ellipsis', lambda c, r: section(c, 'file', 'New')['code'].update(truncation='ENDING'), 'TA1 code role differs'),
        ('form-failed-preview-error-lost', lambda c, r: section(c, 'plan', 'Failed').update(failure=False), 'TA1 plan information differs'),
        ('form-conflict-allows-create', lambda c, r: section(c, 'creation', 'Blocked')['action'].update(state='Default'), 'TA1 creation guard differs'),
        ('form-queued-fake-elapsed', lambda c, r: section(c, 'task', 'Queued').update(elapsed=True), 'TA1 task reference differs'),
        ('form-running-cancel-lost', lambda c, r: section(c, 'task', 'Running').update(cancel=False), 'TA1 task reference differs'),
        ('form-profile-fields-dropped', lambda c, r: section(c, 'root', surface='Codex').update(extraSlot=None), 'TA1 profile parameter slot lost'),
        ('form-escape-dead', lambda c, r: section(c, 'root').update(escape=False), 'TA1 close/Escape link lost'),
        ('form-unbounded-viewport', lambda c, r: section(c, 'root').update(maxViewport=None), 'TA1 viewport/header differs'),
        ('form-instance-width-collapsed', lambda c, r: c['generatorFormInstances'][1].update(width=32), 'TA1 actual viewport/width override failed'),
        ('form-instance-height-override-ignored', lambda c, r: c['generatorFormInstances'][4].update(viewport=1762), 'TA1 actual viewport/width override failed'),
        ('form-instance-thumb-fixed263', lambda c, r: c['generatorFormInstances'][0].update(railVisible=True, railWidth=17, document=1200, viewport=560, thumb=263), 'TA1 actual thumb extent differs'),
        ('form-list-ignores-row-count', lambda c, r: c['generatorListFixtures'][0].update(actualRows=3), 'TA1 variable-length list failed'),
    ]
    with tempfile.TemporaryDirectory(prefix='mimic-ds-check-fixtures-') as temp:
        temp = Path(temp)
        for name, mutate, expected in cases:
            changed_contract, changed_coverage = copy.deepcopy(contract), copy.deepcopy(coverage)
            mutate(changed_contract, changed_coverage)
            (temp / (name + '.json')).write_text(json.dumps({'contract': changed_contract, 'coverage': changed_coverage}))
            errors = validate(changed_contract, changed_coverage, args.root)
            assert any(expected in error for error in errors), (name, errors)
            print('PASS rejected ' + name)
            count += 1
        # Only copy UI source/metadata; never call an application action or build script.
        fixture_root = temp / 'source'
        files = {file for row in coverage['rows'] for platform in ['native', 'web'] for file in row[platform]['files']}
        files |= {'Sources/MimicCore/PanelAppearance.swift', 'Sources/MimicCore/PanelLayout.swift', 'Sources/MimicCore/PanelDesignSystem.swift', 'Sources/MimicCore/Resources/panel-design-tokens.json', 'Web/panel.css', 'Web/ui-kit.css', 'Web/appearance.ts', 'DesignSystem/contract.json', 'DesignSystem/surfaces.json'}
        files |= {str(path.relative_to(args.root)) for path in (args.root / 'Sources/Mimic').rglob('*.swift')}
        for file in files:
            target = fixture_root / file
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(args.root / file, target)
        assert not validate(contract, coverage, fixture_root)
        normal_command = [str(node), str(args.root / 'Web/check-design-system.mjs'), str(fixture_root)]
        result = subprocess.run(normal_command, text=True, capture_output=True)
        assert result.returncode == 0, result.stdout + result.stderr
        path = fixture_root / 'Sources/MimicCore/PanelAppearance.swift'
        path.write_text(path.read_text().replace('case tileGrid, windows95, windowsXP', 'case tileGrid, windows95, windowsXP, legacy'))
        assert any('legacy renderer returned' in error for error in validate(contract, coverage, fixture_root))
        print('PASS rejected legacy renderer; migration input remains allowed')
        count += 1
        shutil.copyfile(args.root / 'Sources/MimicCore/PanelAppearance.swift', path)
        added = fixture_root / 'Sources/Mimic/UnregisteredFixtureView.swift'
        added.write_text('import SwiftUI\nstruct UnregisteredFixtureView: View { var body: some View { Text("Fixture") } }\n')
        assert any('UnregisteredFixtureView' in error and 'missing from registry' in error for error in validate(contract, coverage, fixture_root))
        print('PASS rejected new unregistered UI declaration')
        count += 1
        added.unlink()
        def source_case(name, file, transform, expected, normal=False):
            nonlocal count
            path = fixture_root / file
            before = path.read_text() if path.exists() else None
            path.write_text(transform(before or ''))
            if normal:
                result = subprocess.run(normal_command, text=True, capture_output=True)
                errors = [result.stdout + result.stderr]
                assert result.returncode != 0, name
            else:
                errors = validate(contract, coverage, fixture_root)
            assert any(expected in error for error in errors), (name, errors)
            if before is None:
                path.unlink()
            else:
                path.write_text(before)
            assert not validate(contract, coverage, fixture_root)
            print('PASS rejected ' + name)
            count += 1
        source_case('inherited-native-control', 'Sources/Mimic/UnregisteredFixtureControl.swift', lambda s: 'import AppKit\nfinal class UnregisteredFixtureControl: NativeRetroControl {}\n', 'new UI declaration missing from registry')
        source_case('new-web-surface', 'Web/unregistered-fixture.ts', lambda s: "const fixture = document.createElement('section');\n", 'web UI construction missing from registry')
        source_case('new-settings-group', 'Sources/Mimic/Design.swift', lambda s: s.replace('case application, appearance, environment, aiIntegrations, ci, diagnostics', 'case application, appearance, environment, aiIntegrations, ci, diagnostics, fixtureOnly'), 'settings group missing from coverage')
        source_case('hyphenated-unknown-token-through-normal-check', 'Web/ui-kit.css', lambda s: s + '\n.fixture { color: var(--mimic-intentionally-unknown-role) }\n', 'unknown token intentionally-unknown-role', normal=True)
        def remove_family(s):
            data = json.loads(s)
            data['rows'].pop()
            return json.dumps(data)
        source_case('missing-family-through-normal-check', 'DesignSystem/surfaces.json', remove_family, 'missing required surface family', normal=True)
        assert any('completion gate' in error for error in validate(contract, coverage, complete=True))
        print('PASS complete gate rejects unfinished system')
        count += 1
        c, r = copy.deepcopy(contract), copy.deepcopy(coverage)
        c['snapshotComplete'] = r['complete'] = True
        c['pending'] = []
        for row in r['rows']:
            for field in ['figmaStatus', 'nativeStatus', 'webStatus', 'acceptanceStatus']:
                row[field] = 'passed'
        assert any('missing runtime evidence' in error for error in validate(c, r, complete=True))
        print('PASS complete flags without source-bound runtime evidence rejected')
        count += 1
        catalog = next(row for row in r['rows'] if row['id'] == 'tileCatalog')
        theme, size, state = catalog['themes'][0], catalog['web']['sizes'][0], catalog['states'][0]
        artifact = fixture_root / 'catalog-fixture.log'
        artifact.write_text('fixture PASS\n')
        proof = {
            'sourceSnapshot': {'files': {
                file: hashlib.sha256((fixture_root / file).read_bytes()).hexdigest()
                for file in catalog['web']['files']
            }},
            'artifact': artifact.name,
            'artifactSHA256': hashlib.sha256(artifact.read_bytes()).hexdigest(),
            'cases': [{
                'host': 'codex', 'theme': theme, 'size': size, 'textScale': 1,
                'state': state, 'result': 'PASS'
            }]
        }
        catalog['runtimeEvidence'] = {'web': proof}
        catalog_path = 'coverage.json/tileCatalog/web/'
        errors = validate(c, r, fixture_root, complete=True)
        assert any(catalog_path + f'openCode/{theme}/{size}/1/{state}' in error for error in errors)
        assert not any(catalog_path + f'codex/{theme}/{size}/1/{state}' in error for error in errors)
        print('PASS Codex evidence cannot cover the OpenCode case')
        count += 1
        artifact.write_text('changed fixture\n')
        assert any(catalog_path + f'codex/{theme}/{size}/1/{state}: missing or changed runtime artifact' in error
                   for error in validate(c, r, fixture_root, complete=True))
        print('PASS complete gate rejects modified runtime artifact')
        count += 1
    print(f'PASS baseline + {count} intentional failures; temporary fixtures removed; no application action executed')


if __name__ == '__main__':
    main()
