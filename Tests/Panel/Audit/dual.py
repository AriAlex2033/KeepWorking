"""Offline comparison of user-provided macOS lid and per-display events.

No access to the live display server. Reports evidence of interruption rather
than interpreting a missing log entry as proof of continuous backlighting.
"""
import argparse
import csv
import re
from datetime import datetime
from pathlib import Path

LID = re.compile(r"Sending clamshell state closed: ([01])\b")
PANEL = re.compile(r"\bDisplay (0[xX][a-fA-F0-9]+|\d+) (?:set power state (\d+)|setEnabled:(\d+)|commitBrightness sdr: ([-+]?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?))(?=[, ]|$)")
ACTIVE = re.compile(r"Display (0x[0-9a-fA-F]+|\d+): Mode \d+, .*? BPP, active\b")
HEADER = ["合盖", "开盖", "持续毫秒", "内屏亮度归零次数", "内屏停用次数", "内屏断电次数",
          "内屏断电总毫秒", "外屏亮度归零次数", "外屏停用次数", "外屏断电次数",
          "外屏断电总毫秒", "休眠或唤醒", "配置中两屏活动", "双屏连续性"]

def identifier(token):
    return int(token, 16 if token.lower().startswith("0x") else 10)

def intervals(lines, panel, external):
    if min(panel, external) < 1 or panel == external:
        raise ValueError("Specify distinct, nonzero, verified panel and external IDs")
    events = []
    for row in lines:
        if len(row) < 23 or not row[:4].isdigit():
            continue
        events.append((datetime.fromisoformat(row[:23]), row.rstrip()))
    events.sort(key=lambda event: event[0])
    current = None
    for timestamp, row in events:
        edge = LID.search(row)
        if edge and edge[1] == "1":
            if current is not None:
                raise ValueError("Unpaired closure")
            current = [timestamp, [], set(), False]
        elif current is not None:
            if edge:
                start, signals, seen, sleep = current
                if timestamp <= start:
                    raise ValueError("Invalid closure interval")
                yield summarize(start, timestamp, signals, seen, sleep, panel, external)
                current = None
                continue
            if "Entering Sleep" in row or "Wake from" in row:
                current[3] = True
            if "WindowServer[" in row:
                m = PANEL.search(row)
                if m and identifier(m[1]) in (panel,external):
                    current[1].append((timestamp,identifier(m[1]),m[2],m[3],m[4]))
            if "SLSCompleteDisplayConfigurationWithOption" in row:
                m = ACTIVE.search(row)
                if m:
                    current[2].add(identifier(m[1]))
    if current is not None:
        raise ValueError("Missing lid-open event at end of capture")

def summarize(start, end, signals, seen, sleep, panel, external):
    def ms(a,b):
        return round((b-a).total_seconds()*1000)
    def count(target):
        zeros = disabled = outages = elapsed = 0
        off = None
        for t, identity, power, enabled, brightness in signals:
            if identity != target:
                continue
            if brightness is not None and float(brightness)==0:
                zeros += 1
            if enabled == '0':
                disabled += 1
            if power == '0' and off is None:
                outages += 1
                off = t
            if power == '1' and off is not None:
                elapsed += ms(off,t)
                off = None
        return [zeros, disabled, outages, ('未见合盖期间恢复' if off else elapsed if outages else '—')]
    left,right = count(panel),count(external)
    interrupted = [name for name,record in [('内屏',left),('外屏',right)] if any(record[:3])]
    if sleep:
        interrupted.append("休眠或唤醒")
    result = '中断证据 · ' + '、'.join(interrupted) if interrupted else "未见中断证据，连续发光未验证"
    return [str(start)[11:23],str(end)[11:23],ms(start,end),*left,*right,"有" if sleep else "未见",
            "有" if {panel,external}.issubset(seen) else "未见完整记录",result]

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input',type=Path)
    parser.add_argument('output',type=Path)
    parser.add_argument('--panel',type=identifier,required=True)
    parser.add_argument('--external',type=identifier,required=True)
    args=parser.parse_args()
    if args.input.resolve()==args.output.resolve() or args.output.suffix.lower()!='.csv':
        parser.error('Use a separate .csv output file')
    records=list(intervals(args.input.read_text(encoding='utf-8').splitlines(),args.panel,args.external))
    if not records:
        parser.error("No complete lid cycles")
    with args.output.open('w',encoding='utf-8-sig',newline='') as stream:
        writer=csv.writer(stream)
        writer.writerow(HEADER)
        writer.writerows(records)
    print("Complete lid cycles:",len(records))
    print("With internal interruption evidence:",sum(any(row[3:6]) for row in records))
    print("With external interruption evidence:",sum(any(row[7:10]) for row in records))
    print("With sleep or wake in cycle:",sum(row[11]=="有" for row in records))
