#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Created by Василий Маслов on 09.10.2026.
"""Protocol qualification with synthetic host identities; never starts the native app or project actions."""
import json
import os
import select
import subprocess
import sys
import time


def check(helper, client, mode=None):
    open_code = mode == '--opencode-agent'
    relay = mode == '--codex-stdio'
    notifications = []
    buffered = bytearray()
    process = subprocess.Popen([helper, '--fixture'] + ([mode] if mode else []), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL)

    def send(message):
        process.stdin.write((json.dumps(message) + '\n').encode())
        process.stdin.flush()

    def call(identifier, method, parameters):
        nonlocal buffered
        send({'jsonrpc': '2.0', 'id': identifier, 'method': method, 'params': parameters})
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if b'\n' in buffered:
                line, _, buffered = buffered.partition(b'\n')
                reply = json.loads(line)
                if 'id' not in reply and 'method' in reply:
                    notifications.append(reply['method'])
                if reply.get('id') == identifier:
                    assert 'error' not in reply, reply
                    return reply['result']
            else:
                if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                    break
                chunk = os.read(process.stdout.fileno(), 65536)
                if not chunk:
                    raise RuntimeError('MCP transport closed before its reply')
                buffered.extend(chunk)
        raise RuntimeError('Timed out waiting for MCP reply')

    try:
        initialized = call(1, 'initialize', {
            'protocolVersion': '2025-11-25', 'clientInfo': {'name': client, 'version': 'fixture'},
            'capabilities': {'experimental': {'io.modelcontextprotocol/ui': {'mimeTypes': ['text/html;profile=mcp-app']}}},
        })
        assert initialized['serverInfo']['name'] == ('mimic-opencode-agent' if open_code else 'mimic')
        send({'jsonrpc': '2.0', 'method': 'notifications/initialized'})
        tools = {tool['name']: tool for tool in call(2, 'tools/list', {})['tools']}
        for name in ['bind_project', 'get_build_readiness', 'wait_build_activity', 'get_build_result',
                     'build_project', 'run_selected_tests', 'get_build_configuration', 'get_agent_state',
                     'start_test_catalogue', 'get_test_catalogue', 'validate_selected_tests', 'run_verified_tests',
                     'preview_artifact_cleanup', 'cleanup_activity_artifacts', 'get_build_products', 'start_simulator_check']:
            assert name in tools, name
        assert tools['wait_build_activity']['inputSchema']['required'] == ['activityID']
        assert tools['wait_build_activity']['inputSchema']['properties']['timeoutMs']['maximum'] == 25000
        assert 'workflowID' not in tools['build_project']['inputSchema']['required']
        for name in ['get_build_readiness', 'wait_build_activity', 'get_build_result']:
            assert tools[name]['annotations']['readOnlyHint'] is True
        for tool in tools.values():
            assert 'clientSessionID' not in tool['inputSchema']['properties']
            assert 'helperIdentity' not in tool['inputSchema']['properties']
        for name in ['bind_project', 'get_build_readiness', 'wait_build_activity', 'get_build_result']:
            assert 'resourceUri' not in tools[name].get('_meta', {}).get('ui', {})
        assert tools['run_verified_tests']['inputSchema']['required'] == ['context', 'requestID', 'selectionID']
        assert tools['get_agent_state']['inputSchema']['required'] == []
        assert tools['cleanup_activity_artifacts']['annotations']['readOnlyHint'] is False
        assert tools['get_agent_state']['inputSchema']['properties']['includeWorkflows']['type'] == 'boolean'
        restore = tools['restore_build_resources']
        assert restore['annotations']['readOnlyHint'] is False
        assert restore['_meta']['ui']['visibility'] == ['app', 'model']
        assert set(restore['inputSchema']['required']) == {'context', 'resourceID', 'expectedVersion', 'requestID', 'userAuthorized'}
        assert restore['inputSchema']['additionalProperties'] is False
        assert restore['inputSchema']['properties']['expectedVersion']['type'] == ['string', 'null']
        for name, fields, required in [('list_macros', {'cursor', 'limit'}, []),
                                       ('get_macro', {'macroID', 'runID'}, ['macroID']), ('preview_macro', {'macroID'}, ['macroID'])]:
            tool = tools[name]
            assert tool['annotations']['readOnlyHint'] is True
            assert 'model' in tool['_meta']['ui']['visibility']
            assert set(tool['inputSchema']['properties']) == fields
            assert tool['inputSchema']['required'] == required
            assert tool['inputSchema']['additionalProperties'] is False
        launch = tools['start_macro']
        assert launch['annotations']['readOnlyHint'] is False
        assert set(launch['inputSchema']['required']) == {'context', 'macroID', 'revision', 'requestID', 'userAuthorized'}
        assert launch['inputSchema']['additionalProperties'] is False
        assert 'macro_catalogue_marker' not in tools
        if open_code:
            assert 'open_panel' not in tools
            assert all('model' in tool['_meta']['ui']['visibility'] for tool in tools.values())
        else:
            uri = tools['open_panel']['_meta']['ui']['resourceUri']
            resources = call(3, 'resources/list', {})['resources']
            assert any(resource['uri'] == uri for resource in resources)
            resource = call(4, 'resources/read', {'uri': uri})['contents'][0]
            assert resource['mimeType'] == 'text/html;profile=mcp-app'
            assert len(resource['text']) > 10000
            assert resource['_meta']['ui']['csp']['connectDomains'] == ['ws://127.0.0.1:*', 'wss://127.0.0.1:47931']
        metadata = {'mimic/openCodeSession': 'ses_fixture', 'mimic/openCodeDirectory': '/private/tmp/fixture'} if open_code else {}

        def state_call(identifier, arguments):
            return call(identifier, 'tools/call', {'name': 'get_agent_state', 'arguments': arguments, '_meta': metadata})['structuredContent']

        state = state_call(5, {})
        assert state['capabilities']['buildWorkflowVersion'] == 1
        assert state['capabilities']['toolSchemaRevision'] == 7
        assert state['capabilities']['workflowDiscovery'] and state['capabilities']['buildResourceRecovery']
        assert 'workflows' not in state
        routes = state_call(6, {'includeWorkflows': True})['workflows']
        assert len({route['id'] for route in routes}) == len(routes)
        recovery = next(route for route in routes if route['id'] == 'buildResourceRecovery')
        assert recovery['actionTools'] == ['restore_build_resources']
        macros = next(route for route in routes if route['id'] == 'macros')
        assert macros['entryTools'] == ['list_macros', 'preview_macro'] and macros['resultTools'] == ['get_macro']
        assert macros['actionTools'] == ['start_macro']
        for route in routes:
            for key in ('entryTools', 'actionTools', 'resultTools'):
                for name in route[key]:
                    assert 'model' in tools[name]['_meta']['ui']['visibility'], name
        assert ('reconnect_codex_plugin' in tools) == relay
        if relay:
            assert initialized['capabilities']['tools']['listChanged'] is True
            renewed = call(7, 'tools/call', {'name': 'reconnect_codex_plugin', 'arguments': {}})['structuredContent']
            assert renewed == {'status': 'helperReloaded', 'catalogueNotificationSent': True, 'hostCatalogueVerified': False}
            assert 'notifications/tools/list_changed' in notifications
            assert state_call(8, {'includeWorkflows': True})['workflows'] == routes
        process.stdin.close()
        process.wait(timeout=10)
        assert process.returncode == 0
        print('PASS: ' + client + ' stdio fixture, workflow map, resource recovery and macro schemas, visibility and EOF')
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=5)


if __name__ == '__main__':
    for client_name in ['codex-fixture', 'claude-code-fixture', 'generic-mcp-fixture']:
        check(sys.argv[1], client_name)
    check(sys.argv[1], 'opencode-fixture', '--opencode-agent')
    check(sys.argv[1], 'codex-stdio-relay-fixture', '--codex-stdio')
