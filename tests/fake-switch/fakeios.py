#!/usr/bin/env python3
"""Loopback-only fake Cisco IOS / IOS-XE / NX-OS SSH device for exercising PSCatTools on a test machine.

NOT a real switch: command output is canned text shaped like the real thing. Every line a client types is
appended to logs/<name>.cmdlog so a test can prove exactly what the tool sent.

Faults are read from state/<name>.json at the start of every SSH session, so a test can change a device's
behaviour between runs without restarting the server.
"""
import argparse
import ipaddress
import json
import os
import re
import socket
import sys
import threading
import time
import datetime

import paramiko

LAB = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(LAB, 'state')
LOGS = os.path.join(LAB, 'logs')
KEYS = os.path.join(LAB, 'keys')
for d in (STATE, LOGS, KEYS):
    os.makedirs(d, exist_ok=True)

HEX = ('3082022B 30820194 A0030201 02020101 300D0609 2A864886 F70D0101 05050030',
       '31312F30 2D060355 04031326 494F532D 53656C66 2D536967 6E65642D 43657274',
       '69666963 6174652D 31323334 35363738 3930301E 170D3236 30313031 30303030',
       '30305A17 0D333030 31303130 30303030 305A3031 312F302D 06035504 03132649')


def now_str():
    return datetime.datetime.now().strftime('%H:%M:%S.%f')[:-3]


class Device:
    def __init__(self, spec):
        self.spec = spec
        self.name = spec['name']
        self.bind = spec.get('bind', '127.0.0.1')
        self.port = int(spec.get('port', 22))
        self.hostname = spec.get('hostname', self.name)
        self.platform = spec.get('platform', 'ios')          # ios | iosxe | nxos | panos | exampleos (made up)
        self.user = spec.get('user', 'backupuser')
        # No built-in login password: it comes from the lab file or from the environment, so none is stored in this file.
        self.password = spec.get('password') or os.environ.get('FAKE_SWITCH_PASSWORD', '')
        self.enable_password = spec.get('enable_password')    # None = no enable password configured
        self.sessions = 0
        self.lock = threading.Lock()
        keypath = os.path.join(KEYS, self.name + '.key')
        if not os.path.exists(keypath):
            paramiko.RSAKey.generate(2048).write_private_key_file(keypath)
        self.hostkey = paramiko.RSAKey(filename=keypath)

    def faults(self):
        merged = dict(self.spec.get('faults', {}))
        path = os.path.join(STATE, self.name + '.json')
        if os.path.exists(path):
            try:
                with open(path, encoding='utf-8') as handle:
                    merged.update(json.load(handle))
            except Exception as exc:      # a half-written state file must not kill the device
                self.log(0, 'STATE-READ-ERROR %r' % (exc,))
        return merged

    def log(self, sid, text):
        with self.lock:
            with open(os.path.join(LOGS, self.name + '.cmdlog'), 'a', encoding='utf-8') as handle:
                handle.write('%s s%d %s\n' % (now_str(), sid, text))


# ----------------------------------------------------------------------------- canned outputs

