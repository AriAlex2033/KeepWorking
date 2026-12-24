"""Synthetic, offline cases. No test requests a display change or a real closure."""
import unittest
from datetime import datetime, timedelta
from decision import correlate

BASE = datetime(2026, 12, 24, 23, 59, 59, 900000)
WS = "WindowServer"
PM = "powerd"
CLIENT = "LidStay"

def stamp(ms):
    return (BASE + timedelta(milliseconds=ms)).isoformat(" ", timespec="milliseconds")

def line(ms, caller, text):
    return f"{stamp(ms)} Df {caller}[65:a] {text}"

def cycle(*events, start=0, length=900):
    return ([line(start,PM,"Sending clamshell state closed: 1 to WindowServer")] +
            [line(start+ms,p,msg) for ms,p,msg in events] +
            [line(start+length,PM,"Sending clamshell state closed: 0 to WindowServer")])

def sample(at, count=1):
    return dict(time=stamp(at), externalCount=str(count), sleepDisabled="True", displayRequested="True")

def only(lines,samples=()):
    row, = correlate(lines,1,3,samples)
    return row

class DecisionTests(unittest.TestCase):
    def test_dual_screen_order_across_midnight(self):
        rows = cycle(
            (0,PM,"ClamshellState. Closed : 1. ClamshellSleepState: isSleepDisabled : 16"),
            (2,WS,"clamshell state:2 sent to IOMFB"),
            (2,WS,"Display 1 commitBrightness sdr: 0, headroom: 0"),
            (2,WS,"Display 1 setEnabled:0"),
            (23,WS,"IOMFBDisplay::update_power_state display_id=1 new_target_power_state=0 sync=0 power_assertions=0"),
            (24,WS,"Display 1 set power state 0"),
            (29,WS,"Detected match in persistent store."),
            (29,WS,"Set up Display Resource Config for 1 displays"),
            (71,PM,"DesktopMode set 1 with battery 0"),
            (155,CLIENT,"Display 0x00000001: kCGSDisplayConfigEnable on"),
            (480,WS,"Display 1 set power state 1"),
            (543,WS,"Display 1 commitBrightness sdr: 200"))
        r = only(reversed(rows),[sample(7)])
        self.assertEqual([r[k] for k in ("mask","count","ext","mode")],[16,0,1,1])
        self.assertEqual([r[k] for k in ("iomfb","zero","observed","disabled","target","off")],[2,2,7,2,23,24])
        self.assertEqual([r[k] for k in ("store","layout","desktop","enable","outage","dark")],[29,29,71,155,456,541])
        self.assertEqual(r["external"],"未见")

    def test_no_trace_is_not_an_on_state_or_an_assertion_count(self):
        r = only(cycle((4,WS,"clamshell state:2 sent to IOMFB")),[sample(3,0)])
        self.assertEqual(r["external"],"未连接")
        self.assertNotIn("source", r)
        for k in ("on", "off", "store", "layout", "mode", "count", "outage", "zero", "positive"):
            self.assertNotIn(k,r)

    def test_battery_is_not_inferred_from_desktop_mode(self):
        row = sample(9)
        row.update(onBattery="True",powerSourceKnown="True")
        r = only(cycle((71,PM,"DesktopMode set 1 with battery 0")),[row])
        self.assertEqual((r["source"],r["mode"]),("电池",1))
        row["powerSourceKnown"] = "False"
        self.assertNotIn("source", only(cycle(),[row]))

    def test_only_match_panel_and_process(self):
        r = only(cycle(
            (1,WS,"Display 10 set power state 0"),
            (2,CLIENT,"Display 1 set power state 0"),
            (3,WS,"Display 3 setEnabled:0"),
            (4,WS,"update_power_state display_id=11 new_target_power_state=0 power_assertions=3"),
            (5,CLIENT,"Display 0x00000003: kCGSDisplayConfigEnable on"),
            (6,WS,"Display 0x1: kCGSDisplayConfigEnable on"),
            (7,WS,"Display 1 commitBrightness sdr: 0.03"),
            (8,WS,"Display 1 commitBrightness sdr: -1"),
            (10,PM,"Entering Sleep")))
        for k in ("enable","off","zero","count","ext","observed"):
            self.assertNotIn(k,r)
        self.assertEqual((r["external"],r["suspend"]),("有","有"))

    def test_first_precedence_duplicates_and_no_post_open_recovery(self):
        rows = cycle(
            (1,WS,"Display 1 commitBrightness sdr: 0.0"),
            (6,WS,"Display 1 commitBrightness sdr: 0.000e+0, average=1"),
            (24,WS,"Display 0X1 set power state 0"),
            (30,WS,"Display 1 set power state 0"),
            (35,WS,"update_power_state display_id=1 new_target_power_state=0 sync=0"),
            (52,WS,"update_power_state display_id=1 new_target_power_state=0 power_assertions=1"))
        rows.extend([line(901,WS,"Display 1 set power state 1"),line(902,WS,"Display 1 commitBrightness sdr: 203")])
        r = only(rows,[sample(1)])
        self.assertEqual(r["zero"],r["observed"])
        self.assertEqual(r["off"],24)
        for k in ("on","outage","positive","dark","count"):
            self.assertNotIn(k,r)

    def test_preserve_positive_count_and_earlier_app_event(self):
        r = only(cycle((2,WS,"update_power_state display_id=1 new_target_power_state=0 power_assertions=2"),
                       (3,WS,"Display 3 set power state 0")),[sample(-2)])
        self.assertEqual(r["count"],2)
        self.assertEqual(r["observed"],-2)
        self.assertEqual(r["external"],"有")

    def test_do_not_carry_evidence_across_cycles(self):
        rows = list(correlate(cycle((1,WS,"Display 1 set power state 0"))+
                              cycle((8,WS,"Display 1 set power state 1"),start=1050),
                              1,3,[sample(8),sample(1064,0)]))
        self.assertEqual([(r["observed"],r["ext"]) for r in rows],[(8,1),(14,0)])
        self.assertTrue(all("outage" not in r for r in rows))

    def test_fail_for_ambiguous_or_incomplete_inputs(self):
        inputs = [(cycle(),0,3,()),(cycle(),3,3,()),(cycle()[:-1],1,3,()),
                  (cycle()+cycle(start=15),1,3,()),(cycle(),1,3,[sample(5),sample(45)]),
                  (cycle(),1,3,[sample(500)]),(cycle(),1,3,[sample(1,-1)]),
                  (cycle(length=5),1,3,[sample(10)])]
        for args in inputs:
            with self.subTest(args=args),self.assertRaises(ValueError):
                list(correlate(*args))

if __name__ == "__main__":
    unittest.main()

