#!/usr/bin/env python3
import argparse
import base64
import csv
import datetime
import getpass
import ipaddress
import json
import os
from pathlib import Path
import re
import shlex
import sys
import tarfile
import time

import pexpect
import requests
import urllib3

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)


def utc_now():
    return datetime.datetime.now(datetime.UTC).strftime('%Y-%m-%dT%H:%M:%SZ')


class MainRouter:
    def __init__(self, host, password):
        self.url = f'https://{host}/ubus'
        self.password = password
        self.session = requests.Session()
        self.token = None

    def login(self):
        response = self.session.post(
            self.url,
            json={
                'jsonrpc': '2.0', 'id': 1, 'method': 'call',
                'params': ['0' * 32, 'session', 'login',
                           {'username': 'root', 'password': self.password}],
            },
            verify=False,
            timeout=20,
        )
        response.raise_for_status()
        payload = response.json()
        if 'error' in payload:
            raise RuntimeError('主路由 LuCI 登录失败')
        result = payload.get('result')
        if isinstance(result, list) and len(result) > 1:
            result = result[1]
        if not isinstance(result, dict) or 'ubus_rpc_session' not in result:
            raise RuntimeError('主路由 LuCI 登录被拒绝')
        self.token = result['ubus_rpc_session']

    def run(self, command, timeout=40):
        if self.token is None:
            self.login()
        response = self.session.post(
            self.url,
            json={
                'jsonrpc': '2.0', 'id': 1, 'method': 'call',
                'params': [self.token, 'file', 'exec',
                           {'command': '/bin/sh', 'params': ['-c', command]}],
            },
            verify=False,
            timeout=timeout,
        )
        response.raise_for_status()
        payload = response.json()
        if 'error' in payload:
            raise RuntimeError('主路由 RPC 执行失败')
        result = payload.get('result')
        if isinstance(result, list) and len(result) > 1:
            result = result[1]
        if not isinstance(result, dict):
            raise RuntimeError(f'主路由 RPC 返回状态：{result}')
        if result.get('code', 0) != 0:
            detail = result.get('stderr', '').strip()[:300]
            raise RuntimeError(f'主路由命令失败：{detail}')
        return result.get('stdout', '')

    def download_archive(self, remote, destination):
        size = int(self.run(f"wc -c < {shlex.quote(remote)}").strip())
        block_size = 24576
        scratch = '/tmp/dhcp-sync-trace-chunk'
        with destination.open('wb') as output:
            for offset in range(0, size, block_size):
                block = offset // block_size
                self.run(
                    f'dd if={shlex.quote(remote)} of={scratch} '
                    f'bs={block_size} skip={block} count=1 2>/dev/null'
                )
                script = (
                    'import { readfile } from "fs"; '
                    f'print(b64enc(readfile("{scratch}")));'
                )
                encoded = self.run(f"ucode -e {shlex.quote(script)}").strip()
                output.write(base64.b64decode(encoded, validate=True))
        self.run(f'rm -f {scratch}')
        if destination.stat().st_size != size:
            raise RuntimeError('主路由采集包下载后大小不一致')


class AccessPoint:
    def __init__(self, host, password):
        self.host = host
        self.password = password

    def run(self, command, timeout=45):
        return self._ssh(['ssh', '-o', 'StrictHostKeyChecking=accept-new',
                          '-o', 'ConnectTimeout=8', f'root@{self.host}', command],
                         timeout)

    def download_archive(self, remote, destination):
        self._ssh(['scp', '-q', '-o', 'StrictHostKeyChecking=accept-new',
                   '-o', 'ConnectTimeout=8',
                   f'root@{self.host}:{remote}', str(destination)], 90)

    def _ssh(self, arguments, timeout):
        child = pexpect.spawn(arguments[0], arguments[1:], encoding='utf-8',
                              timeout=timeout)
        output = []
        try:
            while True:
                event = child.expect([r'(?i)password:', pexpect.EOF,
                                      pexpect.TIMEOUT])
                output.append(child.before)
                if event == 0:
                    child.sendline(self.password)
                elif event == 1:
                    break
                else:
                    raise RuntimeError('CR881x SSH/SCP 操作超时')
            child.close()
            if child.exitstatus != 0:
                detail = ''.join(output).strip()[-300:]
                raise RuntimeError(f'CR881x 远程操作失败：{detail}')
            return ''.join(output)
        finally:
            if child.isalive():
                child.close(force=True)