def ios_running(dev, f, sid, startup=False):
    change = f.get('change', 'none')
    n = dev.sessions
    stamp_min = (n * 7) % 60 if change in ('noise', 'real') else 11
    clock_period = 36028819 + (n if change in ('noise', 'real') else 0)
    xe = dev.platform == 'iosxe'
    lines = []
    if not startup:
        lines += ['Building configuration...', '', 'Current configuration : %d bytes' % (4127 + n if change != 'none' else 4127)]
    else:
        lines += ['Using 4127 out of 524288 bytes']
    lines += ['!',
              '! Last configuration change at 14:%02d:11 UTC Tue Dec 22 2026 by labadmin' % stamp_min,
              '! NVRAM config last updated at 14:%02d:15 UTC Tue Dec 22 2026 by labadmin' % stamp_min,
              '!',
              'version %s' % ('17.9' if xe else '15.2'),
              'no service pad',
              'service timestamps debug datetime msec',
              'service timestamps log datetime msec',
              'service password-encryption']
    if xe:
        lines += ['service call-home', 'platform punt-keepalive disable-kernel-core']
    lines += ['!', 'hostname %s' % f.get('config_hostname', dev.hostname), '!', 'boot-start-marker', 'boot-end-marker', '!',
              'enable secret 9 $9$LABONLYFAKEHASHxxxxxxxxxx$notarealhashnotarealhashnotarealhash00',
              '!',
              'username labadmin privilege 15 secret 9 $9$LABONLYFAKEHASHyyyyyyyyyy$notarealhashnotarealhashnotarealhash11',
              'aaa new-model', '!', 'aaa authentication login default local', 'aaa authorization exec default local', '!',
              'aaa session-id common', 'clock timezone UTC 0 0',
              'system mtu routing 1500', '!', 'ip domain-name lab.example', '!',
              'crypto pki trustpoint TP-self-signed-1234567890', ' enrollment selfsigned',
              ' subject-name cn=IOS-Self-Signed-Certificate-1234567890', ' revocation-check none',
              ' rsakeypair TP-self-signed-1234567890', '!', '!',
              'crypto pki certificate chain TP-self-signed-1234567890', ' certificate self-signed 01']
    lines += ['  ' + h for h in HEX] + ['  \tquit']
    lines += ['!', 'spanning-tree mode rapid-pvst', 'spanning-tree extend system-id', '!',
              'vlan internal allocation policy ascending', '!']
    ports = int(f.get('ports', 8))
    for p in range(1, ports + 1):
        lines += ['interface GigabitEthernet%s0/%d' % ('1/' if xe else '', p),
                  ' description %s' % ('Uplink to core' if p == ports else 'User port %d' % p),
                  ' switchport mode %s' % ('trunk' if p == ports else 'access')]
        if p != ports:
            lines += [' switchport access vlan %d' % (20 if (change == 'real' and n >= 2 and p == 3) else 10), ' spanning-tree portfast']
        lines += ['!']
    if change == 'real' and n >= 2:
        lines += ['interface Vlan20', ' description Added in the lab change', ' no ip address', '!']
    lines += ['interface Vlan1', ' ip address 192.0.2.245 255.255.255.0', '!', 'ip default-gateway 192.0.2.1',
              'ip http server', 'ip http secure-server', '!', 'ip ssh version 2', '!',
              'snmp-server community LABONLYFAKECOMMUNITY RO', 'snmp-server location Lab rack',
              '!', 'banner motd ^C', 'Authorized access only (lab)', '^C', '!',
              'line con 0', 'line vty 0 4', ' transport input ssh', 'line vty 5 15', ' transport input ssh', '!',
              'ntp clock-period %d' % clock_period, 'ntp server 192.0.2.1']
    extra = f.get('extra_config_lines')
    if extra:
        lines += list(extra)
    lines += ['end', '']
    return lines


def nxos_running(dev, f, sid, startup=False):
    n = dev.sessions
    what = 'startup-config' if startup else 'running-config'
    lines = ['', '!Command: show %s' % what,
             '!Running configuration last done at: Tue Dec 22 14:%02d:11 2026' % ((n * 7) % 60),
             '!Time: Wed Dec 23 20:%02d:11 2026' % ((n * 3) % 60), '',
             'version 9.3(8) Bios:version 05.45', 'hostname %s' % dev.hostname, 'vdc %s id 1' % dev.hostname,
             '  limit-resource vlan minimum 16 maximum 4094', '', 'feature interface-vlan', 'feature lacp', 'feature lldp', '',
             'username labadmin password 5 $5$LABONLYFAKE$notarealhashnotarealhashnotarealhash  role network-admin',
             'ip domain-lookup', 'snmp-server user labadmin network-admin auth md5 0xLABONLYFAKE priv 0xLABONLYFAKE localizedkey',
             '', 'vlan 1,10,20', '', 'vrf context management', '  ip route 0.0.0.0/0 198.51.100.1', '']
    for p in range(1, 9):
        lines += ['interface Ethernet1/%d' % p, '  description Server %d' % p, '  switchport access vlan 10', '']
    lines += ['interface mgmt0', '  vrf member management', '  ip address 198.51.100.240/24', 'line console', 'line vty',
              'boot nxos bootflash:/nxos.9.3.8.bin', '']
    return lines


def show_version(dev):
    if dev.platform == 'nxos':
        return ['Cisco Nexus Operating System (NX-OS) Software', 'TAC support: http://www.cisco.com/tac', 'Software',
                '  BIOS: version 05.45', '  NXOS: version 9.3(8)', 'Hardware', '  cisco Nexus9000 C93180YC-FX Chassis',
                '  Processor Board ID FDOLABFAKE1', '  Device name: %s' % dev.hostname,
                'Kernel uptime is 41 day(s), 3 hour(s), 12 minute(s), 9 second(s)', '']
    if dev.platform == 'iosxe':
        return ['Cisco IOS XE Software, Version 17.09.05',
                'Cisco IOS Software [Cupertino], Catalyst L3 Switch Software (CAT9K_IOSXE), Version 17.9.5, RELEASE SOFTWARE (fc2)',
                'ROM: IOS-XE ROMMON', '%s uptime is 5 weeks, 2 days, 3 hours, 14 minutes' % dev.hostname,
                'System image file is "flash:packages.conf"', 'cisco C9300-24T (X86) processor with 518473K/3071K bytes of memory.',
                'Processor board ID JAELABFAKE1', 'Model Number                       : C9300-24T',
                'System Serial Number              : JAELABFAKE1', 'Configuration register is 0x102', '']
    return ['Cisco IOS Software, C2960X Software (C2960X-UNIVERSALK9-M), Version 15.2(7)E7, RELEASE SOFTWARE (fc2)',
            'ROM: Bootstrap program is C2960X boot loader', '%s uptime is 12 weeks, 1 day, 6 hours, 2 minutes' % dev.hostname,
            'System image file is "flash:/c2960x-universalk9-mz.152-7.E7/c2960x-universalk9-mz.152-7.E7.bin"',
            'cisco WS-C2960X-24TS-L (APM86XXX) processor (revision A0) with 524288K bytes of memory.',
            'Processor board ID FOCLABFAKE1', 'Model number                    : WS-C2960X-24TS-L',
            'System serial number            : FOCLABFAKE1', 'Configuration register is 0xF', '']


