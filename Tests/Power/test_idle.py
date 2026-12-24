#!/usr/bin/env python3
import unittest
from datetime import datetime, timedelta
from summarize_idle import summarize


def log():
    start = datetime(2026, 1, 1)
    return [{"time":(start+timedelta(seconds=i)).isoformat(), "idleSec":i, "source":"AC Power",
             "sleepMin":"5", "screenMin":"60", "system":["0x1234"], "screen":[],
             "other_system":0, "disabled":"Yes"} for i in range(310)]


class IdleAudit(unittest.TestCase):
    def test_eligible(self):
        self.assertEqual(summarize(log())["observed_timer_crossings_min"], ["5"])
        self.assertEqual(summarize(log()[:300])["observed_timer_crossings_min"], [])

    def test_disqualifying_changes(self):
        for key,val in [("sleepMin","0"),("system",[]),("system",["other"]),("source","Battery Power"),
                        ("idleSec",0),("idleSec",None),("screenMin","5"),("system",[None])]:
            series = log()
            series[185][key] = val
            self.assertEqual(summarize(series)["observed_timer_crossings_min"], [],key)

    def test_errors_or_gaps_are_not_proof(self):
        series = log()
        self.assertEqual(summarize(series[:75]+series[124:])["observed_timer_crossings_min"], [])
        series[152] = {"error":"unavailable"}
        self.assertEqual(summarize(series)["read_errors"],1)
        self.assertEqual(summarize(series)["observed_timer_crossings_min"],[])

    def test_other_process_or_elapsed_time_is_not_proof(self):
        for field,value in [("idleSec",1), ("sleepMin","0"), ("system",[])]:
            series = log()
            for row in series:
                row[field] = value
                row["other_system"] = 4
            self.assertEqual(summarize(series)["observed_timer_crossings_min"],[])


if __name__ == "__main__":
    unittest.main()