def start_main(router, remote):
    router.run(f'''set -e
umask 077
mkdir -p {remote}
date -u '+start_utc=%Y-%m-%dT%H:%M:%SZ' > {remote}/main-before.txt
cat /proc/uptime >> {remote}/main-before.txt
ip addr show br-lan >> {remote}/main-before.txt
ip neigh >> {remote}/main-before.txt
[ ! -f /tmp/dhcp.leases ] || cat /tmp/dhcp.leases >> {remote}/main-before.txt
nohup tcpdump -i br-lan -nn -s0 -U -w {remote}/main-br-lan.pcap 'arp or udp port 67 or udp port 68' >{remote}/main-tcpdump.log 2>&1 </dev/null &
echo $! > {remote}/main-br-lan.pid
nohup logread -f >{remote}/main.log 2>&1 </dev/null &
echo $! > {remote}/main-logread.pid
''')


def start_ap(ap, remote, mac):
    ap.run(f'''set -e
umask 077
mkdir -p {remote}
date -u '+start_utc=%Y-%m-%dT%H:%M:%SZ' > {remote}/ap-before.txt
cat /proc/uptime >> {remote}/ap-before.txt
ip link >> {remote}/ap-before.txt
ls -1 /sys/class/net/br-lan/brif >> {remote}/ap-before.txt
iw dev >> {remote}/ap-before.txt
ubus call hostapd.phy1-ap0 get_clients >> {remote}/ap-before.txt
nohup tcpdump -i phy1-ap0 -nn -s0 -U -w {remote}/ap-wireless.pcap 'arp or udp port 67 or udp port 68 or ether proto 0x888e' >{remote}/ap-wireless-tcpdump.log 2>&1 </dev/null &
echo $! > {remote}/ap-wireless.pid
for port in $(ls -1 /sys/class/net/br-lan/brif); do
    case "$port" in
        lan*|wan)
            nohup tcpdump -i "$port" -nn -s0 -U -w "{remote}/ap-wired-$port.pcap" 'arp or udp port 67 or udp port 68' >"{remote}/ap-wired-$port.log" 2>&1 </dev/null &
            echo $! > "{remote}/ap-wired-$port.pid"
            ;;
    esac
done
nohup logread -f >{remote}/ap-hostapd.log 2>&1 </dev/null &
echo $! > {remote}/ap-logread.pid
nohup sh -c 'while :; do date -u '+%Y-%m-%dT%H:%M:%SZ'; iw dev phy1-ap0 station get {mac}; sleep 1; done' >{remote}/ap-station.log 2>&1 </dev/null &
echo $! > {remote}/ap-station.pid
''')


def stop_remote(remote, runner):
    runner(f'''for pidfile in {remote}/*.pid; do
    [ -f "$pidfile" ] || continue
    kill -INT "$(cat "$pidfile")" 2>/dev/null || true
done
sleep 2
for pidfile in {remote}/*.pid; do
    [ -f "$pidfile" ] || continue
    pid="$(cat "$pidfile")"
    if kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
    fi
done
date -u '+stop_utc=%Y-%m-%dT%H:%M:%SZ' > {remote}/after.txt
cat /proc/uptime >> {remote}/after.txt
''')


def extract_archive(archive, destination):
    destination.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, 'r:gz') as package:
        package.extractall(destination, filter='data')


