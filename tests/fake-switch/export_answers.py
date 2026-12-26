#!/usr/bin/env python3
"""Writes tests/data/sim/answers.json: what the simulated devices answer, per platform, to the commands of the sample jobs.

The Pester session tests (tests/PSCatTools.Session.Tests.ps1) replay these answers through the tool's own session code,
without SSH, so they run wherever the unit tests run. Run this again after changing the canned answers in fakeios.py:

    venv/bin/python export_answers.py

It needs what fakeios.py needs (Python 3 and paramiko) and opens no network connection.
"""
import json
import os
import threading

import fakeios

HERE = os.path.dirname(os.path.abspath(__file__))
TARGET = os.path.normpath(os.path.join(HERE, '..', 'data', 'sim', 'answers.json'))

HOSTS = {'ios': 'TEST-IOS-1', 'iosxe': 'TEST-IOSXE-1', 'nxos': 'TEST-NXOS-1', 'panos': 'TEST-PANOS-1'}

CISCO = ['terminal length 0', 'show running-config', 'show startup-config', 'show version', 'show inventory', 'show mac address-table',
         'show ip arp', 'show ip interface brief', 'show interfaces status', 'show interface status', 'show cdp neighbors detail',
         'show lldp neighbors detail', 'show clock', 'show privilege', 'show parser view all', 'show role', 'show user-account',
         'show module', 'show running-config | include ^aaa', 'show running-config | include ^parser view',
         'show running-config | include ^tacacs', 'show running-config | include ^radius', 'show running-config | include ^role']
PANOS = ['set cli pager off', 'show config running', 'show system info', 'show clock', 'show admins', 'show arp all', 'show mac all',
         'show interface all', 'show lldp neighbors all']


def device(platform):
    dev = object.__new__(fakeios.Device)          # no host key is needed here
    dev.spec = {}
    dev.name = platform
    dev.hostname = HOSTS[platform]
    dev.platform = platform
    dev.user = 'backupuser'
    dev.sessions = 1
    dev.lock = threading.Lock()
    return dev


def main():
    document = {'_about': 'Made by tests/fake-switch/export_answers.py from fakeios.py. Do not edit by hand.', 'Platforms': {}}
    for platform in ('ios', 'iosxe', 'nxos', 'panos'):
        dev = device(platform)
        answers = {}
        for command in (PANOS if platform == 'panos' else CISCO):
            lines, _ = fakeios.run_command(dev, {}, 1, command)
            if command == 'show clock' and platform == 'panos':
                lines = ['Thu Jan 01 00:00:00 UTC 2026', '']      # the simulator answers with the time of day
            answers[command] = lines
        invalid, _ = fakeios.run_command(dev, {}, 1, 'show no-such-thing')
        if platform == 'panos':
            prompt = dev.user + '@' + dev.hostname + '> '
            motd = 'Last login: Thu Jan  1 00:00:00 2026 from 192.0.2.200\n\n\n\nNumber of failed attempts since last successful login: 0\n\n\n'
        else:
            prompt = dev.hostname + '#' + (' ' if platform == 'nxos' else '')
            motd = ''
        document['Platforms'][platform] = {'Hostname': dev.hostname, 'Prompt': prompt, 'Motd': motd, 'Invalid': invalid, 'Answers': answers}
    with open(TARGET, 'w', encoding='utf-8', newline='\n') as handle:
        json.dump(document, handle, indent=1, sort_keys=True)
        handle.write('\n')
    print('wrote %s' % TARGET)


if __name__ == '__main__':
    main()