def show_inventory(dev):
    if dev.platform == 'nxos':
        return ['NAME: "Chassis",  DESCR: "Nexus9000 C93180YC-FX Chassis"', 'PID: N9K-C93180YC-FX  ,  VID: V01 ,  SN: FDOLABFAKE1', '', '']
    if dev.platform == 'iosxe':
        return ['NAME: "Switch 1", DESCR: "C9300-24T"', 'PID: C9300-24T          , VID: V01  , SN: JAELABFAKE1', '', '']
    return ['NAME: "1", DESCR: "WS-C2960X-24TS-L"', 'PID: WS-C2960X-24TS-L  , VID: V03  , SN: FOCLABFAKE1', '', '']


def show_mac(dev, f):
    count = int(f.get('mac_entries', 6))
    lines = ['          Mac Address Table', '-------------------------------------------', '',
             'Vlan    Mac Address       Type        Ports', '----    -----------       --------    -----']
    lines.append(' All    0100.0ccc.cccc    STATIC      CPU')
    for i in range(count):
        # addresses from the block reserved for documentation (RFC 7042), never those of real hardware
        lines.append('  10    0000.5e00.%04x    DYNAMIC     Gi0/%d' % (0x5300 + i, (i % 7) + 1))
    lines.append('Total Mac Addresses for this criterion: %d' % (count + 1))
    return lines


def show_arp(dev):
    return ['Protocol  Address          Age (min)  Hardware Addr   Type   Interface',
            'Internet  192.0.2.1              3   0011.2233.4455  ARPA   Vlan1',
            'Internet  192.0.2.245            -   0011.2233.4466  ARPA   Vlan1']


def show_ip_int_brief(dev):
    lines = ['Interface              IP-Address      OK? Method Status                Protocol',
             'Vlan1                  192.0.2.245    YES NVRAM  up                    up']
    for p in range(1, 9):
        lines.append('GigabitEthernet0/%d     unassigned      YES unset  %s' % (p, 'up                    up' if p < 4 else 'down                  down'))
    return lines


def show_int_status(dev):
    lines = ['', 'Port      Name               Status       Vlan       Duplex  Speed Type']
    for p in range(1, 9):
        lines.append('Gi0/%d     User port %d        %s 10         a-full a-1000 10/100/1000BaseTX' % (p, p, 'connected   ' if p < 4 else 'notconnect  '))
    return lines


def show_cdp(dev):
    return ['-------------------------', 'Device ID: LAB-CORE.lab.example', 'Entry address(es): ', '  IP address: 192.0.2.1',
            'Platform: cisco C9500-24Y4C,  Capabilities: Router Switch IGMP ', 'Interface: GigabitEthernet0/8,  Port ID (outgoing port): TenGigabitEthernet1/0/8',
            'Holdtime : 151 sec', '', 'Version :', 'Cisco IOS Software [Cupertino], Catalyst L3 Switch Software (CAT9K_IOSXE), Version 17.9.5',
            '', 'advertisement version: 2', "VTP Management Domain: ''", 'Native VLAN: 1', 'Duplex: full', 'Management address(es): ', '  IP address: 192.0.2.1', '', '',
            'Total cdp entries displayed : 1']


def panos_running(dev):
    host = dev.hostname
    return ['config {', '  mgt-config {', '    users {', '      admin {', '        phash $5$simulated$notarealhash;', '        permissions {',
            '          role-based {', '            superuser yes;', '          }', '        }', '      }', '    }', '  }', '  shared {',
            '    log-settings {', '    }', '  }', '  devices {', '    localhost.localdomain {', '      network {', '        interface {',
            '          ethernet {', '            ethernet1/1 {', '              layer3 {', '                ip {', '                  192.0.2.1/24;',
            '                }', '              }', '            }', '          }', '        }', '      }', '      deviceconfig {', '        system {',
            '          hostname %s;' % host, '          ip-address 192.0.2.10;', '          netmask 255.255.255.0;', '          timezone UTC;',
            '        }', '      }', '      vsys {', '        vsys1 {', '          rulebase {', '            security {', '              rules {',
            '                allow-dns {', '                  action allow;', '                }', '              }', '            }', '          }',
            '        }', '      }', '    }', '  }', '}']