def main():
    parser = argparse.ArgumentParser(
        description='同步采集主路由与 CR881x 的 DHCP 逐跳证据；不修改设备配置。')
    parser.add_argument('--mac', required=True, help='iPhone 当前私有 Wi-Fi MAC')
    parser.add_argument('--main', default='172.16.3.16', help='主路由地址')
    parser.add_argument('--ap', default='172.16.0.177', help='CR881x 地址')
    parser.add_argument('--grace', type=int, default=30, help='操作结束后继续采集秒数')
    parser.add_argument('--output', default='dhcp-trace-results', help='本地结果目录')
    args = parser.parse_args()

    mac = args.mac.lower()
    if not re.fullmatch(r'(?:[0-9a-f]{2}:){5}[0-9a-f]{2}', mac):
        parser.error('--mac 格式无效')
    main_host = str(ipaddress.ip_address(args.main))
    ap_host = str(ipaddress.ip_address(args.ap))
    if not 0 <= args.grace <= 600:
        parser.error('--grace 必须在 0 到 600 秒之间')

    run_id = datetime.datetime.now(datetime.UTC).strftime('%Y%m%dT%H%M%SZ')
    remote = f'/tmp/dhcp-trace-{run_id}'
    local = Path(args.output).expanduser().resolve() / run_id
    local.mkdir(parents=True, exist_ok=False)
    os.chmod(local, 0o700)

    main_password = getpass.getpass('主路由 root 密码：')
    ap_password = getpass.getpass('CR881x root 密码：')
    router = MainRouter(main_host, main_password)
    ap = AccessPoint(ap_host, ap_password)
    started = set()
    completed = False

    try:
        router.run('command -v tcpdump >/dev/null && command -v logread >/dev/null && command -v nohup >/dev/null && command -v ucode >/dev/null && pidof dnsmasq >/dev/null')
        ap.run('command -v tcpdump >/dev/null && command -v logread >/dev/null && command -v nohup >/dev/null && command -v iw >/dev/null && test -d /sys/class/net/phy1-ap0')

        started.add('main')
        start_main(router, remote)
        started.add('ap')
        start_ap(ap, remote, mac)
        print(f'采集已启动，临时目录：{remote}')
        print('现在只执行预定的 iPhone 重连或移动操作，不修改任何配置。')
        print(f'请记录触发时间；故障出现或操作完成后按 Enter，再连续采集 {args.grace} 秒。')
        input('按 Enter 结束操作阶段……')
        time.sleep(args.grace)
        completed = True
    except KeyboardInterrupt:
        print('\n收到中断，正在停止本次启动的采集进程。')
    finally:
        stop_errors = []
        if 'main' in started:
            try:
                router.login()
                stop_remote(remote, router.run)
            except Exception as error:
                stop_errors.append(f'主路由：{error}')
        if 'ap' in started:
            try:
                stop_remote(remote, ap.run)
            except Exception as error:
                stop_errors.append(f'CR881x：{error}')
        for error in stop_errors:
            print(f'停止采集失败，请检查 {remote}：{error}', file=sys.stderr)

    if not completed:
        print(f'采集已停止，原始文件保留在两端 {remote}，未修改配置。')
        return 2

    archive_name = f'dhcp-trace-{run_id}.tar.gz'
    router.login()
    router.run(f'tar -czf /tmp/{archive_name} -C {remote} .')
    ap.run(f'tar -czf /tmp/{archive_name} -C {remote} .')

    main_archive = local / 'main.tar.gz'
    ap_archive = local / 'ap.tar.gz'
    router.download_archive(f'/tmp/{archive_name}', main_archive)
    ap.download_archive(f'/tmp/{archive_name}', ap_archive)
    extract_archive(main_archive, local / 'main')
    extract_archive(ap_archive, local / 'ap')

    metadata = {
        'run_id': run_id,
        'main': main_host,
        'ap': ap_host,
        'iphone_mac': mac,
        'remote_directory': remote,
        'collected_utc': utc_now(),
        'configuration_changed': False,
    }
    metadata_path = local / 'collection.json'
    metadata_path.write_text(json.dumps(metadata, indent=2) + '\n')
    os.chmod(metadata_path, 0o600)
    with (local / 'timeline.csv').open('w', newline='') as output:
        writer = csv.writer(output)
        writer.writerow([
            'transaction_id', 'main_discover', 'main_offer', 'ap_wired_offer',
            'ap_wireless_offer', 'tx_retries_delta', 'tx_failed_delta',
            'ap_wireless_request', 'ap_wired_request', 'main_request',
            'main_ack', 'association_event', 'conclusion',
        ])

    print(f'采集和下载完成：{local}')
    print(f'Wireshark 过滤：bootp && eth.addr == {mac}')
    print('按 transaction_id 填写 timeline.csv，再依主路由→AP 有线口→AP 无线口→iPhone 的顺序定位断点。')
    print('原始文件仍保留在设备 /tmp；未修改 FT、DHCP、无线或代理配置。')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as error:
        print(f'错误：{error}', file=sys.stderr)
        print('请保留已生成的临时文件，不要修改配置后重试。', file=sys.stderr)
        sys.exit(1)
