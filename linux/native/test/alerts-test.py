"""nv_alerts.py's rules, with no display: what counts as new, bursts, the web app's choice, bad files.
  python3 -I linux/native/test/alerts-test.py   (needs python3-gi)
The window, the alert and the click on it are alerts-probe.py's."""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "desktop"))
sys.dont_write_bytecode = True
import nv_alerts as a  # noqa: E402

ON = {"on": True, "mentions": True, "replies": True, "dms": True, "seen": 1000}


class Due(unittest.TestCase):
    def test_new_since_the_window_closed(self):
        self.assertEqual(a.due({"mentions": 1001}, ON, 2000), 1001)
        self.assertEqual(a.due({"mentions": 1500, "dms": 1700}, ON, 2000), 1700)
        self.assertEqual(a.due({"mentions": 1000, "replies": 900}, ON, 2000), 0)  # seen, or old and brought by a sync
        self.assertEqual(a.due({}, ON, 2000), 0)

    def test_the_app_says_no(self):
        news = {"mentions": 1500, "replies": 1400}
        for state in ({}, {"seen": 1000}, {**ON, "on": False}, {**ON, "on": "yes"}, {**ON, "mentions": False, "replies": False}):
            self.assertEqual(a.due(news, state, 2000), 0, state)
        self.assertEqual(a.due(news, {**ON, "mentions": False}, 2000), 1400)

    def test_a_burst_is_one_alert(self):
        told = {**ON, "told": 1500, "alerted": 1500}
        self.assertEqual(a.due({"mentions": 1500}, told, 5000), 0)  # already told
        self.assertEqual(a.due({"mentions": 1510}, told, 1510), 0)  # more of it
        self.assertEqual(a.due({"mentions": 1510}, told, 1500 + a.GAP_S), 1510)

    def test_bad_times(self):
        for bad in ("9", None, True, -4, 1.5, [1], {}):
            self.assertEqual(a.due({"mentions": bad}, ON, 2000), 0, bad)
        # A time ahead of now counts as now, in the news and in what was kept, so it can't silence what comes later.
        self.assertEqual(a.due({"mentions": 10**12}, ON, 2000), 2000)
        self.assertEqual(a.due({"mentions": 2000}, {**ON, "told": 10**12, "alerted": 0}, 2000), 0)
        self.assertEqual(a.due({"mentions": 2400}, {**ON, "told": 2000, "alerted": 2000}, 2400), 2400)


class Files(unittest.TestCase):
    def test_reads_only_a_small_object(self):
        with tempfile.TemporaryDirectory() as d:
            p = d + "/news.json"
            self.assertEqual(a.read_json(p), {})
            for text, want in (('{"dms": 5}', {"dms": 5}), ("[1]", {}), ("nope", {}), ('{"dms": 5' + " " * 5000 + "}", {})):
                with open(p, "w") as f:
                    f.write(text)
                self.assertEqual(a.read_json(p), want)

    def test_where(self):
        self.assertEqual(a.news_file({"NV_DATA_DIR": "/srv/x"}, False), "/run/nv-news/news.json")
        self.assertEqual(a.news_file({"NV_DATA_DIR": "/home/u/d"}, True), "/home/u/d/news.json")

    def test_choice(self):
        self.assertEqual(a.choice(json.loads('{"on": true, "dms": 1, "replies": true, "seen": 99999, "x": true}')),
                         {"on": True, "mentions": False, "replies": True, "dms": False})


unittest.main()