def panos_command(dev, f, sid, cmd):
    """PAN-OS operational mode. Returns (lines, action)."""
    low = cmd.lower()
    if low in ('exit', 'quit'):
        return [], 'exit'
    reject = f.get('reject', {})
    if low in reject:
        return [str(reject[low])], None
    if cmd == 'set cli pager off':
        return [], None
    if low == 'configure':
        return ['Entering configuration mode', '[edit]'], 'configure'
    table = {
        'show config running': lambda: panos_running(dev),
        'show system info': lambda: ['hostname: %s' % dev.hostname, 'ip-address: 192.0.2.10', 'model: PA-SIM', 'serial: 000000000000',
                                     'sw-version: 11.1.0', 'uptime: 1 days, 2:03:04', ''],
        'show clock': lambda: [time.strftime('%a %b %d %H:%M:%S UTC %Y', time.gmtime()), ''],
        'show admins': lambda: ['Admin      From            Client Session-start         Idle-for', '-' * 60,
                                '*%s  192.0.2.200     CLI    01/01 00:00:00        00:00:00s' % dev.user, ''],
        'show arp all': lambda: ['maximum of entries supported :      1500', 'total ARP entries in table :        1', '',
                                 'interface         ip address      hw address        port              status   ttl',
                                 'ethernet1/1       192.0.2.2       00:00:5e:00:53:01 ethernet1/1         c      1700', ''],
        'show mac all': lambda: ['maximum of entries supported :      32000', 'total MAC entries in table :        0', ''],
        'show interface all': lambda: ['total configured hardware interfaces: 1', '', 'name                    id    speed/duplex/state        mac address',
                                       'ethernet1/1             16    1000/full/up              00:00:5e:00:53:10', ''],
        'show lldp neighbors all': lambda: ['Neighbors (0):', ''],
    }
    if low in table:
        return table[low](), None
    if low.split(' ')[0] in ('show', 'set', 'request', 'debug', 'clear', 'delete', 'test', 'scp', 'tftp', 'ssh', 'ping', 'less', 'tail', 'grep'):
        return ['Invalid syntax.'], None
    return ['Unknown command: %s' % cmd.split(' ')[0]], None


def example_command(dev, f, sid, cmd):
    """A made-up device type ('exampleos') that no script of the tool knows: it exists to show that a platform file is
    all a new device type needs. Its prompt is '<hostname>>', a prompt that ends in '#' is its configuration mode, and it
    answers a handful of show commands. Returns (lines, action)."""
    low = cmd.lower()
    if low in ('exit', 'logout', 'quit'):
        return [], 'exit'
    reject = f.get('reject', {})
    if low in reject:
        return [str(reject[low])], None
    if low == 'terminal length 0':
        return [], None
    if low == 'configure':
        return ['Entering configuration mode'], 'configure'
    table = {
        'show running-config': lambda: ['! made-up configuration of a made-up device type', 'hostname %s' % dev.hostname, '!',
                                        'interface eth0', ' ip address 192.0.2.61/24', '!', 'user backupuser role read-only',
                                        'shared-phrase made-up-phrase-1', '!', 'end'],
        'show version': lambda: ['Example OS 9.1 (made up)', 'Uptime: 3 days', ''],
        'show inventory': lambda: ['Chassis EX-SIM  serial 000000', ''],
        'show arp': lambda: ['192.0.2.2  00:00:5e:00:53:02  eth0', ''],
        'show mac table': lambda: ['00:00:5e:00:53:02  eth0', ''],
        'show interfaces': lambda: ['eth0  up  1000/full', ''],
        'show lldp neighbors': lambda: ['Neighbors: 0', ''],
        'show clock': lambda: [time.strftime('%H:%M:%S UTC', time.gmtime()), ''],
        'show users': lambda: ['%s  192.0.2.200  cli' % dev.user, ''],
    }
    if low in table:
        return table[low](), None
    return ['% Invalid input'], None


def invalid_input(dev, line):
    if dev.platform == 'nxos':
        return ['                ^', "% Invalid command at '^' marker."]
    return ['          ^', "% Invalid input detected at '^' marker.", '']


