import unittest
from dual import intervals

def closure(*rows, open_time=900):
    def event(ms,text):
        return f"2026-01-01 00:00:00.{ms:03d} Df WindowServer[1:4] {text}"
    return [event(0,'Sending clamshell state closed: 1 to WindowServer')]+[
        event(ms,text) for ms,text in rows]+[event(open_time,'Sending clamshell state closed: 0 to WindowServer')]

class BothDisplays(unittest.TestCase):
    def measure(self,*events):
        return next(intervals(closure(*events),1,3))

    def test_two_screens(self):
        r=self.measure((20,"Display 1 setEnabled:0"),(21,"Display 1 set power state 0"),
                       (30,"Display 3 set power state 0"),(52,"Display 1 set power state 1"),
                       (44,"Display 3 set power state 1"))
        self.assertEqual(r[3:11],[0,1,1,31,0,0,1,14])
        self.assertIn("内屏、外屏",r[-1])

    def test_external_only(self):
        r=self.measure((10,"Display 0x00000003 commitBrightness sdr: 0.00, headroom: -1"))
        self.assertIn("外屏",r[-1])
        self.assertNotIn("内屏",r[-1])

    def test_gaps_do_not_pass(self):
        r=self.measure((10,"Display 1 commitBrightness sdr: 0.32"),(30,"Display 31 setEnabled:0"),
                       (50,"Display 3 commitBrightness sdr: -1"))
        self.assertIn("未验证",r[-1])

    def test_missing_restore(self):
        records=closure((10,"Display 3 set power state 0"),(920,"Display 3 set power state 1"))
        r=next(intervals(records,1,3))
        self.assertEqual(r[10],"未见合盖期间恢复")

    def test_duplicates_and_two_losses(self):
        r=self.measure((20,"Display 1 set power state 0"),(40,"Display 1 set power state 0"),
                       (80,"Display 1 set power state 1"),(120,"Display 1 set power state 0"),
                       (180,"Display 1 set power state 1"))
        self.assertEqual(r[5:7],[2,120])

    def test_identity_and_cycle_boundaries(self):
        with self.assertRaises(ValueError): list(intervals(closure(),3,3))
        with self.assertRaises(ValueError): list(intervals(closure()[:-1],1,3))
        with self.assertRaises(ValueError): list(intervals(closure()[:1]+closure(),1,3))
        self.assertIn("休眠",self.measure((10,"Entering Sleep"))[-1])

if __name__=='__main__':
    unittest.main()
