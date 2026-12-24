"""Correlate lid, power and display-configuration events without changing a desktop.

Input: filtered macOS compact log plus an optional CSV of matching app snapshots.
This compares first observed events per cycle. It never treats a missing event,
a held client object or a nonzero brightness setting as proof of visible output.
The timestamps in the compact trace only support millisecond resolution.
"""
import argparse
import csv
from datetime import datetime
from pathlib import Path
import re
from statistics import median

from dual import LID, PANEL, identifier

DRIVER = re.compile(r"\bupdate_power_state display_id=(\d+)\b.*?\bnew_target_power_state=(\d+)\b")
COUNT = re.compile(r"\bpower_assertions=(\d+)\b")
MODE = re.compile(r"\bDesktopMode set ([01])\b")
SLEEP_BITS = re.compile(r"Closed : 1\. ClamshellSleepState: isSleepDisabled : (\d+)\b")
REENABLE = re.compile(r"\bDisplay (0[xX][\da-fA-F]+|\d+): kCGSDisplayConfigEnable on\b")
HEADERS = {
    "start":"合盖信号", "ext":"应用记录外屏数", "source":"实际供电", "sleep":"禁睡开启", "requested":"常亮开启",
    "mask":"合盖休眠标志", "iomfb":"发送至显示驱动", "zero":"内屏亮度归零", "disabled":"内屏停用",
    "observed":"应用记录合盖", "target":"内屏供电目标关", "count":"当时供电请求数",
    "off":"内屏关电", "store":"首次匹配保存布局", "layout":"首次记录资源配置",
    "desktop":"首次回报桌面模式", "mode":"回报值", "enable":"应用请求启用内屏",
    "on":"内屏恢复供电", "positive":"内屏亮度恢复正值", "outage":"内屏首次断电时长",
    "dark":"亮度由零到正值时长", "external":"外屏中断证据", "suspend":"睡眠或唤醒记录",
    "open":"开盖信号"
}

TIMES = {"iomfb", "zero", "disabled", "observed", "target", "off", "store", "layout",
         "desktop", "enable", "on", "positive", "outage", "dark"}

def ms(a, b):
    return round((b - a).total_seconds() * 1000)

def correlate(lines, panel, external, samples=()):
    if min(panel, external) <= 0 or panel == external:
        raise ValueError("Use two distinct, verified display IDs.")
    snapshots = [(datetime.fromisoformat(row["time"]), row) for row in samples]
    # Include evidence in the close millisecond and exclude evidence in the
    # open millisecond, regardless of how the log tool merges process buffers.
    # Equal times are always ties, never evidence of cause or precedence.
    def bucket(event):
        stamp, row = event
        return stamp, 0 if "powerd[" in row and LID.search(row) else 1

    events = sorted(((datetime.fromisoformat(row[:23]), row.rstrip()) for row in lines
                     if len(row) > 23 and row[:4].isdigit()), key=bucket)
    current = None
    for stamp, line in events:
        edge = LID.search(line) if "powerd[" in line else None
        if edge and edge[1] == "1":
            if current is not None:
                raise ValueError("Two closes without an intervening opening.")
            start = stamp
            current = dict(start=stamp.isoformat(" ", timespec="milliseconds"), suspend="未见")
            continue
        if current is None:
            continue
        t = ms(start, stamp)
        r = current
        if edge:
            if t <= 0:
                raise ValueError("Missing positive interval between close and open.")
            r["open"] = stamp.isoformat(" ", timespec="milliseconds")
            # Association excludes previously used samples and cannot cross the opening.
            matches = [(s, row) for s, row in snapshots if s < stamp and abs(ms(start, s)) <= 450]
            if len(matches) > 1:
                raise ValueError("Ambiguous app close samples.")
            if matches:
                s, row = matches[0]
                snapshots.remove(matches[0])
                r["observed"] = ms(start, s)
                if row.get("powerSourceKnown") == "True":
                    r["source"] = {"True":"电池", "False":"接电"}.get(row.get("onBattery"), "未知")
                if row.get("externalCount") not in (None,""):
                    r["ext"] = int(row["externalCount"])
                    if r["ext"] < 0:
                        raise ValueError("Negative number of displays.")
                for k, column in [("sleep","sleepDisabled"), ("requested","displayRequested")]:
                    r[k] = {"True":"是", "False":"否"}.get(row.get(column), "未知")
            if "external" not in r:
                r["external"] = "未连接" if r.get("ext") == 0 else "未见"
            yield r
            current = None
            continue
        if "powerd[" in line:
            if "Entering Sleep" in line or "Wake from" in line:
                r["suspend"] = "有"
            mode = MODE.search(line)
            if mode and "desktop" not in r:
                r["desktop"], r["mode"] = t, int(mode[1])
            flags = SLEEP_BITS.search(line)
            if flags:
                r.setdefault("mask", int(flags[1]))
        if "LidStay[" in line:
            enable = REENABLE.search(line)
            if enable and identifier(enable[1]) == panel:
                r.setdefault("enable", t)
        if "WindowServer[" not in line:
            continue
        for k, term in (("iomfb","clamshell state:2 sent to IOMFB"),
                        ("store","Detected match in persistent store."),
                        ("layout","Set up Display Resource Config for ")):
            if term in line:
                r.setdefault(k,t)
        target = DRIVER.search(line)
        if target and int(target[1]) == panel and target[2] == "0" and "target" not in r:
            r["target"] = t
            count = COUNT.search(line)
            if count:
                r["count"] = int(count[1])
        event = PANEL.search(line)
        if not event:
            continue
        display = identifier(event[1])
        power, enabled = event[2], event[3]
        brightness = None if event[4] is None else float(event[4])
        if display == external and (power == "0" or enabled == "0" or brightness == 0):
            r["external"] = "有"
        if display != panel:
            continue
        if enabled == "0":
            r.setdefault("disabled", t)
        if brightness == 0:
            r.setdefault("zero", t)
        elif brightness is not None and brightness > 0 and "zero" in r and t > r["zero"]:
            r.setdefault("positive", t)
            r.setdefault("dark", t - r["zero"])
        if power == "0":
            r.setdefault("off", t)
        elif power == "1" and "off" in r and t > r["off"]:
            r.setdefault("on", t)
            r.setdefault("outage", t - r["off"])
    if current is not None:
        raise ValueError("Missing opening.")
    if snapshots:
        raise ValueError("Unmatched app samples.")