def run_command(dev, f, sid, line):
    """Returns (lines, action). action: None | 'exit' | 'enable' """
    cmd = ' '.join(line.strip().split())
    low = cmd.lower()
    if low == '':
        return [], None
    if dev.platform == 'panos':
        return panos_command(dev, f, sid, cmd)
    if dev.platform == 'exampleos':
        return example_command(dev, f, sid, cmd)
    if low in ('exit', 'logout', 'quit'):
        return [], 'exit'
    if low in ('enable', 'en'):
        return [], 'enable'
    reject = f.get('reject', {})
    if low in reject:
        kind = reject[low]
        if kind == 'auth':
            return ['Command authorization failed.', ''], None
        if kind == 'invalid':
            return invalid_input(dev, line), None
        return [str(kind)], None
    if low.startswith('terminal length') or low.startswith('terminal width'):
        return [], None
    base, _, pipe = cmd.partition('|')
    base = base.strip().lower()
    pipe = pipe.strip()
    out = None
    if base == 'show running-config':
        out = nxos_running(dev, f, sid) if dev.platform == 'nxos' else ios_running(dev, f, sid)
    elif base == 'show startup-config':
        if f.get('no_startup'):
            return ['startup-config is not present'], None
        out = nxos_running(dev, f, sid, True) if dev.platform == 'nxos' else ios_running(dev, f, sid, True)
    elif base == 'show version':
        out = show_version(dev)
    elif base == 'show inventory':
        out = show_inventory(dev)
    elif base in ('show mac address-table', 'show mac-address-table'):
        out = show_mac(dev, f)
    elif base == 'show ip arp':
        out = show_arp(dev)
    elif base == 'show ip interface brief':
        out = show_ip_int_brief(dev)
    elif base in ('show interfaces status', 'show interface status'):
        out = show_int_status(dev)
    elif base in ('show cdp neighbors detail', 'show lldp neighbors detail'):
        out = show_cdp(dev)
    elif base == 'show clock':
        out = ['*20:31:07.123 UTC Wed Dec 23 2026']
    elif base == 'show privilege':
        out = ['Current privilege level is 15']
    elif base == 'show users':
        out = ['    Line       User       Host(s)              Idle       Location', '*  1 vty 0     labadmin   idle                 00:00:00 127.0.0.1', '',
               '  Interface    User               Mode         Idle     Peer Address', '']
    elif base == 'show parser view all':
        out = []
    elif base == 'show role' and dev.platform == 'nxos':
        out = ['Role: network-admin', '  Description: Predefined network admin role has access to all commands', '  on the switch', '  Rule    Perm    Type        Scope               Entity', '  1       permit  read-write']
    elif base == 'show user-account' and dev.platform == 'nxos':
        out = ['user:labadmin', '        this user account has no expiry date', '        roles:network-admin']
    elif base == 'show module':
        out = ['Mod Ports             Module-Type                      Model           Status', '--- ----- ------------------------------------- --------------------- ---------',
               '1    54   48x10/25G + 6x40/100G Ethernet Module  N9K-C93180YC-FX       active *']
    if out is None:
        return invalid_input(dev, line), None
    if pipe:
        m = re.match(r'(include|exclude|begin|section)\s+(.*)', pipe, re.I)
        if m:
            try:
                rx = re.compile(m.group(2))
                if m.group(1).lower() == 'include':
                    out = [l for l in out if rx.search(l)]
                elif m.group(1).lower() == 'exclude':
                    out = [l for l in out if not rx.search(l)]
            except re.error:
                pass
    return out, None


# ----------------------------------------------------------------------------- SSH plumbing

class Server(paramiko.ServerInterface):
    def __init__(self, dev, sid, faults):
        self.dev = dev
        self.sid = sid
        self.f = faults
        self.shell_event = threading.Event()
        self.pty = None

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def get_allowed_auths(self, username):
        # Cisco IOS offers keyboard-interactive as well as password; 'kbdint' turns that on for a test.
        if self.dev.platform == 'panos':
            return 'keyboard-interactive'       # as a PAN-OS firewall offers it
        return 'keyboard-interactive,password' if self.f.get('kbdint') else 'password'

    def check_auth_interactive(self, username, submethods):
        if not (self.f.get('kbdint') or self.dev.platform == 'panos'):
            return paramiko.AUTH_FAILED
        self.kbd_user = username
        query = paramiko.InteractiveQuery('', '')
        query.add_prompt('Password: ', False)
        return query

    def check_auth_interactive_response(self, responses):
        password = responses[0] if responses else ''
        ok = (not self.f.get('auth_reject')) and getattr(self, 'kbd_user', '') == self.dev.user and password == self.dev.password
        self.dev.log(self.sid, 'AUTH-KBDINT user=%s %s' % (getattr(self, 'kbd_user', ''), 'ok' if ok else 'REJECTED'))
        return paramiko.AUTH_SUCCESSFUL if ok else paramiko.AUTH_FAILED

    def check_auth_password(self, username, password):
        delay = float(self.f.get('auth_delay', 0))
        if delay:
            time.sleep(delay)
        ok = (not self.f.get('auth_reject')) and username == self.dev.user and password == self.dev.password
        self.dev.log(self.sid, 'AUTH-PASSWORD user=%s %s' % (username, 'ok' if ok else 'REJECTED'))
        return paramiko.AUTH_SUCCESSFUL if ok else paramiko.AUTH_FAILED

    def check_channel_pty_request(self, channel, term, width, height, pixelwidth, pixelheight, modes):
        self.pty = (term, width, height)
        self.dev.log(self.sid, 'PTY term=%s width=%d height=%d' % (term.decode() if isinstance(term, bytes) else term, width, height))
        return True

    def check_channel_shell_request(self, channel):
        self.shell_event.set()
        return True

    def check_channel_exec_request(self, channel, command):
        self.dev.log(self.sid, 'EXEC-REQUEST-REFUSED %r' % (command,))
        return False

    def get_banner(self):
        text = self.f.get('preauth_banner')
        return (text, 'en-US') if text else (None, None)