def summarize(rows):
    print("完整开合盖记录", len(rows))
    def condition(r):
        return r.get("ext", -1), r.get("source", "未知")

    for ext, source in sorted({condition(r) for r in rows}):
        group = [r for r in rows if condition(r) == (ext, source)]
        print("\n连接外屏数", ext if ext >= 0 else "未知", "供电", source, "合盖次数", len(group))
        print("未见内屏归零、停用或关电的合盖次数",sum(all(k not in r for k in ("zero","disabled","off")) for r in group))
        print("有外屏中断证据", sum(r["external"] == "有" for r in group))
        print("有睡眠或唤醒证据", sum(r["suspend"] == "有" for r in group))
        for k in ("mask","count","mode"):
            values = [r[k] for r in group if k in r]
            if values:
                print(HEADERS[k],sorted(set(values)),"样本",len(values))
        for k in HEADERS:
            values = [r[k] for r in group if k in r] if k in TIMES else []
            if values:
                print(f"{HEADERS[k]} 毫秒，范围 {min(values)} 至 {max(values)}，中位数 {median(values):g}，样本 {len(values)}")
        for a,b in [("zero","observed"),("zero","store"),("off","store"),("off","layout"),("zero","desktop"),("off","enable")]:
            diffs = [r[b]-r[a] for r in group if a in r and b in r]
            if diffs:
                print(f"{HEADERS[a]} 相对 {HEADERS[b]}，先 {sum(d>0 for d in diffs)} 次，同毫秒 {diffs.count(0)} 次，后 {sum(d<0 for d in diffs)} 次")
    print("\n相对时间以 powerd 发出合盖消息为 0。同毫秒无法区分先后。缺失事件不等于未发生。")
    print("配置分配事件只描述一个资源请求，不能据此判断整张桌面或实际背光。")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--snapshots", type=Path)
    parser.add_argument("--panel", type=identifier, required=True)
    parser.add_argument("--external", type=identifier, required=True)
    args = parser.parse_args()
    if args.output.suffix.lower() != ".csv" or any(
        p and (args.output.resolve() == p.resolve() or (args.output.exists() and args.output.samefile(p)))
        for p in (args.log,args.snapshots)):
        parser.error("Use a separate CSV output.")
    snapshots = []
    if args.snapshots:
        with args.snapshots.open(encoding="utf-8-sig", newline="") as f:
            snapshots = list(csv.DictReader(f))
    rows = list(correlate(args.log.read_text(encoding="utf-8-sig").splitlines(),
                          args.panel, args.external, snapshots))
    if not rows:
        parser.error("No complete lid cycles.")
    with args.output.open("w", encoding="utf-8-sig", newline="") as f:
        writer = csv.writer(f)
        writer.writerow([v+"（毫秒）" if k in TIMES else v for k,v in HEADERS.items()])
        writer.writerows([[r.get(k,"—") for k in HEADERS] for r in rows])
    summarize(rows)

if __name__ == "__main__":
    main()