def send_text(chan, text, f):
    data = text.encode('utf-8', errors='replace')
    slow = f.get('slow')
    if slow:
        size = int(slow.get('chunk', 256))
        delay = float(slow.get('delay', 0.05))
        for i in range(0, len(data), size):
            chan.sendall(data[i:i + size])
            time.sleep(delay)
    else:
        chan.sendall(data)


def shell(chan, dev, sid, f, srv):
    level = '>' if (f.get('start_user_exec') or dev.platform in ('panos', 'exampleos')) else '#'
    state = {'mode': f.get('prompt_mode', ''), 'level': level}

    def prompt():
        # fault 'prompt_newline': the device sends an empty line after every prompt
        tail = '\r\n' if f.get('prompt_newline') else ''
        if dev.platform == 'panos':
            return dev.user + '@' + dev.hostname_for(f) + state['mode'] + state['level'] + ' ' + tail
        return dev.hostname_for(f) + state['mode'] + state['level'] + (' ' if dev.platform == 'nxos' else '') + tail

    motd = f.get('motd')
    if dev.platform == 'panos' and not motd:
        motd = 'Last login: Thu Jan  1 00:00:00 2026 from 192.0.2.200\n\n\n\nNumber of failed attempts since last successful login: 0\n\n\n'
    if motd:
        chan.sendall(('\r\n' + motd.replace('\n', '\r\n') + '\r\n').encode())
    if f.get('no_prompt'):
        dev.log(sid, 'FAULT no_prompt: holding the session without a prompt')
        while not chan.closed and chan.get_transport().is_active():
            time.sleep(0.2)
        return
    if f.get('login_delay'):
        time.sleep(float(f['login_delay']))
    chan.sendall(('\r\n' + prompt()).encode())
    buf = ''
    last_cr = False
    await_enable = False
    paging_off = False
    while True:
        try:
            data = chan.recv(4096)
        except Exception:
            break
        if not data:
            break
        for ch in data.decode('utf-8', errors='replace'):
            if ch == '\n' and last_cr:
                last_cr = False
                continue
            last_cr = (ch == '\r')
            if ch not in '\r\n':
                buf += ch
                if not await_enable:
                    chan.sendall(ch.encode())
                continue
            line, buf = buf, ''
            chan.sendall(b'\r\n')
            if await_enable:
                await_enable = False
                ok = (dev.enable_password is not None) and (line == dev.enable_password)
                dev.log(sid, 'RX <enable secret: %s>' % ('match' if ok else 'MISMATCH'))
                if ok:
                    state['level'] = '#'
                else:
                    chan.sendall(b'% Access denied\r\n\r\n')
                chan.sendall(prompt().encode())
                continue
            dev.log(sid, 'RX %r' % (line,))
            if line.strip().lower().startswith('terminal length 0') and not f.get('pager'):
                paging_off = True
            if dev.platform == 'panos' and line.strip() == 'set cli pager off' and not f.get('pager'):
                paging_off = True
            out, action = run_command(dev, f, sid, line)
            if state['level'] == '>' and dev.platform != 'exampleos' and re.match(r'show (running|startup)-config', ' '.join(line.strip().lower().split())):
                out, action = invalid_input(dev, line), None     # real IOS refuses these in user EXEC
            if action == 'configure':
                state['level'] = '#'
                dev.log(sid, 'CONFIGURE: the prompt is now a configuration-mode prompt')
                action = None
            if action == 'exit':
                dev.log(sid, 'EXIT by client command')
                return
            if action == 'enable':
                if state['level'] == '#':
                    chan.sendall(prompt().encode())
                elif f.get('enable_no_prompt'):
                    state['level'] = '#'
                    chan.sendall(prompt().encode())
                else:
                    await_enable = True
                    chan.sendall(b'Password: ')
                continue
            key = ' '.join(line.strip().lower().split())
            # ---- fault injection on this command's output
            if f.get('near_empty') and key in ('show running-config', 'show startup-config'):
                # what IOS shows a login without full rights: a few lines and 'end', no hostname line
                out = ['Building configuration...', '', 'Current configuration : 66 bytes', '!', '!', '!', 'end', '']
            delays = f.get('slow_command', {})
            if key in delays:
                dev.log(sid, 'FAULT slow_command: waiting %s s before the answer' % delays[key])
                time.sleep(float(delays[key]))
            redraw = int(f.get('echo_redraw', 0))
            if redraw:
                # a CLI that redraws its command line while the command arrives: the prompt and the command again, a
                # prompt on its own and an empty line, all in front of the answer
                extra = [prompt().rstrip('\r\n') + line.strip()] * redraw + [prompt().rstrip('\r\n'), '']
                send_text(chan, '\r\n'.join(extra) + '\r\n', f)
                dev.log(sid, 'FAULT echo_redraw: sent %d leftover line(s) in front of the answer' % len(extra))
            trunc = f.get('truncate', {})
            if key in trunc:
                out = out[:int(trunc[key])]
            if f.get('shrink') and key in ('show running-config', 'show startup-config'):
                out = out[:3] + ['!', 'hostname %s' % dev.hostname, '!', 'end', '']
            if key == f.get('pause_before'):
                head, out = out[:1], out[1:]
                send_text(chan, '\r\n'.join(head) + '\r\n', f)
                time.sleep(float(f.get('pause_seconds', 3)))
            if key == f.get('lookalike_in') and len(out) > 4:
                half = len(out) // 2
                send_text(chan, '\r\n'.join(out[:half]) + '\r\n' + dev.hostname + '#', f)
                dev.log(sid, 'FAULT lookalike: sent a prompt-shaped line mid-output, pausing')
                time.sleep(float(f.get('lookalike_pause', 0.8)))
                send_text(chan, '\r\n' + '\r\n'.join(out[half:]) + '\r\n', f)
                chan.sendall(prompt().encode())
                continue
            if key == f.get('stall_in'):
                half = max(1, len(out) // 2)
                send_text(chan, '\r\n'.join(out[:half]) + '\r\n', f)
                dev.log(sid, 'FAULT stall: output stopped mid-command, no prompt will follow')
                while not chan.closed and chan.get_transport().is_active():
                    time.sleep(0.2)
                return
            if key == f.get('drop_in'):
                half = max(1, len(out) // 2)
                send_text(chan, '\r\n'.join(out[:half]) + '\r\n', f)
                dev.log(sid, 'FAULT drop: closing the TCP connection mid-output')
                chan.get_transport().close()
                return
            if (not paging_off) and len(out) > 23:
                # pager: the device was never told 'terminal length 0' (or ignores it)
                idx = 0
                aborted = False
                while idx < len(out):
                    page = out[idx:idx + 23]
                    idx += 23
                    send_text(chan, '\r\n'.join(page) + '\r\n', f)
                    if idx >= len(out):
                        break
                    chan.sendall(b' --More-- ')
                    dev.log(sid, 'PAGER shown, waiting for a key')
                    key_in = chan.recv(16)
                    if not key_in:
                        return
                    dev.log(sid, 'PAGER-KEY %r' % (key_in,))
                    chan.sendall(b'\x08\x08\x08\x08\x08\x08\x08\x08\x08\x08          \x08\x08\x08\x08\x08\x08\x08\x08\x08\x08')
                    if key_in[:1] in (b'q', b'Q', b'\x03'):
                        aborted = True
                        break
                chan.sendall(prompt().encode())
                continue
            if out:
                send_text(chan, '\r\n'.join(out) + '\r\n', f)
            if key == f.get('config_mode_after'):
                if dev.platform in ('panos', 'exampleos'):
                    state['level'] = '#'          # PAN-OS: admin@fw# is configuration mode; the made-up type: host#
                else:
                    state['mode'] = '(config)'
                dev.log(sid, 'FAULT config_mode_after: prompt is now a configuration-mode prompt')
            chan.sendall(prompt().encode())
            if key == f.get('syslog_after'):
                time.sleep(float(f.get('syslog_delay', 0.1)))
                chan.sendall(b'\r\n*Dec 23 20:30:11.123: %LINK-3-UPDOWN: Interface GigabitEthernet0/3, changed state to up\r\n')
                dev.log(sid, 'FAULT syslog_after: unsolicited log line sent after the prompt')


def handle(client, addr, dev):
    with dev.lock:
        dev.sessions += 1
        sid = dev.sessions
    f = dev.faults()
    dev.log(sid, 'CONNECT from %s:%d faults=%s' % (addr[0], addr[1], json.dumps(f, sort_keys=True)))
    if f.get('tcp_silent'):
        dev.log(sid, 'FAULT tcp_silent: accepted TCP, sending nothing')
        time.sleep(float(f.get('tcp_silent_seconds', 300)))
        client.close()
        return
    if f.get('tcp_close'):
        dev.log(sid, 'FAULT tcp_close: closing straight after accept (as a switch with no free VTY line or an access-class deny does)')
        client.close()
        return
    if f.get('banner_close'):
        client.sendall(b'SSH-2.0-Cisco-1.25\r\n')
        time.sleep(0.3)
        dev.log(sid, 'FAULT banner_close: sent the SSH banner, then closed')
        client.close()
        return
    transport = None
    try:
        transport = paramiko.Transport(client)
        transport.local_version = 'SSH-2.0-Cisco-1.25'
        transport.add_server_key(dev.hostkey)
        if f.get('legacy_algorithms'):
            opts = transport.get_security_options()
            for attr, wanted in (('kex', tuple(f.get('legacy_kex', ['diffie-hellman-group14-sha1']))),
                                 ('ciphers', ('aes128-ctr', 'aes192-ctr', 'aes256-ctr', 'aes128-cbc')),
                                 ('digests', ('hmac-sha1',)),
                                 ('key_types', ('ssh-rsa',))):
                avail = [w for w in wanted if w in getattr(opts, attr)]
                dev.log(sid, 'LEGACY %s offered=%s' % (attr, avail))
                if avail:
                    setattr(opts, attr, tuple(avail))
        srv = Server(dev, sid, f)
        transport.start_server(server=srv)
        chan = transport.accept(30)
        if chan is None:
            dev.log(sid, 'NO-CHANNEL (auth failed or client left)')
            return
        if not srv.shell_event.wait(15):
            dev.log(sid, 'NO-SHELL-REQUEST')
            return
        dev.log(sid, 'SHELL open')
        shell(chan, dev, sid, f, srv)
    except Exception as exc:
        dev.log(sid, 'SESSION-ERROR %s: %s' % (type(exc).__name__, exc))
    finally:
        try:
            if transport is not None:
                transport.close()
        except Exception:
            pass
        try:
            client.close()
        except Exception:
            pass
        dev.log(sid, 'CLOSE')


def _hostname_for(self, f):
    return f.get('hostname', self.hostname)


Device.hostname_for = _hostname_for


def open_listener(dev):
    # Called from the main thread, so that a refused address or a port that is taken stops the program with a message
    # (an error raised inside a serving thread would only end that thread). Only a loopback ADDRESS is accepted: a name
    # is not, because a name could resolve to an address that other machines can reach.
    try:
        loopback = ipaddress.ip_address(dev.bind).is_loopback
    except ValueError:
        loopback = False
    if not loopback:
        raise SystemExit('%s: refusing to listen on "%s". Only loopback addresses (127.x.x.x) are accepted, so that the simulator is never reachable from another machine.' % (dev.name, dev.bind))
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind((dev.bind, dev.port))
        sock.listen(50)
    except OSError as error:
        sock.close()
        raise SystemExit('%s: cannot listen on %s port %d: %s' % (dev.name, dev.bind, dev.port, error))
    return sock


def serve(dev, sock):
    dev.log(0, 'LISTEN %s:%d hostname=%s platform=%s' % (dev.bind, dev.port, dev.hostname, dev.platform))
    while True:
        client, addr = sock.accept()
        threading.Thread(target=handle, args=(client, addr, dev), daemon=True).start()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('lab_file')
    args = parser.parse_args()
    with open(args.lab_file, encoding='utf-8') as handle:
        specs = json.load(handle)
    devices = [Device(spec) for spec in specs]
    missing = [dev.name for dev in devices if not dev.password]
    if missing:
        raise SystemExit('no login password for: %s. Set the environment variable FAKE_SWITCH_PASSWORD (any made-up text), or give each device a "password" in the lab file.' % ', '.join(missing))
    listeners = [(dev, open_listener(dev)) for dev in devices]   # all of them, or none: an error here ends the program
    for dev, sock in listeners:
        threading.Thread(target=serve, args=(dev, sock), daemon=True).start()
    print('fakeios: %d device(s) listening, pid %d' % (len(devices), os.getpid()), flush=True)
    while True:
        time.sleep(3600)


if __name__ == '__main__':
    logging_level = os.environ.get('FAKEIOS_PARAMIKO_LOG')
    if logging_level:
        paramiko.util.log_to_file(os.path.join(LOGS, 'paramiko.log'))
    main()
